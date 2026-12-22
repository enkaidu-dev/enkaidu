require "yaml"
require "../../sucre/markdown/markdown"

module Enkaidu
  module Env
    struct SubAgentDefinition
      alias ToolsetSpec = String | NamedTuple(name: String, select: Array(String))

      getter name : String
      getter description : String
      getter model : String?
      getter toolsets : Array(ToolsetSpec)?
      getter mcp_servers : Array(String)?
      getter system_prompt : String?
      getter allow_global_state : Bool?
      getter allow_shell_commands : Bool?
      getter allow_skills : Bool?
      getter document : Markdown::Document

      def initialize(
        @name : String,
        @description : String,
        @document : Markdown::Document,
        @model : String? = nil,
        @toolsets : Array(ToolsetSpec)? = nil,
        @mcp_servers : Array(String)? = nil,
        @system_prompt : String? = nil,
        @allow_global_state : Bool? = nil,
        @allow_shell_commands : Bool? = nil,
        @allow_skills : Bool? = nil,
      )
      end

      def guidance : String
        @document.body
      end
    end

    class SubAgentCatalog
      include Enumerable(SubAgentDefinition)

      getter warnings : Array(String)

      def initialize(
        @definitions : Hash(String, SubAgentDefinition) = {} of String => SubAgentDefinition,
        @warnings : Array(String) = [] of String,
      )
      end

      def self.load(dir : String | Path) : SubAgentCatalog
        dir_str = dir.to_s
        return new unless Dir.exists?(dir_str)

        catalog = Markdown::Catalog.load(dir_str, "*.md")
        definitions = {} of String => SubAgentDefinition
        warnings = [] of String

        catalog.entries.each do |entry|
          doc = entry.document
          if doc.nil?
            message = entry.error.try(&.message) || "unknown error"
            warnings << "Failed to load '#{entry.path}': #{message}"
            next
          end

          description = begin
            doc.get(String, "description")
          rescue ex : Markdown::Error
            warnings << "Skipping '#{entry.path}': #{ex.message}"
            next
          end

          name = doc["name"].try(&.as_s?) || File.basename(entry.path, ".md")
          model = doc["model"].try(&.as_s?)
          toolsets = parse_toolsets(doc, entry.path, warnings)
          mcp_servers = doc.get(Array(YAML::Any), "mcp_servers").try do |arr|
            arr.compact_map(&.as_s?)
          end
          system_prompt = doc["system_prompt"].try(&.as_s?)
          allow_global_state = doc["allow_global_state"].try(&.as_bool?)
          allow_shell_commands = doc["allow_shell_commands"].try(&.as_bool?)
          allow_skills = doc["allow_skills"].try(&.as_bool?)

          definitions[name] = SubAgentDefinition.new(
            name: name,
            description: description,
            document: doc,
            model: model,
            toolsets: toolsets,
            mcp_servers: mcp_servers,
            system_prompt: system_prompt,
            allow_global_state: allow_global_state,
            allow_shell_commands: allow_shell_commands,
            allow_skills: allow_skills,
          )
        end

        new(definitions, warnings)
      end

      private def self.parse_toolsets(doc : Markdown::Document, path : String, warnings : Array(String)) : Array(SubAgentDefinition::ToolsetSpec)?
        raw = doc["toolsets"]
        return if raw.nil? || raw.raw.nil?

        arr = raw.as_a?
        unless arr
          warnings << "Invalid 'toolsets' in '#{path}': expected an array"
          return
        end

        result = [] of SubAgentDefinition::ToolsetSpec
        arr.each do |item|
          if str = item.as_s?
            result << str
          elsif h = item.as_h?
            t_name = h[YAML::Any.new("name")]?.try(&.as_s?)
            if t_name.nil? || t_name.strip.empty?
              warnings << "Skipping invalid toolset entry in '#{path}': missing 'name'"
              next
            end

            if sel_any = h[YAML::Any.new("select")]?
              if sel_any.raw.nil?
                result << t_name
              elsif sel_arr = sel_any.as_a?
                result << {name: t_name, select: sel_arr.compact_map(&.as_s?)}
              else
                warnings << "Skipping invalid 'select' in toolset '#{t_name}' in '#{path}': expected an array"
              end
            else
              result << t_name
            end
          else
            warnings << "Skipping invalid toolset entry in '#{path}': expected string or mapping"
          end
        end

        result
      end

      def []?(name : String) : SubAgentDefinition?
        @definitions[name]?
      end

      def empty? : Bool
        @definitions.empty?
      end

      def each(& : SubAgentDefinition ->) : Nil
        @definitions.each_value do |definition|
          yield definition
        end
      end

      def to_prompt_xml : String
        return "" if empty?

        String.build do |io|
          io << "<subagents>\n"
          @definitions.each_value do |definition|
            io << "  <subagent name=\"" << definition.name << "\">\n"
            io << "    <description>" << definition.description << "</description>\n"
            io << "  </subagent>\n"
          end
          io << "</subagents>"
        end
      end
    end
  end
end

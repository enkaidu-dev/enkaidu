require "yaml"
require "../../sucre/markdown/markdown"

module Enkaidu
  module Env
    struct SubAgentDefinition
      getter name : String
      getter description : String
      getter model : String?
      getter tools : Array(String)?
      getter mcp_servers : Array(String)?
      getter system_prompt : String?
      getter document : Markdown::Document

      def initialize(
        @name : String,
        @description : String,
        @document : Markdown::Document,
        @model : String? = nil,
        @tools : Array(String)? = nil,
        @mcp_servers : Array(String)? = nil,
        @system_prompt : String? = nil,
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
          tools = doc.get(Array(YAML::Any), "tools").try do |arr|
            arr.compact_map(&.as_s?)
          end
          mcp_servers = doc.get(Array(YAML::Any), "mcp_servers").try do |arr|
            arr.compact_map(&.as_s?)
          end
          system_prompt = doc["system_prompt"].try(&.as_s?)

          definitions[name] = SubAgentDefinition.new(
            name: name,
            description: description,
            document: doc,
            model: model,
            tools: tools,
            mcp_servers: mcp_servers,
            system_prompt: system_prompt,
          )
        end

        new(definitions, warnings)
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

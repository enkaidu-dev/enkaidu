require "./config_serializable"
require "../llm/function"
require "../llm/chat"

require "./config/errors"
require "./config/profile_config"
require "./config/cordon"
require "./config/session"

module Enkaidu
  # Application level configuration class facilitates settings for the Enkaidu application.
  class Config < ProfileConfig
    DEFAULT_NAME = "enkaidu"

    getter debug : Debug?
    getter llms : Hash(String, LLM)?

    getter mcp_servers : Hash(String, MCPServer)?
    getter system_prompts : Hash(String, SystemPrompt)?
    getter prompts : Hash(String, Prompt)?
    getter macros : Hash(String, Macro)?
    getter console : Console?

    # Validate sections that need runtime validation
    def validate
      # Macros require runtime validation
      if macs = macros
        Config.validate_macros(macs)
      end
    end

    # Helper to validate macros, raises `MacroSyntaxError`
    def self.validate_macros(macs : Hash(String, Macro))
      macs.each do |name, mac|
        unless mac.valid?
          raise MacroSyntaxError.new("Macro '#{name}' has unknown block command")
        end
      end
    end

    # Return tool settings if any
    def tool_settings_by_name(tool_name : String) : ::LLM::Function::Settings?
      ts = tool_settings
      return if ts.nil?
      return ts[tool_name]? if ts.has_key?(tool_name)
      # Fallback: the queried name may be a current name whose config key is
      # still the deprecated predecessor. Only fall back when the queried name
      # is itself deprecated (so a current name never masquerades as its
      # predecessor, e.g. "find" must not resolve to "find_files").
      if Tools::Compatibility.deprecated?(tool_name)
        old_name = Tools::Compatibility.old_name_for?(tool_name)
        if old_name
          ts[old_name]?
        end
      end
    end

    # Merge in a profile configuration, using settings from the profile
    # configuration when none have been specific in the app configuration
    def merge_profile_config(profile_config : ProfileConfig, renderer)
      # Idempotent; a no-op if the app config has no `auto_load` section
      migrate_auto_load_to_session(renderer)

      if profile_config.auto_load
        if auto_load_present? && auto_load.nil?
          # App config explicitly disabled inherited auto_load; preserve the
          # legacy disable semantics for the profile's auto_load values
          renderer.warning_with("Using `auto_load: nil` from app config, IGNORING `auto_load` in profile config.")
        else
          profile_config.migrate_auto_load_to_session(renderer)
        end
      end

      if profile_tool_settings = profile_config.tool_settings
        merge_profile_tool_settings(profile_tool_settings, renderer)
      end

      # At worst both are default and no merge needed
      # Otherwise, anything explicitly set in profile config overrides
      if profile_cordon = profile_config.cordon
        cordon!.merge(from: profile_cordon)
      end

      if profile_session = profile_config.session
        if my_session = session
          my_session.merge(profile_session)
        else
          @session = profile_session
        end
      end
    end

    # Merge tool settings config from profile
    private def merge_profile_tool_settings(profile_tool_settings : ProfileConfig::ToolSettings, renderer)
      if my_tool_settings = tool_settings
        # Merge with config's tool settings having priority
        my_tool_settings.merge!(profile_tool_settings) do |_key, _config_value, profile_value|
          profile_value
        end
      else
        # no override, so use from profile
        @tool_settings = profile_tool_settings
      end
    end

    # Use the actual model name (not the name we give it in our config) and provider type
    # to find the LLM::Model object
    def find_llm_model_by_actual?(provider_type : String, actual_model_name : String) : Config::LLM::Model?
      find_llm_and_model_by_actual?(provider_type, actual_model_name).try(&.[:model])
    end

    # Use the actual model name and provider type to find the enclosing LLM and LLM::Model
    def find_llm_and_model_by_actual?(provider_type : String, actual_model_name : String)
      llms.try &.each do |_, llm|
        if llm.provider == provider_type
          llm.models.try &.each do |model|
            if model.model == actual_model_name
              return {llm: llm, model: model}
            end
          end
        end
      end
    end

    # Find the first LLM entry matching the given provider type
    def find_llm_by_provider?(provider_type : String) : Config::LLM?
      llms.try &.each do |_, llm|
        return llm if llm.provider == provider_type
      end
      nil
    end

    # Look for a model by its unique name and, if one exists, return its
    # model's enclosing LLM
    def find_llm_and_model_by?(unique_model_name)
      llms.try &.each do |_, llm|
        llm.models.try &.each do |model|
          if model.name == unique_model_name
            return {llm: llm, model: model}
          end
        end
      end
    end

    # Look for an MCP server based on its url and return its name
    # in the config, or `nil` if not found.
    def find_mcp_server_by_url?(url : String)
      mcp_servers.try &.each do |name, spec|
        return name if spec.url == url
      end
      nil
    end

    # Given a path, look for the supported config file name/extension variants
    def self.find_config_file(path : Path, base_name = DEFAULT_NAME) : Path?
      found = [] of Path
      CONFIG_EXTENSIONS.each do |ext|
        file_path = Path.new(path, "#{base_name}#{ext}")
        found << file_path if File.exists?(file_path)
      end

      raise TooManyDefaultConfigFiles.new(found) if found.size > 1
      found.first?
    end
  end
end

require "./config/llm"
require "./config/misc"

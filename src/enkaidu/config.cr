require "./config_serializable"
require "../llm/function"
require "../llm/chat"

module Enkaidu
  # Config parsing error
  alias ConfigParseError = YAML::ParseException

  class MacroSyntaxError < Exception; end

  CONFIG_EXTENSIONS = [".yaml", ".yml"]
  CONFIG_FORMATS    = ["YAML"]

  # When more than one default file is found, because we support
  # more than one extension for YAML
  class TooManyDefaultConfigFiles < Exception
    def initialize(files)
      super("Use one default config file format; only one allowed! Found: #{files.join(", ")}")
    end
  end

  # Not an expected config file (by extension)
  class UnknownConfigFileFormat < Exception
    def initialize(file_name)
      super("Unknown config file format, only {#{CONFIG_EXTENSIONS.join('|')}} supported! Cannot use: #{file_name}")
    end
  end

  # Profile level configuration facilitates minimal settings that can be specified in the profile folder
  class ProfileConfig < ConfigSerializable
    # Autoload session settings for Enkaidu.
    class AutoLoad < ConfigSerializable
      getter_with_presence mcp_servers, Array(String)?
      getter_with_presence toolsets, Array(String | NamedTuple(name: String, select: Array(String)))?
      getter_with_presence system_prompt_name, String?
    end

    alias ToolSettings = Hash(String, LLM::Function::Settings)

    class Cordon < ConfigSerializable
      class Policy < ConfigSerializable
        # Allow network access
        getter_with_presence? allow_network, false
        # Add read-only access to specific paths
        getter read_only_paths = [] of String
        # Add read-write access to specific paths
        getter read_write_paths = [] of String
        # Allow these env variables through into the Cordon
        getter allow_env = {} of String => String
        # Allow GPU from inside Cordon
        getter_with_presence? allow_gpu, false

        def initialize; end
      end

      class Workspace < ConfigSerializable
        class UsingRuby < ConfigSerializable
          getter ruby_path : String
        end

        class UsingPython < ConfigSerializable
          getter venv_path : String
        end

        class UsingCrystal < ConfigSerializable
          getter shared_cache_path : String
        end

        class UsingCUDA < ConfigSerializable
          getter cuda_path : String
        end

        # If using brew, enable this so we can enable access to commands
        # within brew's environment
        getter? using_brew = false

        # Enable this to access platform / OS system development tools inside Cordon
        getter? using_system_dev = false

        # Enable this to access CUDA inside Cordon
        getter using_cuda : (Bool | UsingCUDA)? = nil

        # If using ruby, set to true unless using a toolchain manager; in latter
        # case use a map with `path` property to point to your ruby executable
        # so we can work out paths to allow access from inside the cordon
        getter using_ruby : (Bool | UsingRuby)? = nil

        # If using Crystak, set to true to use the shared cache path in $HOME
        # or set a path to use explicitly
        getter using_crystal : (Bool | UsingRuby)? = nil

        # If using python, set to true unless using a virtual env; in latter
        # case use a map with `venv_path` propert to point to your venv path
        # so we can work out paths to allow access from inside the cordon
        getter using_python : (Bool | UsingPython)? = nil

        protected def initialize; end
      end

      enum Mode
        # This runs shell commands in a cordon, Enkaidu runs normally
        COMMANDS
        # This disables cordon
        UNSAFE
      end

      # Enable cordoning agent by default
      getter_with_presence mode, Mode?
      # Default policy doesn't add anything to defaults
      getter_with_presence policy, Policy?
      # Configure workspace to indicate if using brew, python, ruby etc.
      getter_with_presence workspace, Workspace?
      # Confirm cordon is working by running and reporting on some tests; default to true.
      getter_with_presence? confirm, true

      def initialize
        @mode = Mode::COMMANDS
        @policy = Policy.new
        @workspace = Workspace.new
      end

      protected def merge(from : Cordon)
        {% for name in [:mode, :policy, :workspace] %}
        @{{ name.id }} = from.{{ name.id }} if from.{{ name.id }}_present?
        {% end %}

        @confirm = from.confirm? unless confirm_present?
      end
    end

    # Session configuration settings for Enkaidu.
    class Session < ConfigSerializable
      # Streaming chat enabled by default
      getter_with_presence? streaming, true

      # Quiet mode disabled by default
      getter_with_presence? quiet, false

      # Readonly mode disallows built-in tools when enabled; disabled by default
      getter_with_presence? readonly, false

      # Disallowed by default, set to `true` to disallow
      getter_with_presence? allow_tool_discovery, false
      getter_with_presence? allow_sub_agents, false
      getter_with_presence? allow_global_state, false
      getter_with_presence? allow_shell_commands, false

      getter_with_presence provider_type, String?
      getter_with_presence model, String?
      getter_with_presence input_history_file, String?

      # Excluding reasoning in "past turn" chat responses to LLM disabled by default
      # Nil and False mean no exclusion.
      getter_with_presence exclude_past_reasoning, Bool | Int32?

      # Repetition tripwire enabled by default for detecting degenerate model output loops
      getter_with_presence? repetition_tripwire, true

      # Auto-load settings (successors of the deprecated root-level `auto_load`
      # section); see `ProfileConfig#migrate_auto_load_to_session`
      getter_with_presence mcp_servers, Array(String)?
      getter_with_presence toolsets, Array(String | NamedTuple(name: String, select: Array(String)))?
      getter_with_presence system_prompt_name, String?

      def initialize; end

      protected def merge(from : Session)
        # Booleans
        {% for name in [
                         :streaming, :quiet, :readonly,
                         :allow_tool_discovery, :allow_sub_agents, :allow_global_state,
                         :allow_shell_commands, :repetition_tripwire,
                       ] %}
        @{{ name.id }} = from.{{ (name + '?').id }} if from.{{ name.id }}_present?
        {% end %}
        # Non-booleans
        {% for name in [
                         :provider_type, :model, :exclude_past_reasoning, :input_history_file,
                         :mcp_servers, :toolsets, :system_prompt_name,
                       ] %}
        @{{ name.id }} = from.{{ name.id }} if from.{{ name.id }}_present?
        {% end %}
      end

      # Migrate deprecated root-level `auto_load` property values into this
      # session. Existing session values take priority; a warning is rendered
      # via `renderer` for each auto_load value that is ignored.
      def migrate_from_auto_load(auto_load : AutoLoad, renderer)
        if val = auto_load.mcp_servers
          if mcp_servers_present?
            renderer.warning_with("The `auto_load.mcp_servers` setting will be ignored because `session.mcp_servers` is set.")
          else
            @mcp_servers = val
            @mcp_servers_present = true
          end
        end

        if val = auto_load.toolsets
          if toolsets_present?
            renderer.warning_with("The `auto_load.toolsets` setting will be ignored because `session.toolsets` is set.")
          else
            @toolsets = val
            @toolsets_present = true
          end
        end

        if val = auto_load.system_prompt_name
          if system_prompt_name_present?
            renderer.warning_with("The `auto_load.system_prompt_name` setting will be ignored because `session.system_prompt_name` is set.")
          else
            @system_prompt_name = val
            @system_prompt_name_present = true
          end
        end
        self
      end
    end

    # Can be set to `nil` to disable inherited auto_load
    getter_with_presence auto_load, AutoLoad?

    # Tracks whether the deprecated `auto_load` section has been migrated into
    # `session` so that `#migrate_auto_load_to_session` is idempotent.
    @[YAML::Field(ignore: true)]
    @[JSON::Field(ignore: true)]
    getter? auto_load_migrated = false

    # Migrate deprecated root-level `auto_load` settings into `session`.
    # `session` settings take priority; a deprecation warning is rendered via
    # `renderer` when `auto_load` is present, plus per-property warnings when
    # an auto_load value is ignored in favor of a session value.
    def migrate_auto_load_to_session(renderer)
      return unless auto_load_present?
      return if auto_load_migrated?
      @auto_load_migrated = true

      renderer.warning_with("The `auto_load` section is deprecated; use `session` instead.",
        markdown: true, help: <<-HELP)
          > The configuration properties `mcp_servers`, `toolsets`, and `system_prompt_name`
          > are available in the `session` section. When specified there, the now deprecated
          > `auto_load` section, if present in the config file, will be ignored.
          HELP

      return unless (autoload = auto_load) &&
                    (autoload.mcp_servers_present? || autoload.toolsets_present? || autoload.system_prompt_name_present?)

      session = @session ||= Session.new
      session.migrate_from_auto_load(autoload, renderer)
      self
    end

    getter cordon : Cordon?
    getter tool_settings : ToolSettings?
    getter session : Session?

    # Force defaults if not specified
    def cordon!
      @cordon ||= Cordon.new
    end
  end

  # Application level configuration class facilitates settings for the Enkaidu application.
  class Config < ProfileConfig
    DEFAULT_NAME = "enkaidu"

    # ---------------------- start of content definition

    # Represents a Language Model configuration within the Enkaidu application.
    class LLM < ConfigSerializable
      # Maps Enkaidu's canonical reasoning effort levels to model-specific wire
      # names, or `nil` (`~` in YAML) to mark a level as unsupported so Enkaidu
      # falls back to the next lower supported level.
      class ThinkMap < ConfigSerializable
        getter_with_presence none, String?
        getter_with_presence low, String?
        getter_with_presence medium, String?
        getter_with_presence high, String?
        getter_with_presence max, String?

        def after_initialize
          super
        end

        def to_reasoning_map : ::LLM::ReasoningMap
          map = ::LLM::ReasoningMap.new
          map[::LLM::Reasoning::None] = @none if none_present?
          map[::LLM::Reasoning::Low] = @low if low_present?
          map[::LLM::Reasoning::Medium] = @medium if medium_present?
          map[::LLM::Reasoning::High] = @high if high_present?
          map[::LLM::Reasoning::Max] = @max if max_present?
          map
        end
      end

      # Settings for a provider (inherited by its models) or an individual model.
      class Settings < ConfigSerializable
        getter_with_presence exclude_past_reasoning, Bool | Int32?
        getter_with_presence think, ::LLM::Reasoning?
        getter_with_presence think_map, ThinkMap?
        getter_with_presence temperature, Int32 | Float32?
      end

      # Represents a Model within an LLM.
      class Model < ConfigSerializable
        alias Settings = LLM::Settings

        getter name : String
        getter model : String
        getter settings : Settings?
      end

      getter provider : String
      getter settings : Settings?
      getter models : Array(Model)?
      # Use this to populate environment variables for the specific
      # provider and they will be passed through
      getter env = {} of String => String
    end

    # Debug configuration settings for Enkaidu.
    class Debug < ConfigSerializable
      getter? trace_mcp = false
    end

    class Console < ConfigSerializable
      alias StyleSheet = Hash(String, NamedTuple(
        fg: String | UInt8 | Tuple(UInt8, UInt8, UInt8),
        bg: String | UInt8 | Tuple(UInt8, UInt8, UInt8)?,
        format: Array(String)?))

      # Example:
      # style_sheet:
      #   response:
      #     fg: "magenta"
      #     format: [ "bold" ]
      getter style_sheet : StyleSheet?
    end

    # Configuration for the MCP Server.
    class MCPServer < ConfigSerializable
      getter url : String
      getter transport : String = "auto"
      getter bearer_auth_token : String?
    end

    class SystemPrompt < ConfigSerializable
      getter template : String
      getter description : String?
    end

    alias Macro = RawMacro

    class Prompt < ConfigSerializable
      class Arg < ConfigSerializable
        getter description : String
      end

      getter description : String
      getter arguments : Hash(String, Arg)?
      getter template : String
    end

    getter debug : Debug?
    getter llms : Hash(String, LLM)?

    getter mcp_servers : Hash(String, MCPServer)?
    getter system_prompts : Hash(String, SystemPrompt)?
    getter prompts : Hash(String, Prompt)?
    getter macros : Hash(String, Macro)?
    getter console : Console?

    # ---------------------- end of content definition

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

require "option_parser"

require "../session_options"
require "../config"
require "../env"

require "./trace_http"
require "./system_enforcement"

module Enkaidu
  module CLI
    # This class handles the options for the command-line interface.
    class Options < SessionOptions
      @options = {} of Symbol => String

      getter provider_type : String? = nil
      getter model_name : String? = nil
      getter? debug = false
      getter? stream = false
      getter? quiet = false
      getter? trace_mcp = false
      getter? trace_http = true
      getter? webui = false
      getter? readonly = false

      # Unless nil, Enkaidu is running in sandbox mode in a temporary
      # folder.
      getter sandbox : String? = nil

      getter recorder_file : IO? = nil
      getter profile : Env::Profile

      getter config_for_llm : Config::LLM?
      getter config_for_model : Config::LLM::Model?
      getter config : Config
      getter console : Console::Renderer

      @cordon_confirmed : TernaryBool = nil

      # Returns `nil` if un-checked, and if checked `true` means cordon is enabled.
      def cordon_confirmed? : TernaryBool
        @cordon_confirmed
      end

      private def add(name : Symbol, value : String | Bool)
        @options[name] = value.to_s
      end

      # If sandbox is enabled, we DO NOT want to load a config from within
      # since a model could have put on there to gain privileged access.
      # Return current directory if NOT in sandbox mode.
      # Return parent directory otherwise. This allows us to control the config in
      #     one place for _all_ sandbox sessions.
      private def safe_current_dir_for_config
        return Env.current_dir if sandbox.nil?

        Env.current_dir.parent
      end

      def initialize(@console)
        @opts = OptionParser.parse do |parser|
          parser.banner = "Usage: #{PROGRAM_NAME} [arguments]"
          define_usage_options(parser)
          define_config_options(parser)
          define_troubleshooting_options(parser)
          parser.invalid_option do |flag|
            error_and_exit_with "FATAL: #{flag} is not a valid option.", parser
          end
        end

        @config = load_config || empty_config
        # Migrate deprecated `auto_load` settings into `session` (renders a
        # deprecation warning if the section is present)
        config.migrate_auto_load_to_session(console)
        @profile = Env::Profile.new(safe_current_dir_for_config, console, quiet?)
        if profile_config = profile.config
          if Enkaidu.enforce_system_config?
            error_and_exit_with "FATAL: Profile config should not have loaded since system config enforced. Report it please.", @opts
          else
            config.merge_profile_config(profile_config, console)
          end
        end

        check_config_for_defaults
        verify_required_options
        check_cordon_availability

        # Disable quiet mode if webui
        @quiet = false if webui?

        if quiet?
          @console = Console::QuietRenderer.new
        end

        if console_styles = config.console.try(&.style_sheet)
          @console.style_sheet = console_styles
        end
      end

      def renderer : SessionRenderer
        console
      end

      private def define_usage_options(parser)
        parser.separator("\nOPTIONS")
        parser.on("--sandbox", "Run Enkaidu in a sandbox folder, not here.") do
          path = Env::Sandbox.new_path
          Dir.mkdir_p(path)
          Dir.cd(path)
          @sandbox = Dir.current
          renderer.warning_with("Entering sandbox: #{path.basename}")
        rescue ex
          error_and_exit_with("Unable to establish sandbox: #{ex}", help)
        end
        parser.on("--model=NAME", "-m NAME", "The name of the AI model to use") do |name|
          @model_name = name
          add(:model, name)
        end
        parser.on("--streaming", "-S", "IGNORED; streaming is enabled by default; disable via config.") do
          @stream = true
          add(:stream, true)
        end
        parser.on("--quiet", "-Q", "Enable quieter display mode") do
          @quiet = true
          add(:quiet, true)
        end
        parser.on("--readonly", "Enable readonly mode; this disables all tools that can modify files / file system.") do
          @readonly = true
          add(:readonly, true)
        end

        parser.separator <<-MODEL

          The model name can be one defined in the config file. Otherwise
          also specify the provider type using the '--provider' option.

          MODEL

        parser.on("--provider=TYPE", "-p TYPE",
          "If needed, one of provide types listed below.") do |type|
          @provider_type = type
          add(:provider_type, type)
        end

        parser.separator <<-PROVIDER

          If using a provider, different types depend on different environment
          variables.

          ollama            OLLAMA_ENDPOINT (defaults to http://localhost:11434)
          openai            OPENAI_MODEL, OPENAI_API_KEY,
                                OPENAI_ENDPOINT (defaults to https://api.openai.com)
          azure_openai      AZURE_OPENAI_MODEL, AZURE_OPENAI_ENDPOINT,
                                AZURE_OPENAI_API_KEY, AZURE_OPENAI_API_VER

          (Early access)
          google_ai_studio   GOOGLE_AI_API_KEY (required), GOOGLE_AI_ENDPOINT,
                                GOOGLE_AI_OPENAI_CHAT_PATH
          PROVIDER
      end

      private def define_config_options(parser)
        parser.separator("\nCONFIGURE")
        parser.on("--config=FILEPATH", "-C FILEPATH",
          "Config #{CONFIG_FORMATS.join(" or ")} file path; " \
          "defaults to \"#{Config::DEFAULT_NAME}.{#{CONFIG_EXTENSIONS.join('|')}}\"") do |path|
          add(:config_file, path)
        rescue ex
          error_and_exit_with "FATAL: Unable to open file (\"#{path}\"): #{ex.message}", parser
        end

        parser.on("--webui", "Enable web UI mode to use Enkaidu via browser") do
          @webui = true
          add(:webui, true)
        end
      end

      private def define_troubleshooting_options(parser)
        parser.separator("\nTROUBLESHOOTING")

        parser.on("--recorder-file=FILEPATH", "-R FILEPATH",
          "Record chat processing events to a JSON file") do |path|
          @recorder_file = File.open(path, "w")
          add(:record_to_file, path)
        rescue ex
          error_and_exit_with "FATAL: Unable to create recorder file (\"#{path}\"): #{ex.message}", parser
        end

        parser.on("--debug",
          "Sending raw protocol messages to the recorder configured (via -R)") do
          @debug = true
          add(:debug, true)
        end

        parser.on("--trace-mcp",
          "Enable transport traces for MCP networking") do
          @trace_mcp = true
          add(:trace_mcp, true)
        end

        parser.on("--trace-http",
          "Enable transport traces for every HTTP request made by Enkaidu") do
          @trace_http = true
          HTTP::Client.trace_http = true
          add(:trace_http, true)
        end

        parser.separator("\nINFORMATION")

        parser.on("--save-config-schema=FILEPATH",
          "Export a JSON schema for Enkaidu's YAML config file and exit") do |path|
          File.write(path, Config.json_schema.to_pretty_json)
          console.info_with("Saved configuration JSON schema: #{path}")
          exit
        rescue ex
          error_and_exit_with "FATAL: Unable to create file (\"#{path}\"): #{ex.message}", parser
        end

        parser.on("--help", "Show this help and exit") do
          puts parser
          exit
        end
      end

      private def check_config_for_defaults
        # Check config for default options
        if debug_opts = (config.try &.debug)
          @trace_mcp = debug_opts.trace_mcp? unless @options.has_key?(:trace_mcp)
        end

        # Check config for default options
        if session_opts = (config.try &.session)
          @provider_type = session_opts.provider_type if provider_type.nil?
          @model_name = session_opts.model if model_name.nil?
          @stream = session_opts.streaming? unless @options.has_key?(:stream)
          @quiet = session_opts.quiet? unless @options.has_key?(:quiet)
          @readonly = session_opts.readonly? unless @options.has_key?(:readonly)
        end

        return unless model_name && provider_type.nil?
        # look up unique model name
        return unless info = (config.try &.find_llm_and_model_by?(unique_model_name: model_name))
        @config_for_llm = info[:llm]
        @config_for_model = info[:model]
        @provider_type = info[:llm].provider
        @model_name = info[:model].model
      end

      private def verify_required_options
        # Verify required options
        if provider_type.nil?
          error_and_exit_with "FATAL: Provider required.", help
        elsif provider_type == "ollama" && model_name.nil?
          error_and_exit_with "FATAL: Model required by Ollama provider.", help
        end
      end

      private def check_cordon_availability
        if config.cordon!.confirm?
          report = Cordon.confirm
          if @cordon_confirmed = report.ok?
            if config.cordon!.mode == ProfileConfig::Cordon::Mode::UNSAFE
              console.error_with("UNSAFE: Cordon is available on this system, but you've disabled it.")
            else
              console.info_with("SAFE: Cordon is available on this system, and it's enabled.")
            end
          else
            console.error_with("UNAVAILABLE: Could not find and confirm cordon", report)
          end
        else
          if config.cordon!.mode == ProfileConfig::Cordon::Mode::UNSAFE
            console.error_with("UNSAFE: Cordon has been disabled.")
          else
            console.warning_with("UNKNOWN: Cordon status unknown")
          end
        end
      end

      def error_and_exit_with(message, help)
        console.error_with(message, help)
        exit(1)
      end

      def help
        @opts.to_s
      end

      # Read and parse app level config file, or fail with exceptions
      private def parse_config_file(file) : Config
        text = File.read(file)
        config = Config.from_yaml(text)
        console.info_with "Reading config file: #{file}" unless quiet?
        config
      end

      private def report_enforce_system_config_override
        if Enkaidu.enforce_system_config?
          if @options[:config_file]?
            console.warning_with " Ignorning specified config! System config is enforced."
          elsif Config.find_config_file(Env.current_dir)
            console.warning_with " Ignorning current directory config! System config is enforced."
          elsif Config.find_config_file(Env::HOME_DIR)
            console.warning_with " Ignorning home directory config! System config is enforced."
          else
            console.info_with "System config is enforced."
          end
        end
      end

      # Find and load config file,
      # - start by looking for an "enforced" system config file
      # - next if a config file was specified via command,
      # - then the current directory, and
      # - finally the $HOME directory.
      private def load_config : Config?
        if file = Enkaidu.enforced_system_config_file ||
                  @options[:config_file]? ||
                  Config.find_config_file(safe_current_dir_for_config) ||
                  Config.find_config_file(Env::HOME_DIR)
          report_enforce_system_config_override
          parse_config_file(file)
        end
      rescue IO::Error
        # If we fail to find default config file, it's OK.
        if @options[:config_file]?
          # Only a problem if user specified one
          error_and_exit_with "FATAL: Failed to open config file: #{file}", help
        end
      rescue ex : TooManyDefaultConfigFiles | UnknownConfigFileFormat
        error_and_exit_with "FATAL: #{ex}", help
      rescue ex : ConfigParseError
        # Config parsing errors are always bad
        error_and_exit_with "FATAL: Error parsing config file: #{file}\n#{ex}", help
      end

      private def empty_config : Config
        Config.from_yaml("")
      end
    end
  end
end

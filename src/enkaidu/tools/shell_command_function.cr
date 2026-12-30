require "json"
require "cordon"
require "./session_built_in_function"
require "../../tools/file_helper"

module Enkaidu
  # This is the Enkaidu shell command function with session-levelc configuration.
  class ShellCommandFunction < SessionBuiltInFunction
    TOOL_NAME  = "shell_command"
    MAX_STDOUT = 16*1024
    MAX_STDERR = 16*1024

    PARAM_COMMAND   = "command"
    PARAM_SAVE_PATH = "save_path"

    RESPONSE_COMMAND     = "command"
    RESPONSE_OUTPUT      = "output"
    RESPONSE_EXIT_CODE   = "exit_code"
    RESPONSE_STDOUT      = "stdout"
    RESPONSE_STDERR      = "stderr"
    RESPONSE_STDOUT_FILE = "stdout_file"
    RESPONSE_STDERR_FILE = "stderr_file"

    SETTING_ALLOWED_COMMANDS         = "allowed_commands"
    SETTING_APPROVED_COMMANDS        = "approved_commands"
    SETTING_RESTRICTED_TERMS         = "restricted_terms"
    SETTING_NETWORK_ALLOWED_COMMANDS = "network_allowed_commands"
    SETTING_SKIP_CONFIRM             = "skip_confirm_with_cordon"
    SETTING_EXECUTE_THROUGH_SHELL    = "execute_through_shell"
    SETTING_TIMEOUT_SECONDS          = "timeout_seconds"
    SETTING_COMMAND_TIMEOUTS         = "command_timeouts"

    DEFAULT_TIMEOUT_SECONDS = 3600
    MAX_TIMEOUT_SECONDS     = 3600

    # The `PermissionError` class is raised when user permission is required and denied for executing a command.
    class PermissionError < Exception; end

    # The `SafetyError` class is used to indicate that a command is unsafe for execution due to its content.
    class SafetyError < Exception; end

    # Forbidden strings cause commands to fail
    # Restricted strings always require confirmation

    {% if flag?(:windows) %}
      # In Windows commands, & is unconditional separate, like ';' in Linux. Don't forbid.
      FORBIDDEN_STRINGS  = ["..", "<", ">"]
      MULTI_CMD_SPLIT_RX = /(?:\|\|)|(?:&&)|[;|&]/
      ALWAYS_RESTRICTED  = ["rm", "del", "eval", "for", "--expression", "-e ", "-e=", "|", ";"].map(&.upcase)
    {% else %}
      # In *nix commands, & is for background execution, so we forbid it.
      FORBIDDEN_STRINGS  = ["..", "&"]
      MULTI_CMD_SPLIT_RX = /(?:\|\|)|(?:&&)|[;|]/
      ALWAYS_RESTRICTED  = ["rm", "eval", "$(", "--expression", "-e ", "-e=", "|", ";"].map(&.upcase)
    {% end %}

    enum CordonHow
      None
      ReadOnly
      ReadWrite
    end

    @allowed_cmds : Array(String)? = nil
    @approved_cmds : Array(String)? = nil
    @restricted_terms : Array(String)? = nil
    @network_access_cmds : Array(String)? = nil

    # -----
    # Approved and Allowed commands are tested as prefixes. This allows allowed commands to include
    # subcommands. Note that a command must match one of the allowed/approved command prefixes EXACTLY
    # or the command MUST BEGIN WITH allowed/approved command PLUS A SPACE.
    #
    # i.e. if "crystal" is allowed, it must be called exactly `cmd == "crystal"` or
    # must match the start with a subsequent space `cmd.starts_with?("crystal ")`
    # -----

    # Allowed commands can be specified via tool settings in the config file, or
    # via `ENKAIDU_ALLOWED_EXECUTABLES` environment variable, with config taking priority.
    # Approved commands are includes in the allowed commands list.
    def allowed_commands : Array(String)
      @allowed_cmds ||= approved_commands |
                        extract_setting(SETTING_ALLOWED_COMMANDS, "ENKAIDU_ALLOWED_EXECUTABLES")
    end

    # Approved commands can be specified via tool settings in the config file, or
    # via `ENKAIDU_APPROVED_EXECUTABLES` environment variable, with config taking priority.
    def approved_commands : Array(String)
      @approved_cmds ||= extract_setting(SETTING_APPROVED_COMMANDS, "ENKAIDU_APPROVED_EXECUTABLES")
    end

    # Additional restricted terms can be specified via tool settings in the config file.
    # Commands are checked if they are present ANYWHERE within.
    def restricted_terms : Array(String)
      @restricted_terms ||= ALWAYS_RESTRICTED |
                            extract_setting(SETTING_RESTRICTED_TERMS, "ENKAIDU_RESTRICTED_TERMS")
    end

    # Subset of allowed / approved commands that have network access via
    # cordon
    def network_allowed_commands : Array(String)
      @network_access_cmds ||= extract_setting(SETTING_NETWORK_ALLOWED_COMMANDS, "ENKAIDU_NETWORK_ALLOWED_COMMANDS")
    end

    # Returns CordonHow for how commands should run cordoned off
    def run_with_cordon : CordonHow
      config = context.config
      case config.cordon!.mode
      when ProfileConfig::Cordon::Mode::COMMANDS
        # In Command mode, though, use readonly? flag to decide
        # how to use the cordon
        if config.session.try(&.readonly?)
          CordonHow::ReadOnly
        else
          CordonHow::ReadWrite
        end
      else
        # Do not run commands within a cordon in Unsafe and Agent modes
        CordonHow::None
      end
    end

    # Retrieve a setting if present, or env variable if present
    private def extract_setting(name, env_fallback : String? = nil)
      case value = (settings.try &.[name]?)
      when Array(String) then value
      when String        then [value]
      else
        if env_fallback && (from_env = ENV[env_fallback]?.try(&.split(" ")))
          context.renderer.warning_with("Env var `#{env_fallback}` for #{TOOL_NAME} is deprecated. Use tool settings property `#{name}` instead.")
          from_env
        else
          [] of String
        end
      end
    end

    # Returns true if "skip_confirm_with_cordon" is true.
    def skip_confirm_with_cordon? : Bool
      settings.try(&.[SETTING_SKIP_CONFIRM]?) == true
    end

    # Returns true if "execute_through_shell" is true.
    def execute_through_shell? : Bool
      settings.try(&.[SETTING_EXECUTE_THROUGH_SHELL]?) == true
    end

    # Returns the default timeout for shell commands, clamped to MAX_TIMEOUT_SECONDS.
    def default_timeout : Time::Span
      seconds = case raw = settings.try(&.[SETTING_TIMEOUT_SECONDS]?)
                when Int64, Int32 then raw.to_f64
                when Float64      then raw
                else                   DEFAULT_TIMEOUT_SECONDS.to_f64
                end
      seconds = seconds.clamp(1.0, MAX_TIMEOUT_SECONDS.to_f64)
      seconds.seconds
    end

    # Returns a map of command prefixes to timeout in seconds (nil/0 means no timeout).
    def command_timeouts : Hash(String, Time::Span?)
      result = {} of String => Time::Span?
      if raw = settings.try(&.[SETTING_COMMAND_TIMEOUTS]?)
        if raw.is_a?(Hash)
          raw.each do |prefix, val|
            seconds = case val
                      when Int64, Int32 then val.to_f64
                      when Float64      then val
                      else                   nil
                      end
            result[prefix.to_s] = (seconds && seconds > 0) ? seconds.seconds : nil
          end
        end
      end
      result
    end

    # Resolves the timeout for a given command, checking command_timeouts by longest matching prefix
    # before falling back to default_timeout.
    def timeout_for(cmd : String) : Time::Span?
      best_prefix : String? = nil
      best_timeout : Time::Span? = nil
      matched = false

      command_timeouts.each do |prefix, timeout|
        if cmd == prefix || cmd.starts_with?("#{prefix} ")
          if best_prefix.nil? || prefix.size > best_prefix.size
            best_prefix = prefix
            best_timeout = timeout
            matched = true
          end
        end
      end

      matched ? best_timeout : default_timeout
    end

    name TOOL_NAME

    # Don't know what the chell command does, so assume anything is possible
    side_effects SideEffects::CommandExec

    COMMON_DESCRIPTION = "Executes one of the allowed shell commands from within the " \
                         "current project's directory and returns the shell command's output." \
                         "Commands with restricted terms always require approval. " \
                         "Large outputs are truncated (#{MAX_STDOUT} bytes per stream); " \
                         "a `truncated` flag indicates this."
    # Provide a description for the tool
    static_description <<-DESC
      #{COMMON_DESCRIPTION}
      DESC

    runtime_description <<-DESC
      #{COMMON_DESCRIPTION}

      CONSTRAINTS:
      - Allowed commands: #{allowed_commands.join(", ")}
      #{unless run_with_cordon.none?
          "- Cordon (system access protection) mode: #{run_with_cordon}"
        end}
      #{if execute_through_shell?
          "- Execute commands through shell: Enabled"
        end}
      DESC

    # Define the acceptable parameter using the `param` method
    param PARAM_COMMAND, type: Param::Type::Str, required: true,
      description: "The shell command to execute."

    param PARAM_SAVE_PATH, type: Param::Type::Str,
      description: <<-DESCR
        Optional. A file path prefix for saving stdout and stderr to separate files
        (`{prefix}_stdout.txt`, `{prefix}_stderr.txt`). Use `tmp/` for temporary saves.
        DESCR

    param PARAM_OVERWRITE, type: Param::Type::Bool, required: false,
      description: "Optional. Set to true to overwrite existing output files. Default is false."

    # Replace `runner` macro to create with self
    def new_runner : Runner
      Runner.new(self)
    end

    # The Runner class executes the function
    class Runner < LLM::Function::Runner
      include Tools::FileHelper

      private getter func : ShellCommandFunction

      def initialize(@func); end

      # ameba:disable Metrics/CyclomaticComplexity: Clear without splitting up
      def execute(args : JSON::Any) : String
        command = args[PARAM_COMMAND]?.try(&.as_s?) || return error_response("The required 'command' was not specified.")
        command = command.strip
        return error_response("The required 'command' was empty.") if command.empty?

        readonly = func.context.config.session.try(&.readonly?) || false
        save_stdout_path = nil
        save_stderr_path = nil
        if (save_path = args[PARAM_SAVE_PATH]?.try(&.as_s?)) && !save_path.strip.empty?
          begin
            overwrite = args[PARAM_OVERWRITE]?.try(&.as_bool?) || false
            save_stdout_path = confirm_save_path("#{save_path}_stdout.txt", overwrite, readonly: readonly)
            save_stderr_path = confirm_save_path("#{save_path}_stderr.txt", overwrite, readonly: readonly)
          rescue ex
            return error_response(ex.to_s)
          end
        end

        begin
          # Split multiple commands if any so we can check each
          # Non-Windows: && splitting won't work for now since & is forbidden
          multi_commands = command.split(MULTI_CMD_SPLIT_RX).map(&.strip)
          # Make sure each command if safe
          multi_commands.each { |cmd| check_safety(cmd) }
          # Determine if we run with or without cordon
          run_without_cordon = func.run_with_cordon.none?

          # gather up any restricted terms and unapproved commands needing confirmation
          found_restricted = restricted_terms_in(command)
          found_unconfirmed = multi_commands.select { |cmd| requires_confirmation?(cmd) }

          # Confirm for restricted / not approved commands IF
          #   - running without cordon, OR
          #   - running with cordon AND not asked to skip confirm with cordon
          if run_without_cordon || !func.skip_confirm_with_cordon?
            # do any of the commands require confirmation?
            unless found_restricted.empty? && found_unconfirmed.empty?
              unless user_confirms?(command, found_restricted)
                raise PermissionError.new(<<-DENIED)
                  User denied execution of command because:
                  #{"- restricted terms found: #{found_restricted}" unless found_restricted.empty?}
                  #{"- not pre-approved commands found: #{found_unconfirmed}" unless found_unconfirmed.empty?}
                  DENIED
              end
            end
          end

          # Now we can execute the command
          result = if run_without_cordon
                     run_command(command)
                   else
                     run_cordoned_command(command)
                   end
          success_response(command, result, save_stdout_path, save_stderr_path) # output)
        rescue e
          error_response("An error occurred while executing the command: #{e.message}")
        end
      end

      def network_access_allowed?(cmd)
        func.network_allowed_commands.any? do |allowed|
          cmd == allowed || cmd.starts_with?("#{allowed} ")
        end
      end

      def run_command(cmd)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = if func.execute_through_shell?
                   Process.run(cmd,
                     shell: true,
                     output: stdout,
                     error: stderr
                   )
                 else
                   argv = Process.parse_arguments(cmd)
                   Process.run(
                     argv[0],
                     argv[1..],
                     output: stdout,
                     error: stderr
                   )
                 end
        {exit_code: status.exit_code, stdout: stdout.to_s, stderr: stderr.to_s}
      end

      def run_cordoned_command(cmd)
        cmd_policy = Cordon::Policy.build do |policy|
          case func.run_with_cordon
          when .read_only?
            policy.read_only Dir.current
          when .read_write?
            policy.read_write Dir.current
          end
          policy.working_dir = Dir.current
        end
        if runtime_policy = func.context.cordon_policy
          cmd_policy = cmd_policy.merge(runtime_policy)
          # Allow network access IF cordon policy allows networking AND cmd matches the network allowed list
          cmd_policy.allow_network = runtime_policy.allow_network? && network_access_allowed?(cmd)
        end

        timeout = func.timeout_for(cmd)

        # Check
        result = func.context.with_progress("Running") do
          if func.execute_through_shell?
            Cordon.run([cmd], cmd_policy, shell: true, timeout: timeout)
          else
            argv = Process.parse_arguments(cmd)
            Cordon.run(argv, cmd_policy, timeout: timeout)
          end
        end
        {exit_code: result.exit_code, stdout: result.stdout, stderr: result.stderr, timed_out_after: result.timed_out? ? timeout : nil}
      end

      def check_safety(command)
        # MUST prefix-match
        unless func.allowed_commands.any? { |cmd| command == cmd || command.starts_with?("#{cmd} ") }
          raise SafetyError.new("Only the following commands are allowed: #{func.allowed_commands.join(", ")}.")
        end

        if FORBIDDEN_STRINGS.any? { |str| command.includes?(str) }
          raise SafetyError.new("The command contains some of the following forbidden strings: #{FORBIDDEN_STRINGS.join(", ")}")
        end

        # Command matches allowed list, and contains no unsafe strings
        true
      end

      # Returns all restricted terms (array of strings) found in the command
      def restricted_terms_in(command) : Array(String)
        cmd = command.upcase
        # check case insensitively
        func.restricted_terms.select { |term| cmd.includes?(term) }
      end

      def requires_confirmation?(command)
        if func.approved_commands.any? { |cmd| command == cmd || command.starts_with?("#{cmd} ") }
          # And approved command detected
          return false # good to go
        end
        # Confirmation required
        true
      end

      def user_confirms?(command, found_restricted)
        has_restricted = " AND contains restricted terms: #{found_restricted.join(", ")}" unless found_restricted.empty?
        banner = if func.run_with_cordon.none?
                   {
                     safe:    false,
                     message: "UNSAFE command execution, cordon not enabled! Command timeouts are not supported without cordon.",
                   }
                 else
                   {
                     safe:    true,
                     message: "SAFE command execution, cordon enabled.",
                   }
                 end

        func.context.renderer.ask_confirmation?(
          description: "The agent's AI model wants to run the following system command#{has_restricted || ""}",
          subject: command,
          banner: banner
        )
      end

      # Create a success response as a JSON string
      def success_response(command, result, stdout_path : String?, stderr_path : String?)
        save_as_error = nil

        if stdout_path && stderr_path
          # Try and save and return paths on success
          begin
            if func.context.config.session.try(&.readonly?)
              func.context.renderer.warning_with("In readonly mode, still writing to `tmp/` folder: #{stdout_path}, #{stderr_path}")
            end
            mkdir_and_write_file(stdout_path, result[:stdout])
            mkdir_and_write_file(stderr_path, result[:stderr])
            return {RESPONSE_COMMAND => command,
                    RESPONSE_OUTPUT  => {
                      RESPONSE_EXIT_CODE   => result[:exit_code],
                      RESPONSE_STDOUT_FILE => stdout_path,
                      RESPONSE_STDERR_FILE => stderr_path,
                    },
            }.to_json
          rescue ex
            # If writing failes then warn user and proceed to return content (truncated if needed)
            # with a message explaining
            func.context.renderer.warning_with("Unable to save as file, ignoring: #{ex}")
            save_as_error = ex
          end
        end

        # return outputs instead, truncated if necessary
        sout = result[:stdout][0, MAX_STDOUT]
        serr = result[:stderr][0, MAX_STDERR]
        trunc_sout = sout.size < result[:stdout].size
        trunc_serr = serr.size < result[:stderr].size
        message = if timed_out_after = result[:timed_out_after]?
                    "Command timed out after #{timed_out_after.total_seconds}s and was killed."
                  elsif save_as_error
                    "Unable to save as files, sorry: #{save_as_error}"
                  else
                    "OK"
                  end

        {
          RESPONSE_COMMAND => command,
          RESPONSE_OUTPUT  => {
            RESPONSE_EXIT_CODE => result[:exit_code],
            RESPONSE_STDOUT    => {
              content:   sout,
              truncated: trunc_sout,
            },
            RESPONSE_STDERR => {
              content:   serr,
              truncated: trunc_serr,
            },
          },
          RESPONSE_MESSAGE => message,
        }.to_json
      end

      # Create an error response as a JSON string
      private def error_response(message)
        {RESPONSE_ERROR => message}.to_json
      end
    end
  end
end

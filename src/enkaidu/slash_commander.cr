require "../sucre/command_parser"
require "../tools/image_helper"
require "./slash/*"
require "./tools/*"

module Enkaidu::Slash
  # `Slash::Commander` provides the `/` command handling support.
  class Commander
    private getter commands
    private getter include_command = IncludeCommand.new
    private getter session_manager : SessionManager
    private getter macro_helper : MacroProcessingHelper

    delegate query_indicators, take_inclusions!, take_response_schema!, response_json_schema, to: @include_command

    def initialize(@session_manager, @macro_helper)
      @commands = {} of String => Command
      register_commands
    end

    def renderer
      session.renderer
    end

    def session
      @session_manager.current.session
    end

    private def register_commands
      [
        include_command, # tracked locally to access inclusions
        MacroCommand.new(macro_helper),
        McpCommand.new,
        PromptCommand.new(self),
        SessionCommand.new,
        SkillCommand.new,
        StateCommand.new,
        SubAgentCommand.new,
        SystemPromptCommand.new,
        ThinkCommand.new,
        ToolCommand.new,
        ToolsetCommand.new,
        UseMcpCommand.new,
      ].each do |command|
        commands[command.name] = command
      end
    end

    # This class extends Exception. It is a custom error class, so we can raise custom error classes.
    class ArgumentError < Exception; end

    C_BYE  = "/bye"
    C_HELP = "/help"

    H_C_BYE  = "`#{C_BYE}` - Exit Enkaidu"
    H_C_HELP = "`#{C_HELP} [/command]` - Help for all commands in brief, or for a command in detail"

    def help_for(slash_command) : String?
      if command = commands[slash_command]? || commands["/#{slash_command}"]?
        command.help
      end
    end

    @command_names : Array(String)?

    def command_names : Array(String)
      @command_names ||= (commands.map { |name, _| name } << C_BYE << C_HELP).sort!
    end

    def help
      @help ||= String.build do |sio|
        sio.print "- "
        sio.puts H_C_BYE
        sio.print "- "
        sio.puts H_C_HELP
        commands.each_value do |command|
          sio.print "- "
          sio.puts command.brief
        end
        sio.puts
        sio.puts "Enter each command without arguments to get help on using the command"
      end
    end

    # Returns :done if user says `/bye`
    def make_it_so(q)
      state = nil
      cmd = CommandParser.new(q)

      case cmd_name = cmd.arg_at?(0)
      when C_BYE
        state = :done
      when C_HELP
        if (cmd_name = cmd.arg_at?(1)) && (command = commands[cmd_name]?)
          renderer.respond_with "", help: command.help, markdown: true
        else
          renderer.respond_with "", help: help, markdown: true
        end
      else
        if command = commands[cmd_name]?
          command.handle(session_manager, cmd)
        else
          renderer.warning_with("Unknown command: #{q}")
        end
      end
      state
    end
  end
end

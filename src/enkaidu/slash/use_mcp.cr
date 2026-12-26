require "./command"
require "./mcp"

module Enkaidu::Slash
  class UseMcpCommand < Command
    NAME = "/use_mcp"

    HELP_BRIEF = "(Deprecated: use /mcp connect) `#{NAME} <NAME> | <URL>...` - Connect to MCP server"

    HELP = <<-HELP2
      `#{NAME} <NAME>`

      `#{NAME} <URL> [auth_env=<ENVARNAME>] [transport=auto|legacy|http]`
      - Connect with the specified MCP server and register any available tools
        for use with subsequent queries
      - MCP server can be specified with URL or name from the config file
      - When loading with a URL
        - Optionally specify the transport type; defaults to `auto`
        - Optionally specify name of environment variable that contains the
          authentication token if needed.
      HELP2

    def name : String
      NAME
    end

    def brief : String
      HELP_BRIEF
    end

    def help : String
      HELP
    end

    def handle(session_manager : SessionManager, cmd : CommandParser)
      session = session_manager.current.session
      session.renderer.warning_with("`/use_mcp` is deprecated; use `/mcp connect` instead.", markdown: true)
      begin
        # Check if command meets expectation
        if cmd.expect?(NAME, String)
          McpCommand.connect(session, cmd, arg_index: 1)
        elsif cmd.expect?(NAME, String, auth_env: String?, transport: ["auto", "legacy", "http", nil])
          McpCommand.connect_with_url(session, cmd, arg_index: 1)
        else
          raise ArgumentError.new("ERROR: Unknown or incomplete sub-command: '#{cmd.input}'")
        end
      rescue e : ArgumentError
        session.renderer.warning_with(e.message || e.class.name, help: HELP, markdown: true)
      end
    end
  end
end

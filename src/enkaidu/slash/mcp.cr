require "./command"

module Enkaidu::Slash
  class McpCommand < Command
    NAME = "/mcp"

    HELP_BRIEF = "`#{NAME} [<sub-command>]` - Connect to or list MCP servers"

    HELP = <<-HELP2
      `#{NAME} connect <NAME>`

      `#{NAME} connect <URL> [auth_env=<ENVARNAME>] [transport=auto|legacy|http]`
      - Connect with the specified MCP server and register any available tools
        for use with subsequent queries
      - MCP server can be specified with URL or name from the config file
      - When loading with a URL
        - Optionally specify the transport type; defaults to `auto`
        - Optionally specify name of environment variable that contains the
          authentication token if needed.

      `#{NAME} ls`
      - List active MCP server connections

      `#{NAME} servers`
      - List pre-defined MCP servers from configuration

      `#{NAME} info <NAME_OR_URL>`
      - Display capabilities, server metadata, tools, and prompts for a connected MCP server

      `#{NAME} disconnect <NAME_OR_URL>`
      - Disconnect from a connected MCP server and unregister its tools and prompts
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
      begin
        if cmd.expect?(NAME, "ls")
          list_connections(session)
        elsif cmd.expect?(NAME, "servers")
          list_servers(session)
        elsif cmd.expect?(NAME, "info", String)
          show_info(session, cmd.arg_at?(2).as(String))
        elsif cmd.expect?(NAME, "disconnect", String)
          disconnect(session, cmd.arg_at?(2).as(String))
        elsif cmd.expect?(NAME, "connect", String)
          self.class.connect(session, cmd, arg_index: 2)
        elsif cmd.expect?(NAME, "connect", String, auth_env: String?, transport: ["auto", "legacy", "http", nil])
          self.class.connect_with_url(session, cmd, arg_index: 2)
        else
          raise ArgumentError.new("ERROR: Unknown or incomplete sub-command: '#{cmd.input}'")
        end
      rescue e : ArgumentError
        session.renderer.warning_with(e.message || e.class.name, help: HELP, markdown: true)
      end
    end

    def self.connect(session, cmd : CommandParser, arg_index : Int32 = 2)
      first_arg = cmd.arg_at?(arg_index)
      raise ArgumentError.new("No MCP server URL or name given.") if first_arg.nil?

      uri = URI.parse(first_arg.as(String))
      if uri.scheme.nil?
        session.use_mcp_by(first_arg.as(String))
      else
        connect_with_url(session, cmd, arg_index: arg_index)
      end
    end

    def self.connect_with_url(session, cmd : CommandParser, arg_index : Int32 = 2)
      auth_key = nil

      raise ArgumentError.new("ERROR: Specify URL to the MCP server") if (url = cmd.arg_at?(arg_index)).nil?
      if (auth_env = cmd.arg_named?("auth_env").try(&.as(String))) && (auth_key = ENV[auth_env]?).nil?
        raise ArgumentError.new("ERROR: Unable to find environment variable: #{auth_env}.")
      end

      if cmd.arg_named?("transport") == "legacy"
        session.renderer.warning_with("transport=legacy is deprecated; mcpc v0.2.0 uses Streamable HTTP with automatic protocol detection.")
      end

      session.use_mcp_server url.as(String), bearer_token: auth_key
    end

    private def list_connections(session)
      connections = session.mcp_connections
      if connections.empty?
        session.renderer.respond_with("No active MCP server connections.")
      else
        table = String.build do |io|
          io << "| Name | URL |\n"
          io << "|---|---|\n"
          connections.each do |conn|
            name = conn.config_name || "(direct)"
            io << "| " << escape_cell(name) << " | " << escape_cell(conn.uri) << " |\n"
          end
        end
        session.renderer.respond_with("Connected MCP servers:", help: table, markdown: true)
      end
    end

    private def list_servers(session)
      servers = session.opts.config.try(&.mcp_servers)
      if servers.nil? || servers.empty?
        session.renderer.respond_with("No MCP servers configured.")
      else
        table = String.build do |io|
          io << "| Name | URL |\n"
          io << "|---|---|\n"
          servers.each do |name, server|
            io << "| " << escape_cell(name) << " | " << escape_cell(server.url) << " |\n"
          end
        end
        session.renderer.respond_with("Pre-defined MCP servers:", help: table, markdown: true)
      end
    end

    private def show_info(session, target : String)
      conn = session.mcp_connections.find do |connection|
        connection.config_name == target || connection.uri == target || connection.server.implementation.try(&.name) == target
      end

      if conn.nil?
        session.renderer.warning_with("No connected MCP server matching '#{target}'.")
        return
      end

      caps = conn.server.capabilities
      details = String.build do |io|
        append_server_metadata(io, conn)
        append_tools(io, conn) if caps.tools?
        append_prompts(io, conn) if caps.prompts?
      end

      session.renderer.respond_with("MCP server info:", help: details, markdown: true)
    end

    private def disconnect(session, target : String)
      conn = session.mcp_connections.find do |connection|
        connection.config_name == target || connection.uri == target || connection.server.implementation.try(&.name) == target
      end

      if conn.nil?
        session.renderer.warning_with("No connected MCP server matching '#{target}'.")
        return
      end

      session.disconnect_mcp(conn)
      label = conn.config_name || conn.uri
      session.renderer.info_with("Disconnected from MCP server: #{label}.")
    end

    private def append_server_metadata(io : IO, conn : McpConnection)
      server = conn.server
      io << "- **Config Name:** " << (conn.config_name || "(direct)") << "\n"
      io << "- **URL:** " << conn.uri << "\n"
      if impl = server.implementation
        title_suffix = impl.title ? " (#{impl.title})" : ""
        io << "- **Server:** " << impl.name << " " << impl.version << title_suffix << "\n"
      end
      stateless_suffix = server.stateless? ? " (stateless)" : ""
      io << "- **Protocol Version:** " << server.protocol_version << stateless_suffix << "\n"
      io << "- **Capabilities:** " << format_capabilities(server.capabilities) << "\n"

      if (instructions = server.instructions) && !instructions.empty?
        io << "\n### Instructions\n" << instructions << "\n"
      end
    end

    private def format_capabilities(caps : MCPC::ServerCapabilities) : String
      enabled = [] of String
      enabled << "tools" if caps.tools?
      enabled << "resources" if caps.resources?
      enabled << "prompts" if caps.prompts?
      enabled << "logging" if caps.logging?
      enabled.empty? ? "None" : enabled.join(", ")
    end

    private def append_tools(io : IO, conn : McpConnection)
      io << "\n### Tools\n"
      tools = conn.list_tools
      if tools.empty?
        io << "No tools available.\n"
        return
      end

      io << "| Tool | Description |\n"
      io << "|---|---|\n"
      tools.each do |tool|
        io << "| " << escape_cell(tool.name) << " | " << escape_cell(tool.description || "") << " |\n"
      end
    rescue ex
      io << "Error listing tools: " << (ex.message || ex.class.name) << "\n"
    end

    private def append_prompts(io : IO, conn : McpConnection)
      io << "\n### Prompts\n"
      prompts = conn.list_prompts
      if prompts.empty?
        io << "No prompts available.\n"
        return
      end

      io << "| Prompt | Description |\n"
      io << "|---|---|\n"
      prompts.each do |prompt|
        io << "| " << escape_cell(prompt.name) << " | " << escape_cell(prompt.description || "") << " |\n"
      end
    rescue ex
      io << "Error listing prompts: " << (ex.message || ex.class.name) << "\n"
    end

    private def escape_cell(text : String) : String
      text.gsub("|", "\\|").gsub("\n", " ")
    end
  end
end

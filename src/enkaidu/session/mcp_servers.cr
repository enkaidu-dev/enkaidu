module Enkaidu
  class Session
    module McpServers
      def disconnect_mcp(conn : McpConnection)
        conn.close
        mcp_connections.delete(conn)

        mcp_functions.reject! do |func|
          if func.mcpc == conn
            chat.without_tool(func.name)
            true
          else
            false
          end
        end

        mcp_prompts.reject! do |prompt|
          if prompt.mcpc == conn
            prompts_by_name.delete(prompt.name)
            true
          else
            false
          end
        end
      end

      def unload_all_mcp_servers
        mcp_functions.clear
        mcp_prompts.clear
        mcp_connections.each do |conn|
          renderer.info_with("MCP server connection unloaded: #{conn.uri}.")
          conn.close
        end
        mcp_connections.clear
      end

      # Use MCP server by config_name, retrieved from Config.
      def use_mcp_by(config_name : String)
        return unless config = opts.config

        mcp_server = config.mcp_servers.try &.[config_name]?
        if mcp_server.nil?
          renderer.warning_with("No MCP server found in the config under the name: #{config_name}.")
          return
        end

        if mcp_server.transport == "legacy"
          renderer.warning_with("MCP server '#{config_name}' specifies transport=legacy, which is deprecated; mcpc v0.2.0 uses Streamable HTTP with automatic protocol detection.")
        end

        use_mcp_server(mcp_server.url, bearer_token: mcp_server.bearer_auth_token, config_name: config_name)
      end

      def use_mcp_server(url : String, bearer_token : String? = nil, config_name : String? = nil)
        if opts.trace_mcp?
          MCPC::Log.level = ::Log::Severity::Debug
        end

        headers = MCPC::Transport::Headers.new
        headers["Authorization"] = "Bearer #{bearer_token}" if bearer_token

        client = MCPC::Client.http(url, headers)
        client.connect

        mcpc = McpConnection.new(client, url, config_name: config_name)
        renderer.mcp_initialized(mcpc.uri)
        mcp_connections << mcpc

        tool_defs = mcpc.list_tools
        unless tool_defs.empty?
          renderer.mcp_tools_found(tool_defs.size)
          tool_defs.each do |tool|
            func = MCPFunction.new(tool, mcpc, cli: self)
            mcp_functions << func
            chat.with_tool(func)
          end
        end

        if mcpc.server.capabilities.prompts?
          prompt_defs = mcpc.list_prompts
          unless prompt_defs.empty?
            renderer.mcp_prompts_found(prompt_defs.size)
            prompt_defs.each do |prompt_spec|
              prompt = MCPPrompt.new(prompt_spec, mcpc, cli: self)
              mcp_prompts << prompt
              register_prompt_by_name(prompt.name, prompt)
            end
          end
        end
      rescue ex
        handle_mcpc_error(ex)
      end

      def handle_mcpc_error(ex)
        renderer.mcp_error(ex)
      end
    end
  end
end

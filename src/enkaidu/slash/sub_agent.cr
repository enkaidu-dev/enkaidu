require "./command"

module Enkaidu::Slash
  class SubAgentCommand < Command
    NAME = "/sub_agent"

    HELP_BRIEF = "`#{NAME} [<sub-command>]` - List available sub-agents or refresh the sub-agent catalog"

    HELP = <<-HELP2
      `#{NAME} ls`
      - List the sub-agents available in this session

      `#{NAME} refresh`
      - Rescan the profile's `subagents/` folder, refresh the sub-agent catalog,
        and re-render the system prompt so newly added sub-agents are picked up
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
          respond_with_sub_agent_list(session)
        elsif cmd.expect?(NAME, "refresh")
          catalog = session.opts.profile.reload_sub_agents
          session.refresh_system_message
          session.renderer.respond_with(
            "Sub-agent catalog refreshed: #{catalog.size} sub-agent(s) available.", markdown: true)
        else
          raise ArgumentError.new("ERROR: Unknown or incomplete sub-command: '#{cmd.input}'")
        end
      rescue e : ArgumentError
        session.renderer.warning_with(e.message || e.class.name, help: HELP, markdown: true)
      end
    end

    private def respond_with_sub_agent_list(session)
      catalog = session.opts.profile.sub_agents
      if catalog.empty?
        session.renderer.respond_with("No sub-agents available.")
      else
        table = String.build do |io|
          io << "| Name | Description | Model | Toolsets | Global State | Shell Commands | Skills |\n"
          io << "|---|---|---|---|---|---|---|\n"
          catalog.each do |sub_agent|
            io << "| " << escape_cell(sub_agent.name) << " | "
            io << escape_cell(sub_agent.description) << " | "
            io << escape_cell(sub_agent.model || "-") << " | "
            if (toolsets = sub_agent.toolsets).nil? || toolsets.empty?
              io << "-"
            else
              formatted = toolsets.map do |toolset|
                case toolset
                when String then toolset
                else             "#{toolset[:name]}(#{toolset[:select].join(", ")})"
                end
              end
              io << escape_cell(formatted.join(", "))
            end
            io << " | " << (sub_agent.allow_global_state.nil? ? "-" : sub_agent.allow_global_state.to_s)
            io << " | " << (sub_agent.allow_shell_commands.nil? ? "-" : sub_agent.allow_shell_commands.to_s)
            io << " | " << (sub_agent.allow_skills.nil? ? "-" : sub_agent.allow_skills.to_s)
            io << " |\n"
          end
        end
        session.renderer.respond_with("", help: table, markdown: true)
      end
    end

    private def escape_cell(text : String) : String
      text.gsub("|") { "\\|" }.gsub(/\r?\n/, " ").strip
    end
  end
end

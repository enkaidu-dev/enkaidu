require "./command"

module Enkaidu::Slash
  class SkillCommand < Command
    NAME = "/skill"

    HELP_BRIEF = "`#{NAME} [<sub-command>]` - List available skills or refresh the skill catalog"

    HELP = <<-HELP2
      `#{NAME} ls`
      - List the skills available in this session

      `#{NAME} refresh`
      - Rescan the skill source roots, refresh this session's skill catalog,
        and re-render the system prompt so newly installed skills are picked up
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
          respond_with_skill_list(session)
        elsif cmd.expect?(NAME, "refresh")
          catalog = session.refresh_skill_catalog
          session.renderer.respond_with(
            "Skill catalog refreshed: #{catalog.size} skill(s) available.", markdown: true)
        else
          raise ArgumentError.new("ERROR: Unknown or incomplete sub-command: '#{cmd.input}'")
        end
      rescue e : ArgumentError
        session.renderer.warning_with(e.message || e.class.name, help: HELP, markdown: true)
      end
    end

    private def respond_with_skill_list(session)
      catalog = session.skill_catalog
      if catalog.empty?
        session.renderer.respond_with("No skills available.")
      else
        table = String.build do |io|
          io << "| Name | Description |\n"
          io << "|---|---|\n"
          catalog.each do |skill|
            io << "| " << escape_cell(skill.name) << " | " << escape_cell(skill.description) << " |\n"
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

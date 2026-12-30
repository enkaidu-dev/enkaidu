require "file_utils"
require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Slash `/skill ls|refresh` -- lists the session's skill catalog or rescans
# the skill source roots and re-renders the system prompt.
#
# Source facts (src/enkaidu/slash/skill.cr):
# - `ls` with an empty catalog responds "No skills available."; otherwise a
#   Markdown table ("| Name | Description |" header) is passed as the `help:`
#   argument of `respond_with("", help: table, markdown: true)`.
# - `refresh` calls `Session#refresh_skill_catalog` and responds
#   "Skill catalog refreshed: N skill(s) available."
# - Any other sub-command raises and is rendered via `warning_with` with the
#   command help attached.
#
# No live LLM calls: everything runs inside `with_ollama_envs`.

# Renderer that captures the `help:`/`markdown:` arguments of `respond_with`
# and the `help:` argument of `warning_with`, in addition to the messages.
class SlashSkillSpecRenderer < EnkaiduWiretapTestRenderer
  getter skill_spec_helps = [] of String?
  getter skill_spec_markdowns = [] of Bool
  getter warning_helps = [] of String?

  def respond_with(message, help = nil, markdown = false) : Nil
    @skill_spec_helps << help
    @skill_spec_markdowns << markdown
    super
  end

  def warning_with(message, help = nil, markdown = false) : Nil
    @warning_helps << help
    super
  end
end

# Options with a caller-supplied profile, mirroring the pattern used by
# session_skills_spec.cr but with a distinct class name so multiple spec
# files can compile into the same program.
class SlashSkillTestOptions < EnkaiduUniqueModelTestOptions
  def initialize(renderer : Enkaidu::SessionRenderer, yaml : String, @custom_profile : Enkaidu::Env::Profile)
    super(renderer, yaml)
  end

  def profile : Enkaidu::Env::Profile
    @custom_profile
  end
end

# Run a block with `Dir.current` set to a fresh temporary directory so that
# skills discovery under `.enkaidu/skills` is scoped to the test.
private def with_slash_skill_temp_dir(&)
  tmp = File.join(Dir.tempdir, "enkaidu_slash_skill_spec_#{Random.rand(1_000_000)}")
  FileUtils.mkdir_p(tmp)
  prev = Dir.current
  Dir.cd(tmp) do
    begin
      yield tmp
    ensure
      Dir.cd(prev)
      FileUtils.rm_rf(tmp)
    end
  end
end

# Writes a skill: a directory containing a `SKILL.md` with the given
# description (a skill is always a folder with a `SKILL.md`).
private def write_slash_skill(dir : String, description : String)
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "SKILL.md"), "---\ndescription: #{description}\n---\nDo the thing.\n")
end

Spectator.describe "Slash /skill" do
  include EnkaiduSessionWiretapHelpers

  let(:slash_command) { Enkaidu::Slash::SkillCommand.new }

  it "responds 'No skills available.' when the catalog is empty" do
    with_ollama_envs do
      with_slash_skill_temp_dir do |tmp|
        renderer = SlashSkillSpecRenderer.new
        yaml = <<-YAML
        session:
          skills:
            allow: [profile]
        YAML
        profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
        options = SlashSkillTestOptions.new(renderer, yaml, profile)
        session = EnkaiduWiretapTestSession.new(renderer, options)
        manager = Enkaidu::SessionManager.new(session)

        messages_before = renderer.responses.size
        slash_command.handle(manager, CommandParser.new("/skill ls"))

        expect(renderer.responses[messages_before..]).to eq(["No skills available."])
      end
    end
  end

  it "lists skills as a Markdown table when the catalog is non-empty" do
    with_ollama_envs do
      with_slash_skill_temp_dir do |tmp|
        write_slash_skill(File.join(tmp, ".enkaidu", "skills", "reviewer"), "Reviews code changes")

        renderer = SlashSkillSpecRenderer.new
        yaml = <<-YAML
        session:
          skills:
            allow: [profile]
        YAML
        profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
        options = SlashSkillTestOptions.new(renderer, yaml, profile)
        session = EnkaiduWiretapTestSession.new(renderer, options)
        manager = Enkaidu::SessionManager.new(session)

        messages_before = renderer.responses.size
        slash_command.handle(manager, CommandParser.new("/skill ls"))

        # The table is passed via `help:`, the message itself is empty.
        expect(renderer.responses[messages_before..]).to eq([""])
        expect(renderer.skill_spec_markdowns.last).to be_true
        expect(renderer.skill_spec_helps.last).to eq(
          "| Name | Description |\n" \
          "|---|---|\n" \
          "| reviewer | Reviews code changes |\n"
        )
      end
    end
  end

  it "refresh picks up a skill installed after the session started" do
    with_ollama_envs do
      with_slash_skill_temp_dir do |tmp|
        renderer = SlashSkillSpecRenderer.new
        yaml = <<-YAML
        session:
          skills:
            allow: [profile]
        YAML
        profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
        options = SlashSkillTestOptions.new(renderer, yaml, profile)
        session = EnkaiduWiretapTestSession.new(renderer, options)
        manager = Enkaidu::SessionManager.new(session)

        # The catalog is memoized (and empty) before the new skill exists.
        expect(session.skill_catalog.empty?).to be_true
        expect(session.system_message).to_not contain("<skills>")

        write_slash_skill(File.join(tmp, ".enkaidu", "skills", "reviewer"), "Reviews code changes")

        messages_before = renderer.responses.size
        slash_command.handle(manager, CommandParser.new("/skill refresh"))

        expect(renderer.responses[messages_before..])
          .to eq(["Skill catalog refreshed: 1 skill(s) available."])
        expect(session.skill_catalog["reviewer"]?.try(&.description)).to eq("Reviews code changes")
        # The system prompt was re-rendered with the refreshed catalog.
        expect(session.system_message).to contain("<skills>")
        expect(session.system_message).to contain("| reviewer | Reviews code changes |")
      end
    end
  end

  it "warns with help text for an unknown sub-command" do
    with_ollama_envs do
      renderer = SlashSkillSpecRenderer.new
      options = EnkaiduUniqueModelTestOptions.new(renderer, "")
      session = EnkaiduWiretapTestSession.new(renderer, options)
      manager = Enkaidu::SessionManager.new(session)

      warnings_before = renderer.warnings.size
      slash_command.handle(manager, CommandParser.new("/skill bogus"))

      new_warnings = renderer.warnings[warnings_before..]
      expect(new_warnings.size).to eq(1)
      expect(new_warnings.first).to eq("ERROR: Unknown or incomplete sub-command: '/skill bogus'")

      help = renderer.warning_helps.last
      expect(help).not_to be_nil
      expect(help.not_nil!).to contain("`/skill ls`")
      expect(help.not_nil!).to contain("`/skill refresh`")
    end
  end
end
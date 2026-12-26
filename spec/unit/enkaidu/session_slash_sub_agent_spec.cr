require "file_utils"
require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Slash `/sub_agent ls|refresh` -- lists the profile's sub-agent catalog or
# rescans the profile's `subagents/` folder and re-renders the system prompt.
#
# Source facts (src/enkaidu/slash/sub_agent.cr):
# - `ls` with an empty catalog responds "No sub-agents available."; otherwise
#   a Markdown table ("| Name | Description | Model | Tools |" header) is
#   passed as the `help:` argument of `respond_with("", help: table, ...)`.
#   Missing model and nil/empty tools each render as "-".
# - `refresh` calls `Env::Profile#reload_sub_agents` and then
#   `Session#refresh_system_message`, responding
#   "Sub-agent catalog refreshed: N sub-agent(s) available."
# - Any other sub-command raises and is rendered via `warning_with` with the
#   command help attached.
#
# Sub-agents come from `session.opts.profile`, so these specs inject a
# profile backed by a temp directory (mirroring session_sub_agents_spec.cr).

# Renderer that captures the `help:`/`markdown:` arguments of `respond_with`
# and the `help:` argument of `warning_with`, in addition to the messages.
class SlashSubAgentSpecRenderer < EnkaiduWiretapTestRenderer
  getter sub_agent_spec_helps = [] of String?
  getter sub_agent_spec_markdowns = [] of Bool
  getter warning_helps = [] of String?

  def respond_with(message, help = nil, markdown = false) : Nil
    @sub_agent_spec_helps << help
    @sub_agent_spec_markdowns << markdown
    super
  end

  def warning_with(message, help = nil, markdown = false) : Nil
    @warning_helps << help
    super
  end
end

# Options with a caller-supplied profile, mirroring session_sub_agents_spec.cr
# but with a distinct class name so multiple spec files compile together.
class SlashSubAgentTestOptions < EnkaiduUniqueModelTestOptions
  def initialize(renderer : Enkaidu::SessionRenderer, yaml : String, @custom_profile : Enkaidu::Env::Profile)
    super(renderer, yaml)
  end

  def profile : Enkaidu::Env::Profile
    @custom_profile
  end
end

private def with_slash_sub_agent_temp_dir(&)
  tmp = File.join(Dir.tempdir, "enkaidu_slash_sub_agent_spec_#{Random.rand(1_000_000)}")
  FileUtils.mkdir_p(tmp)
  begin
    yield tmp
  ensure
    FileUtils.rm_rf(tmp)
  end
end

private def write_slash_sub_agent(dir : String, file_name : String, front_matter : String)
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, file_name), <<-MD)
  ---
  #{front_matter}
  ---
  Guidance for #{file_name}.
  MD
end

Spectator.describe "Slash /sub_agent" do
  include EnkaiduSessionWiretapHelpers

  let(:slash_command) { Enkaidu::Slash::SubAgentCommand.new }

  it "responds 'No sub-agents available.' when the catalog is empty" do
    with_ollama_envs do
      with_slash_sub_agent_temp_dir do |tmp|
        renderer = SlashSubAgentSpecRenderer.new
        profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
        options = SlashSubAgentTestOptions.new(renderer, "", profile)
        session = EnkaiduWiretapTestSession.new(renderer, options)
        manager = Enkaidu::SessionManager.new(session)

        messages_before = renderer.responses.size
        slash_command.handle(manager, CommandParser.new("/sub_agent ls"))

        expect(renderer.responses[messages_before..]).to eq(["No sub-agents available."])
      end
    end
  end

  it "lists sub-agents with model and toolsets, rendering missing ones as '-'" do
    with_ollama_envs do
      with_slash_sub_agent_temp_dir do |tmp|
        subagents_dir = File.join(tmp, ".enkaidu", "subagents")
        write_slash_sub_agent(subagents_dir, "researcher.md", <<-FM)
        name: researcher
        description: Searches and synthesizes codebase information
        model: claude-sonnet-4-20250514
        toolsets:
          - filesystem
          - search
        FM
        write_slash_sub_agent(subagents_dir, "helper.md", <<-FM)
        name: helper
        description: Helps with tasks
        FM

        renderer = SlashSubAgentSpecRenderer.new
        profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
        options = SlashSubAgentTestOptions.new(renderer, "", profile)
        session = EnkaiduWiretapTestSession.new(renderer, options)
        manager = Enkaidu::SessionManager.new(session)

        messages_before = renderer.responses.size
        slash_command.handle(manager, CommandParser.new("/sub_agent ls"))

        expect(renderer.responses[messages_before..]).to eq([""])
        expect(renderer.sub_agent_spec_markdowns.last).to be_true
        # The catalog hash preserves file load order (sorted by the loader).
        expect(renderer.sub_agent_spec_helps.last).to eq(
          "| Name | Description | Model | Toolsets | Global State | Shell Commands | Skills |\n" \
          "|---|---|---|---|---|---|---|\n" \
          "| helper | Helps with tasks | - | - | - | - | - |\n" \
          "| researcher | Searches and synthesizes codebase information | claude-sonnet-4-20250514 | filesystem, search | - | - | - |\n"
        )
      end
    end
  end

  it "refresh picks up a sub-agent added after the session started" do
    with_ollama_envs do
      with_slash_sub_agent_temp_dir do |tmp|
        FileUtils.mkdir_p(File.join(tmp, ".enkaidu", "subagents"))

        renderer = SlashSubAgentSpecRenderer.new
        profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
        options = SlashSubAgentTestOptions.new(renderer, "", profile)
        session = EnkaiduWiretapTestSession.new(renderer, options)
        manager = Enkaidu::SessionManager.new(session)

        # The catalog is empty before the new sub-agent exists.
        expect(options.profile.sub_agents.empty?).to be_true

        write_slash_sub_agent(
          File.join(tmp, ".enkaidu", "subagents"),
          "helper.md",
          "name: helper\ndescription: Helps with tasks"
        )

        messages_before = renderer.responses.size
        slash_command.handle(manager, CommandParser.new("/sub_agent refresh"))

        expect(renderer.responses[messages_before..])
          .to eq(["Sub-agent catalog refreshed: 1 sub-agent(s) available."])
        expect(options.profile.sub_agents["helper"]?.try(&.description)).to eq("Helps with tasks")
      end
    end
  end

  it "warns with help text for an unknown sub-command" do
    with_ollama_envs do
      renderer = SlashSubAgentSpecRenderer.new
      options = EnkaiduUniqueModelTestOptions.new(renderer, "")
      session = EnkaiduWiretapTestSession.new(renderer, options)
      manager = Enkaidu::SessionManager.new(session)

      warnings_before = renderer.warnings.size
      slash_command.handle(manager, CommandParser.new("/sub_agent bogus"))

      new_warnings = renderer.warnings[warnings_before..]
      expect(new_warnings.size).to eq(1)
      expect(new_warnings.first).to eq("ERROR: Unknown or incomplete sub-command: '/sub_agent bogus'")

      help = renderer.warning_helps.last
      expect(help).not_to be_nil
      expect(help.not_nil!).to contain("`/sub_agent ls`")
      expect(help.not_nil!).to contain("`/sub_agent refresh`")
    end
  end

  describe "Env::Profile#reload_sub_agents" do
    it "reloads the catalog from the profile's subagents folder" do
      with_slash_sub_agent_temp_dir do |tmp|
        FileUtils.mkdir_p(File.join(tmp, ".enkaidu"))
        renderer = EnkaiduWiretapTestRenderer.new
        profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)

        # Without a `subagents/` folder the catalog is empty.
        expect(profile.sub_agents.empty?).to be_true

        write_slash_sub_agent(
          File.join(tmp, ".enkaidu", "subagents"),
          "helper.md",
          "name: helper\ndescription: Helps with tasks"
        )

        catalog = profile.reload_sub_agents
        expect(catalog.size).to eq(1)
        expect(profile.sub_agents["helper"]?.try(&.description)).to eq("Helps with tasks")
      end
    end
  end
end

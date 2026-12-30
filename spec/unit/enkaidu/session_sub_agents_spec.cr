require "file_utils"
require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

class SubAgentProbeSession < EnkaiduWiretapTestSession
  def system_message
    chat.system_message
  end

  def tool_names : Array(String)
    names = [] of String
    chat.each_tool { |t| names << t.name }
    names
  end

  def probe_llm_config
    @llm_config
  end

  def probe_model_config
    @model_config
  end

  def probe_chat_model
    chat.model
  end

  def probe_connection
    @connection
  end
end

class SubAgentTestOptions < EnkaiduUniqueModelTestOptions
  def initialize(renderer : Enkaidu::SessionRenderer, yaml : String, @custom_profile : Enkaidu::Env::Profile)
    super(renderer, yaml)
  end

  def profile : Enkaidu::Env::Profile
    @custom_profile
  end
end

private def with_temp_profile_dir(&)
  tmp = File.join(Dir.tempdir, "enkaidu_subagent_profile_spec_#{Random.rand(1_000_000)}")
  FileUtils.mkdir_p(tmp)
  begin
    yield tmp
  ensure
    FileUtils.rm_rf(tmp)
  end
end

Spectator.describe "Enkaidu::Session sub-agent behaviors" do
  include EnkaiduSessionWiretapHelpers

  describe "system_prompt <subagent-guidance>" do
    it "embeds <subagent-guidance> when sub_agent is true and guidance is non-empty" do
      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        base = SubAgentProbeSession.new(renderer, options)

        forked = SubAgentProbeSession.new(
          base,
          sub_agent: true,
          sub_agent_guidance: "  Focus only on unit tests.  "
        )

        expect(forked.system_message).to contain("<subagent-guidance>\nFocus only on unit tests.\n</subagent-guidance>")
      end
    end

    it "omits <subagent-guidance> when guidance is nil or empty, or when sub_agent is false" do
      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        base = SubAgentProbeSession.new(renderer, options)

        nil_guidance = SubAgentProbeSession.new(base, sub_agent: true, sub_agent_guidance: nil)
        empty_guidance = SubAgentProbeSession.new(base, sub_agent: true, sub_agent_guidance: "")
        not_sub_agent = SubAgentProbeSession.new(base, sub_agent: false, sub_agent_guidance: "Ignored guidance")

        expect(nil_guidance.system_message).to_not contain("<subagent-guidance>")
        expect(empty_guidance.system_message).to_not contain("<subagent-guidance>")
        expect(not_sub_agent.system_message).to_not contain("<subagent-guidance>")
      end
    end
  end

  describe "system_prompt <subagents> catalog" do
    it "includes <subagents> when allow_sub_agents? is true and profile.sub_agents is non-empty" do
      with_ollama_envs do
        with_temp_profile_dir do |profile_dir|
          subagents_dir = File.join(profile_dir, ".enkaidu", "subagents")
          FileUtils.mkdir_p(subagents_dir)
          File.write(File.join(subagents_dir, "reviewer.md"), <<-MD)
          ---
          name: reviewer
          description: Reviews code changes
          ---
          Check for bugs.
          MD

          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            allow_sub_agents: true
          YAML
          profile = Enkaidu::Env::Profile.new(profile_dir, renderer, quiet: true)
          options = SubAgentTestOptions.new(renderer, yaml, profile)
          session = SubAgentProbeSession.new(renderer, options)

          expect(session.system_message).to contain("<subagents>")
          expect(session.system_message).to contain("<subagent name=\"reviewer\">")
          expect(session.system_message).to contain("</subagents>")
        end
      end
    end

    it "omits <subagents> when allow_sub_agents? is false or catalog is empty" do
      with_ollama_envs do
        with_temp_profile_dir do |profile_dir|
          subagents_dir = File.join(profile_dir, ".enkaidu", "subagents")
          FileUtils.mkdir_p(subagents_dir)
          File.write(File.join(subagents_dir, "reviewer.md"), <<-MD)
          ---
          name: reviewer
          description: Reviews code changes
          ---
          Check for bugs.
          MD

          renderer = EnkaiduWiretapTestRenderer.new

          # allow_sub_agents: false with non-empty catalog
          yaml_disabled = <<-YAML
          session:
            allow_sub_agents: false
          YAML
          profile_with_agents = Enkaidu::Env::Profile.new(profile_dir, renderer, quiet: true)
          options_disabled = SubAgentTestOptions.new(renderer, yaml_disabled, profile_with_agents)
          session_disabled = SubAgentProbeSession.new(renderer, options_disabled)
          expect(session_disabled.system_message).to_not contain("<subagents>")

          # allow_sub_agents: true with empty catalog
          with_temp_profile_dir do |empty_dir|
            yaml_enabled = <<-YAML
            session:
              allow_sub_agents: true
            YAML
            empty_profile = Enkaidu::Env::Profile.new(empty_dir, renderer, quiet: true)
            options_empty = SubAgentTestOptions.new(renderer, yaml_enabled, empty_profile)
            session_empty = SubAgentProbeSession.new(renderer, options_empty)
            expect(session_empty.system_message).to_not contain("<subagents>")
          end
        end
      end
    end
  end

  describe "fork with tools filter" do
    it "filters forked session tools to requested names, handles empty/unknown gracefully, and preserves all when nil" do
      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        base = SubAgentProbeSession.new(renderer, options)

        tool1 = Tools::DateAndTime::GetCurrentDatetimeTool.new(renderer)
        tool2 = TestEchoTool.new
        base.install_tool(tool1)
        base.install_tool(tool2)

        # toolsets: nil preserves all parent tools
        forked_all = SubAgentProbeSession.new(base, toolsets: nil)
        expect(forked_all.tool_names).to contain(tool1.name)
        expect(forked_all.tool_names).to contain(tool2.name)

        # toolsets: [{name: "TextEditing", select: ["read_text"]}] loads that toolset instead of parent's built-in tools
        forked_filtered = SubAgentProbeSession.new(base, toolsets: [{name: "TextEditing", select: ["read_text"]}] of Enkaidu::Env::SubAgentDefinition::ToolsetSpec)
        expect(forked_filtered.tool_names).to eq(["read_text"])

        # toolsets: [] results in no tools
        forked_empty = SubAgentProbeSession.new(base, toolsets: [] of Enkaidu::Env::SubAgentDefinition::ToolsetSpec)
        expect(forked_empty.tool_names).to be_empty

        # toolsets: ["nonexistent_toolset"] results in no tools without raising
        forked_unknown = SubAgentProbeSession.new(base, toolsets: ["nonexistent_toolset"] of Enkaidu::Env::SubAgentDefinition::ToolsetSpec)
        expect(forked_unknown.tool_names).to be_empty
      end
    end
  end

  describe "Enkaidu::Env::Profile#sub_agents" do
    it "loads subagents/*.md when directory exists and returns empty catalog when it does not" do
      with_temp_profile_dir do |profile_dir|
        renderer = EnkaiduWiretapTestRenderer.new
        empty_profile = Enkaidu::Env::Profile.new(profile_dir, renderer, quiet: true)
        expect(empty_profile.sub_agents.empty?).to be_true

        subagents_dir = File.join(profile_dir, ".enkaidu", "subagents")
        FileUtils.mkdir_p(subagents_dir)
        File.write(File.join(subagents_dir, "helper.md"), <<-MD)
        ---
        name: helper
        description: Helps with tasks
        ---
        Be helpful.
        MD

        loaded_profile = Enkaidu::Env::Profile.new(profile_dir, renderer, quiet: true)
        expect(loaded_profile.sub_agents.empty?).to be_false
        expect(loaded_profile.sub_agents["helper"]?.try(&.description)).to eq("Helps with tasks")
      end
    end
  end

  describe "fork with cross-provider model" do
    it "updates @unique_model_name, @llm_config, @model_config, @connection, and chat.model to the new provider's configuration" do
      yaml = <<-YAML
      llms:
        ollama:
          provider: ollama
          models:
            - name: qwen3
              model: qwen3:30b
        openai:
          provider: openai
          models:
            - name: gpt4o
              model: gpt-4o
      YAML

      with_ollama_envs do
        prev_key = ENV["OPENAI_API_KEY"]?
        ENV["OPENAI_API_KEY"] = "sk-test-key"
        begin
          renderer = EnkaiduWiretapTestRenderer.new
          options = EnkaiduUniqueModelTestOptions.new(renderer, yaml)
          base = SubAgentProbeSession.new(renderer, options, "qwen3")

          expect(base.unique_model_name).to eq("qwen3")
          expect(base.probe_llm_config.try(&.provider)).to eq("ollama")
          expect(base.probe_model_config.try(&.model)).to eq("qwen3:30b")
          expect(base.probe_chat_model).to eq("qwen3:30b")
          expect(base.probe_connection).to be_a(LLM::Ollama::Connection)

          forked = SubAgentProbeSession.new(base, model: "gpt4o")

          expect(forked.unique_model_name).to eq("gpt4o")
          expect(forked.probe_llm_config.try(&.provider)).to eq("openai")
          expect(forked.probe_model_config.try(&.model)).to eq("gpt-4o")
          expect(forked.probe_chat_model).to eq("gpt-4o")
          expect(forked.probe_connection).to be_a(LLM::OpenAI::Connection)
        ensure
          if prev_key
            ENV["OPENAI_API_KEY"] = prev_key
          else
            ENV.delete("OPENAI_API_KEY")
          end
        end
      end
    end
  end
end

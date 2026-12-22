require "../../../spec_helper"
require "../../../support/enkaidu_session_helpers"

Spectator.describe Enkaidu::SubAgentPromptFunction do
  include EnkaiduSessionWiretapHelpers

  it "returns an error for an empty prompt" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
      session = EnkaiduWiretapTestSession.new(renderer, options)
      session_manager = Enkaidu::SessionManager.new(session)
      tool_context = Enkaidu::ToolContext.new(
        renderer: renderer,
        config: options.config,
        session_manager: session_manager,
      )

      func = Enkaidu::SubAgentPromptFunction.new(tool_context)
      runner = func.new_runner
      result = JSON.parse(runner.execute(JSON.parse(%({"prompt": "   "}))))

      expect(result["error"].as_s).to eq("Required `prompt` was empty")
    end
  end

  it "uses a ScopedRenderer for forked sub-agent sessions and exposes it via ToolContext" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
      base = EnkaiduWiretapTestSession.new(renderer, options)
      session_manager = Enkaidu::SessionManager.new(base)
      tool_context = Enkaidu::ToolContext.new(
        renderer: renderer,
        config: options.config,
        session_manager: session_manager,
      )

      scoped = Enkaidu::ScopedRenderer.new(
        parent: renderer,
        mode: Enkaidu::ScopedRenderer::Mode::Suppress,
        prompt_mutex: session_manager.prompt_mutex,
      )
      session_manager.current.push_session(sub_agent: true, renderer: scoped)

      expect(session_manager.current.session.renderer).to be(scoped)
      expect(tool_context.renderer).to be(scoped)
      expect(session_manager.current.session.sub_agent_depth).to eq(1)
    end
  end

  it "spawns a named sub-agent with its configured model, toolsets, system_prompt, and guidance" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
      definition = Enkaidu::Env::SubAgentDefinition.new(
        name: "reviewer",
        description: "Reviews code",
        document: Markdown::Document.parse("---\nname: reviewer\n---\nFocus on bugs."),
        model: "gpt-4o-mini",
        toolsets: ["filesystem"] of Enkaidu::Env::SubAgentDefinition::ToolsetSpec,
        system_prompt: "review_prompt"
      )
      options.profile.sub_agents["reviewer"] = definition

      session = EnkaiduWiretapTestSession.new(renderer, options)
      recorded = nil
      session_manager = RecordingSubAgentSessionManager.new(session) do |call|
        recorded = call
        "sub-agent reply"
      end
      tool_context = Enkaidu::ToolContext.new(
        renderer: renderer,
        config: options.config,
        session_manager: session_manager,
      )

      func = Enkaidu::SubAgentPromptFunction.new(tool_context)
      runner = func.new_runner
      result = runner.execute(JSON.parse(%({"prompt": "Check this", "sub_agent": "reviewer"})))

      expect(result).to eq("sub-agent reply")
      expect(recorded).not_to be_nil
      call = recorded.not_nil!
      expect(call[:prompt]).to eq("Check this")
      expect(call[:keep_history]).to be_false
      expect(call[:exclude_last_turn]).to be_true
      expect(call[:sub_agent]).to be_true
      expect(call[:model]).to eq("gpt-4o-mini")
      expect(call[:toolsets]).to eq(["filesystem"] of Enkaidu::Env::SubAgentDefinition::ToolsetSpec)
      expect(call[:sub_agent_guidance]).to eq("Focus on bugs.")
    end
  end

  it "returns an error when an unknown sub_agent name is provided" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
      session = EnkaiduWiretapTestSession.new(renderer, options)
      session_manager = Enkaidu::SessionManager.new(session)
      tool_context = Enkaidu::ToolContext.new(
        renderer: renderer,
        config: options.config,
        session_manager: session_manager,
      )

      func = Enkaidu::SubAgentPromptFunction.new(tool_context)
      runner = func.new_runner
      result = JSON.parse(runner.execute(JSON.parse(%({"prompt": "Check this", "sub_agent": "missing"}))))

      expect(result["error"].as_s).to eq("Unknown sub-agent: missing")
    end
  end

  it "falls back to prompt-only ask_forked_session when sub_agent is omitted" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
      session = EnkaiduWiretapTestSession.new(renderer, options)
      recorded = nil
      session_manager = RecordingSubAgentSessionManager.new(session) do |call|
        recorded = call
        "fallback reply"
      end
      tool_context = Enkaidu::ToolContext.new(
        renderer: renderer,
        config: options.config,
        session_manager: session_manager,
      )

      func = Enkaidu::SubAgentPromptFunction.new(tool_context)
      runner = func.new_runner
      result = runner.execute(JSON.parse(%({"prompt": "Do work"})))

      expect(result).to eq("fallback reply")
      expect(recorded).not_to be_nil
      call = recorded.not_nil!
      expect(call[:prompt]).to eq("Do work")
      expect(call[:keep_history]).to be_false
      expect(call[:exclude_last_turn]).to be_true
      expect(call[:sub_agent]).to be_true
      expect(call[:model]).to be_nil
      expect(call[:toolsets]).to be_nil
      expect(call[:sub_agent_guidance]).to be_nil
    end
  end
end

private class RecordingSubAgentSessionManager < Enkaidu::SessionManager
  alias Call = NamedTuple(
    prompt: String,
    keep_history: Bool,
    exclude_last_turn: Bool,
    sub_agent: Bool,
    model: String?,
    toolsets: Array(Enkaidu::Env::SubAgentDefinition::ToolsetSpec)?,
    sub_agent_guidance: String?,
  )

  def initialize(session : Enkaidu::Session, &@on_call : Call -> String?)
    super(session)
  end

  def ask_forked_session(
    prompt : String,
    keep_history : Bool = false,
    exclude_last_turn : Bool = false,
    sub_agent : Bool = false,
    render_mode : Enkaidu::ScopedRenderer::Mode = Enkaidu::ScopedRenderer::Mode::Passthrough,
    model : String? = nil,
    toolsets : Array(Enkaidu::Env::SubAgentDefinition::ToolsetSpec)? = nil,
    mcp_servers : Array(String)? = nil,
    sub_agent_guidance : String? = nil,
    allow_global_state : Bool? = nil,
    allow_shell_commands : Bool? = nil,
    allow_skills : Bool? = nil,
    tool_context : Enkaidu::ToolContext? = nil,
  ) : String?
    @on_call.call({
      prompt:             prompt,
      keep_history:       keep_history,
      exclude_last_turn:  exclude_last_turn,
      sub_agent:          sub_agent,
      model:              model,
      toolsets:           toolsets,
      sub_agent_guidance: sub_agent_guidance,
    })
  end
end

class Enkaidu::Env::SubAgentCatalog
  def []=(name : String, definition : Enkaidu::Env::SubAgentDefinition)
    @definitions[name] = definition
  end
end

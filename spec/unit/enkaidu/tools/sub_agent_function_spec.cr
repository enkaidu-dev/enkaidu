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
end

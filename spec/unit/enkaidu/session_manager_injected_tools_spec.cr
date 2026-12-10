require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 47: injected tools -- `inject_function` then
# `deploy_injected_functions(session)` adds the injected tools to a session's chat.
#
# No live LLM calls: assertions only touch the chat's tool registry.
Spectator.describe "Enkaidu::SessionManager injected tools" do
  include EnkaiduSessionWiretapHelpers

  # `Session#chat` is protected, so expose the chat's tool lookup from a subclass.
  class InjectedToolsTestSession < EnkaiduWiretapTestSession
    def find_tool(name : String) : LLM::Function?
      chat.find_tool?(name)
    end
  end

  def build_session : {EnkaiduWiretapTestRenderer, InjectedToolsTestSession}
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    {renderer, InjectedToolsTestSession.new(renderer, options)}
  end

  def datetime_tool(renderer) : Tools::DateAndTime::GetCurrentDatetimeTool
    Tools::DateAndTime::GetCurrentDatetimeTool.new(renderer)
  end

  it "does not add a tool to the chat until it is deployed" do
    with_ollama_envs do
      renderer, session = build_session
      manager = Enkaidu::SessionManager.new(session)

      tool = datetime_tool(renderer)

      expect(session.find_tool("date")).to be_nil

      manager.inject_function(tool)

      # Injection only records the tool; deployment is what adds it to the chat.
      expect(session.find_tool("date")).to be_nil
    end
  end

  it "adds injected tools to the session's chat on deploy" do
    with_ollama_envs do
      renderer, session = build_session
      manager = Enkaidu::SessionManager.new(session)

      tool = datetime_tool(renderer)
      manager.inject_function(tool)
      manager.deploy_injected_functions(session)

      found = session.find_tool("date")
      expect(found).to_not be_nil
      expect(found.not_nil!).to be(tool)
      expect(found.not_nil!.name).to eq("date")
    end
  end

  it "deploys every injected tool" do
    with_ollama_envs do
      renderer, session = build_session
      manager = Enkaidu::SessionManager.new(session)

      datetime = datetime_tool(renderer)
      mkdir = Tools::FileManagement::CreateDirectoryTool.new(renderer)
      manager.inject_function(datetime)
      manager.inject_function(mkdir)

      manager.deploy_injected_functions(session)

      expect(session.find_tool("date")).to be(datetime)
      expect(session.find_tool("mkdir")).to be(mkdir)
    end
  end

  it "is idempotent when the same tool is deployed twice" do
    with_ollama_envs do
      renderer, session = build_session
      manager = Enkaidu::SessionManager.new(session)

      tool = datetime_tool(renderer)
      manager.inject_function(tool)

      manager.deploy_injected_functions(session)
      first = session.find_tool("date")
      manager.deploy_injected_functions(session)

      # `Chat#with_tool` keeps the original instance for a duplicate name.
      expect(session.find_tool("date")).to be(first)
      expect(session.find_tool("date")).to be(tool)
    end
  end
end
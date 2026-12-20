require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 54: `SessionStack#push_session` -- delegates the fork options
# to `Session.new(fork_from: ...)` and increases the stack depth.
#
# `push_session` hardcodes `Session.new`, so the pushed fork is always a base
# `Enkaidu::Session` whose protected members are not reachable from spec
# subclasses. Spec-only accessors are added by reopening `Enkaidu::Session`
# (and `LLM::Chat` for the protected history) with a unique `push_spec_`
# prefix so they cannot collide with accessors other specs add.

class LLM::Context::Legacy::Chat
  # Spec-only: expose the protected history size for offline assertions.
  def push_spec_history_size : Int32
    history.size
  end
end

class Enkaidu::Session
  # Spec-only: expose the protected `chat` for offline assertions.
  def push_spec_chat : LLM::Chat
    chat
  end

  def push_spec_history_size : Int32
    chat.as(LLM::Context::Legacy::Chat).push_spec_history_size
  end

  def push_spec_tool_names : Array(String)
    names = [] of String
    chat.each_tool { |tool| names << tool.name }
    names
  end

  def push_spec_prompts_by_name_count : Int32
    prompts_by_name.size
  end

  def push_spec_sub_agent_guidance : String?
    @sub_agent_guidance
  end
end

# Appends one user/assistant turn to the session chat without any LLM call,
# so forked history can be asserted deterministically.
class Enkaidu::Session
  def push_spec_append_canned_turn(query : String, response : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
    chat.append_message(LLM::Message::Response.new(response, reasoning: nil))
  end
end

Spectator.describe "Enkaidu::SessionStack#push_session" do
  include EnkaiduSessionWiretapHelpers
class ReadonlyPushTestOptions < EnkaiduUniqueModelTestOptions
  def readonly? : Bool
    true
  end
end


  PROMPTS_YAML = <<-YAML
  prompts:
    helper:
      template: "hi"
      description: "helper prompt"
  YAML

  # Builds a wiretap-backed test session; construction emits a
  # "Using model ..." info message, which assertions must filter around.
  def build_push_test_session(renderer = EnkaiduWiretapTestRenderer.new)
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, session}
  end

  it "increases depth with each push and makes the pushed fork the current session" do
    with_ollama_envs do
      _renderer, parent = build_push_test_session
      stack = Enkaidu::SessionStack.new("test", parent)
      expect(stack.depth).to eq(1)

      stack.push_session
      expect(stack.depth).to eq(2)
      first_fork = stack.session
      expect(first_fork).not_to be(parent)

      stack.push_session
      expect(stack.depth).to eq(3)
      second_fork = stack.session
      expect(second_fork).not_to be(first_fork)
      expect(second_fork).not_to be(parent)
    end
  end

  it "returns nil and links the pushed fork to the previously current session" do
    with_ollama_envs do
      _renderer, parent = build_push_test_session
      stack = Enkaidu::SessionStack.new("test", parent)

      expect(stack.push_session).to be_nil
      expect(stack.session.parent).to be(parent)

      # A deeper push forks from the new current session, not the original.
      stack.push_session
      first_fork = stack.session
      stack.push_session
      expect(stack.session.parent).to be(first_fork)
    end
  end

  it "delegates sub_agent and sub_agent_guidance to the fork" do
    with_ollama_envs do
      _renderer, parent = build_push_test_session
      stack = Enkaidu::SessionStack.new("test", parent)

      stack.push_session
      expect(stack.session.sub_agent?).to be_false
      expect(stack.session.push_spec_sub_agent_guidance).to be_nil

      stack.push_session(sub_agent: true, sub_agent_guidance: "Focus on bugs.")
      fork = stack.session
      expect(fork.sub_agent?).to be_true
      expect(fork.push_spec_sub_agent_guidance).to eq("Focus on bugs.")
    end
  end

  it "copies the parent's chat history by default" do
    with_ollama_envs do
      _renderer, parent = build_push_test_session
      parent.push_spec_append_canned_turn("hello", "hi there")
      stack = Enkaidu::SessionStack.new("test", parent)

      stack.push_session

      expect(parent.push_spec_history_size).to eq(2)
      expect(stack.session.push_spec_history_size).to eq(2)
    end
  end

  it "excludes the last turn when exclude_last_turn is true" do
    with_ollama_envs do
      _renderer, parent = build_push_test_session
      parent.push_spec_append_canned_turn("hello", "hi there")
      stack = Enkaidu::SessionStack.new("test", parent)

      stack.push_session(exclude_last_turn: true)

      expect(stack.session.push_spec_history_size).to eq(0)
      # The exclusion applies to the fork only; the parent keeps its turn.
      expect(parent.push_spec_history_size).to eq(2)
    end
  end

  it "leaves the fork's chat empty when keep_history is false" do
    with_ollama_envs do
      _renderer, parent = build_push_test_session
      parent.push_spec_append_canned_turn("hello", "hi there")
      stack = Enkaidu::SessionStack.new("test", parent)

      stack.push_session(keep_history: false)

      expect(stack.session.push_spec_history_size).to eq(0)
      expect(parent.push_spec_history_size).to eq(2)
    end
  end

  it "copies all tools by default and only the listed ones when tools is given" do
    with_ollama_envs do
      renderer, parent = build_push_test_session
      parent.install_tool(TestEchoTool.new)
      parent.install_tool(Tools::DateAndTime::GetCurrentDatetimeTool.new(renderer))
      expect(parent.push_spec_tool_names.sort).to eq(["date", "echo"])

      stack = Enkaidu::SessionStack.new("test", parent)

      # No `toolsets` specified: every parent tool is carried over.
      stack.push_session
      expect(stack.session.push_spec_tool_names.sort).to eq(["date", "echo"])

      # With `toolsets` specified, the forked session loads those toolsets instead of copying parent's built-in tools.
      renderer2, parent2 = build_push_test_session
      parent2.install_tool(TestEchoTool.new)
      stack2 = Enkaidu::SessionStack.new("test", parent2)
      stack2.push_session(toolsets: [{name: "TextEditing", select: ["read_text"]}] of Enkaidu::Env::SubAgentDefinition::ToolsetSpec)
      expect(stack2.session.push_spec_tool_names).to eq(["read_text"])
    end
  end

  it "enforces readonly when loading toolsets on a pushed session" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduUniqueModelTestOptions.new(renderer, "")
      parent = EnkaiduWiretapTestSession.new(renderer, options)
      # Override readonly? on a wrapper or use a readonly options subclass
      readonly_options = ReadonlyPushTestOptions.new(renderer, "")
      readonly_parent = EnkaiduWiretapTestSession.new(renderer, readonly_options)
      stack = Enkaidu::SessionStack.new("test", readonly_parent)
      stack.push_session(toolsets: [{name: "TextEditing", select: ["read_text", "write_text"]}] of Enkaidu::Env::SubAgentDefinition::ToolsetSpec)
      expect(stack.session.push_spec_tool_names).to eq(["read_text"])
    end
  end

  it "copies prompts by default and omits them when keep_prompts is false" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduUniqueModelTestOptions.new(renderer, PROMPTS_YAML)
      parent = EnkaiduWiretapTestSession.new(renderer, options)
      parent.auto_load
      expect(parent.push_spec_prompts_by_name_count).to eq(1)

      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      expect(stack.session.push_spec_prompts_by_name_count).to eq(1)

      stack2 = Enkaidu::SessionStack.new("no-prompts", parent)
      stack2.push_session(keep_prompts: false)
      expect(stack2.session.push_spec_prompts_by_name_count).to eq(0)
    end
  end

  it "delegates a custom renderer and reuses the parent's renderer by default" do
    with_ollama_envs do
      renderer, parent = build_push_test_session
      stack = Enkaidu::SessionStack.new("test", parent)

      stack.push_session
      expect(stack.session.renderer).to be(renderer)

      scoped = EnkaiduWiretapTestRenderer.new
      stack.push_session(renderer: scoped)
      expect(stack.session.renderer).to be(scoped)
    end
  end

  it "delegates a model override to the fork's chat" do
    with_ollama_envs do
      renderer, parent = build_push_test_session
      stack = Enkaidu::SessionStack.new("test", parent)

      stack.push_session(model: "spec-model")

      expect(stack.session.push_spec_chat.model).to eq("spec-model")
      # Fork setup announces the overridden model through the (shared) renderer.
      expect(renderer.info_messages.any? { |m| m.includes?("Using model spec-model") }).to be_true
    end
  end
end
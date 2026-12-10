require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 55: `SessionStack#pop_session` -- no-op at depth 1 (returns
# false), otherwise retains the popped session's conversation per the
# `Retain` mode (LastFull/LastOutline/Session/SessionOutline/None), applies
# `replace` history erasure, yields `true` once when popped, and the stack
# then reports the reduced depth.
#
# `push_session` hardcodes `Session.new(fork_from:)`, so pushed forks are
# base `Enkaidu::Session` instances whose protected members are not reachable
# from spec subclasses. Spec-only accessors are added by reopening
# `Enkaidu::Session` (and `LLM::Context::Legacy::Chat` for the protected
# history) with a unique `pop_spec_` prefix so they cannot collide with
# accessors other specs add.

class LLM::Context::Legacy::Chat
  # Spec-only: summarize history as {role, text} pairs for offline assertions.
  def pop_spec_history_summaries : Array(Tuple(String, String))
    summaries = [] of Tuple(String, String)
    history.each_message(reverse: false) do |msg|
      text = case msg
             when LLM::Message::MultiContent
               msg.content.compact_map { |c| c.as?(LLM::Content::Text) }.map(&.text).join(" ")
             when LLM::Message::Response
               msg.content.to_s
             when LLM::Message::ToolCall
               msg.content
             else
               ""
             end
      summaries << {msg.role, text}
    end
    summaries
  end
end

class Enkaidu::Session
  # Spec-only: expose the chat history summary of this session.
  def pop_spec_history_summaries : Array(Tuple(String, String))
    chat.as(LLM::Context::Legacy::Chat).pop_spec_history_summaries
  end

  # Spec-only: append one user/assistant turn without any LLM call.
  def pop_spec_append_canned_turn(query : String, response : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
    chat.append_message(LLM::Message::Response.new(response, reasoning: nil))
  end

  # Spec-only: append a three-message tool-call turn (user prompt, assistant
  # response with tool calls, tool result) so "outline" retention (first user
  # message plus last message) is distinguishable from "full" retention.
  def pop_spec_append_tool_turn(prompt : String, call_id : String, tool_name : String, arguments : String, output : String) : Nil
    tool_calls = JSON.parse(%([{"id":"#{call_id}","function":{"name":"#{tool_name}","arguments":#{arguments.to_json}}}])).as_a
    chat.append_message(LLM::Message::MultiContent.new(prompt: prompt))
    chat.append_message(LLM::Message::Response.new(nil, reasoning: nil, tool_calls: tool_calls))
    chat.append_message(LLM::Message::ToolCall.new(call_id, tool_name, output))
  end
end

Spectator.describe "Enkaidu::SessionStack#pop_session" do
  include EnkaiduSessionWiretapHelpers

  alias Retain = Enkaidu::SessionStack::Retain

  # Builds a wiretap-backed test session; construction emits a
  # "Using model ..." info message, which assertions must filter around.
  def build_pop_test_session(renderer = EnkaiduWiretapTestRenderer.new)
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, session}
  end

  it "is a no-op at depth 1: returns false and never yields" do
    with_ollama_envs do
      _renderer, parent = build_pop_test_session
      stack = Enkaidu::SessionStack.new("test", parent)
      expect(stack.depth).to eq(1)

      yielded = [] of Bool
      result = stack.pop_session(Retain::LastFull) { |popped| yielded << popped }

      expect(result).to be_false
      expect(yielded).to be_empty
      expect(stack.depth).to eq(1)
      expect(stack.session).to be(parent)
    end
  end

  it "yields popped true, returns true, and reports the reduced depth" do
    with_ollama_envs do
      _renderer, parent = build_pop_test_session
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      stack.push_session
      expect(stack.depth).to eq(3)

      yielded = [] of Bool
      result = stack.pop_session(Retain::None) { |popped| yielded << popped }

      expect(result).to be_true
      expect(yielded).to eq([true])
      expect(stack.depth).to eq(2)
      expect(stack.session).not_to be(parent)
    end
  end

  it "retains the latest full conversation with Retain::LastFull" do
    with_ollama_envs do
      _renderer, parent = build_pop_test_session
      parent.pop_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      stack.session.pop_spec_append_canned_turn("fork prompt", "fork response")

      stack.pop_session(Retain::LastFull) { |_popped| }

      expect(parent.pop_spec_history_summaries).to eq([
        {"user", "parent prompt"},
        {"assistant", "parent response"},
        {"user", "fork prompt"},
        {"assistant", "fork response"},
      ])
    end
  end

  it "retains only the outer messages of the latest conversation with Retain::LastOutline" do
    with_ollama_envs do
      _renderer, parent = build_pop_test_session
      parent.pop_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      # A three-message turn: only the first user message and the last
      # message survive an "outline" retention.
      stack.session.pop_spec_append_tool_turn("tool question", "call_1", "echo", "{}", "tool output")

      stack.pop_session(Retain::LastOutline) { |_popped| }

      expect(parent.pop_spec_history_summaries).to eq([
        {"user", "parent prompt"},
        {"assistant", "parent response"},
        {"user", "tool question"},
        {"tool", "tool output"},
      ])
    end
  end

  it "retains the whole branched session with Retain::Session" do
    with_ollama_envs do
      _renderer, parent = build_pop_test_session
      parent.pop_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      # Both turns were added after the branch point, so the entire
      # branched session -- not just the latest conversation -- is retained.
      stack.session.pop_spec_append_canned_turn("early fork prompt", "early fork response")
      stack.session.pop_spec_append_canned_turn("late fork prompt", "late fork response")

      stack.pop_session(Retain::Session) { |_popped| }

      expect(parent.pop_spec_history_summaries).to eq([
        {"user", "parent prompt"},
        {"assistant", "parent response"},
        {"user", "early fork prompt"},
        {"assistant", "early fork response"},
        {"user", "late fork prompt"},
        {"assistant", "late fork response"},
      ])
    end
  end

  it "retains the branch point prompt and final response with Retain::SessionOutline" do
    with_ollama_envs do
      _renderer, parent = build_pop_test_session
      parent.pop_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      stack.session.pop_spec_append_canned_turn("early fork prompt", "early fork response")
      stack.session.pop_spec_append_canned_turn("late fork prompt", "late fork response")

      stack.pop_session(Retain::SessionOutline) { |_popped| }

      expect(parent.pop_spec_history_summaries).to eq([
        {"user", "parent prompt"},
        {"assistant", "parent response"},
        # First message from the branch point plus the very last message.
        {"user", "early fork prompt"},
        {"assistant", "late fork response"},
      ])
    end
  end

  it "retains nothing with Retain::None" do
    with_ollama_envs do
      _renderer, parent = build_pop_test_session
      parent.pop_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      stack.session.pop_spec_append_canned_turn("fork prompt", "fork response")

      stack.pop_session(Retain::None) { |_popped| }

      # The parent keeps only its own history; nothing crosses the pop.
      expect(parent.pop_spec_history_summaries).to eq([
        {"user", "parent prompt"},
        {"assistant", "parent response"},
      ])
    end
  end

  it "erases the parent history when replace is true" do
    with_ollama_envs do
      _renderer, parent = build_pop_test_session
      parent.pop_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      stack.session.pop_spec_append_canned_turn("fork prompt", "fork response")

      stack.pop_session(Retain::None, replace: true) { |_popped| }

      # Erasure leaves the parent empty since nothing is retained.
      expect(parent.pop_spec_history_summaries).to be_empty

      # With a retention mode, only the retained conversation survives.
      _renderer2, parent2 = build_pop_test_session
      parent2.pop_spec_append_canned_turn("parent prompt", "parent response")
      stack2 = Enkaidu::SessionStack.new("test", parent2)
      stack2.push_session
      stack2.session.pop_spec_append_canned_turn("fork prompt", "fork response")

      stack2.pop_session(Retain::LastFull, replace: true) { |_popped| }

      expect(parent2.pop_spec_history_summaries).to eq([
        {"user", "fork prompt"},
        {"assistant", "fork response"},
      ])
    end
  end
end
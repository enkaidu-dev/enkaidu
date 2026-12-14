require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 56: `SessionStack#pop_session_with_transformed_response` --
# pops the top session (no-op at depth 1), yields `true` once when back in
# the parent, optionally erases the parent history (`replace`), then asks the
# popped session to transform its last Response into a synthetic prompt
# (`prompt_prefix` + last response content) plus a new response appended to
# the parent. Quirk: the method always returns `false`, even when it popped
# and yielded.
#
# `push_session` hardcodes `Session.new(fork_from:)`, so pushed forks are base
# `Enkaidu::Session` instances whose protected members are not reachable from
# spec subclasses. Spec-only accessors are added by reopening
# `Enkaidu::Session` (and `LLM::Context::Legacy::Chat` for the protected
# history) with a unique `transform_spec_` prefix so they cannot collide with
# `push_spec_*` / `pop_spec_*` accessors other specs add.

class LLM::Context::Legacy::Chat
  # Spec-only: summarize history as {role, text} pairs for offline assertions.
  def transform_spec_history_summaries : Array(Tuple(String, String))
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
  def transform_spec_history_summaries : Array(Tuple(String, String))
    chat.as(LLM::Context::Legacy::Chat).transform_spec_history_summaries
  end

  # Spec-only: append one user/assistant turn without any LLM call.
  def transform_spec_append_canned_turn(query : String, response : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
    chat.append_message(LLM::Message::Response.new(response, reasoning: nil))
  end

  # Spec-only: append a lone user prompt (no response) without any LLM call.
  def transform_spec_append_prompt_only(query : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
  end
end

Spectator.describe "Enkaidu::SessionStack#pop_session_with_transformed_response" do
  include EnkaiduSessionWiretapHelpers

  # Builds a wiretap-backed test session; construction emits a
  # "Using model ..." info message, which assertions must filter around.
  def build_transform_test_session(renderer = EnkaiduWiretapTestRenderer.new)
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, session}
  end

  it "is a no-op at depth 1: returns false and never yields" do
    with_ollama_envs do
      _renderer, parent = build_transform_test_session
      stack = Enkaidu::SessionStack.new("test", parent)
      expect(stack.depth).to eq(1)

      yielded = [] of Bool
      result = stack.pop_session_with_transformed_response("PREFIX: ", "NEW RESPONSE") { |popped| yielded << popped }

      expect(result).to be_false
      expect(yielded).to be_empty
      expect(stack.depth).to eq(1)
      expect(stack.session).to be(parent)
      expect(parent.transform_spec_history_summaries).to be_empty
    end
  end

  it "pops, yields true, appends synthetic prompt and response, but still returns false" do
    with_ollama_envs do
      _renderer, parent = build_transform_test_session
      parent.transform_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      stack.session.transform_spec_append_canned_turn("fork prompt", "fork response")
      expect(stack.depth).to eq(2)

      yielded = [] of Bool
      result = stack.pop_session_with_transformed_response("PREFIX: ", "NEW RESPONSE") { |popped| yielded << popped }

      # Quirk: the method always returns false, even when it popped and yielded.
      expect(result).to be_false
      expect(yielded).to eq([true])
      expect(stack.depth).to eq(1)
      expect(stack.session).to be(parent)

      # The parent keeps its own history; the popped session's last response
      # becomes a synthetic prompt (prefix + that response) followed by the
      # new response, appended to the parent.
      expect(parent.transform_spec_history_summaries).to eq([
        {"user", "parent prompt"},
        {"assistant", "parent response"},
        {"user", "PREFIX: fork response"},
        {"assistant", "NEW RESPONSE"},
      ])
    end
  end

  it "erases the parent history when replace is true, then appends the synthetic turn" do
    with_ollama_envs do
      _renderer, parent = build_transform_test_session
      parent.transform_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      stack.session.transform_spec_append_canned_turn("fork prompt", "fork response")

      yielded = [] of Bool
      result = stack.pop_session_with_transformed_response("PREFIX: ", "NEW RESPONSE", replace: true) { |popped| yielded << popped }

      expect(result).to be_false
      expect(yielded).to eq([true])
      expect(stack.depth).to eq(1)

      # The parent's original history was erased before the synthetic
      # prompt/response pair was appended.
      expect(parent.transform_spec_history_summaries).to eq([
        {"user", "PREFIX: fork response"},
        {"assistant", "NEW RESPONSE"},
      ])
    end
  end

  it "keeps the parent history when replace is false and appends the synthetic turn" do
    with_ollama_envs do
      _renderer, parent = build_transform_test_session
      parent.transform_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      stack.push_session
      stack.session.transform_spec_append_canned_turn("fork prompt", "fork response")

      stack.pop_session_with_transformed_response("PREFIX: ", "NEW RESPONSE") { |_popped| }

      expect(parent.transform_spec_history_summaries).to eq([
        {"user", "parent prompt"},
        {"assistant", "parent response"},
        {"user", "PREFIX: fork response"},
        {"assistant", "NEW RESPONSE"},
      ])
    end
  end

  it "appends nothing when the popped session has no response, but still pops and yields" do
    with_ollama_envs do
      _renderer, parent = build_transform_test_session
      parent.transform_spec_append_canned_turn("parent prompt", "parent response")
      stack = Enkaidu::SessionStack.new("test", parent)
      # Fork without the parent's history so it has no Response at all.
      stack.push_session(keep_history: false)
      # Fork has only a user prompt, no Response to transform.
      stack.session.transform_spec_append_prompt_only("orphan prompt")

      yielded = [] of Bool
      result = stack.pop_session_with_transformed_response("PREFIX: ", "NEW RESPONSE") { |popped| yielded << popped }

      expect(result).to be_false
      expect(yielded).to eq([true])
      expect(stack.depth).to eq(1)

      # Without a last Response to transform, nothing synthetic is appended.
      expect(parent.transform_spec_history_summaries).to eq([
        {"user", "parent prompt"},
        {"assistant", "parent response"},
      ])
    end
  end
end
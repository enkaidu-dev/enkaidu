require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 53: `SessionManager#ask_forked_session` -- pushes a forked
# session onto the current stack, reports the push through the renderer, asks
# the forked session, extracts `LLM::Conversation::SessionOuter` from its
# chat, pops with `SessionStack::Retain::None` (reporting the pop), and
# returns the extracted JSON string.
#
# The real `ask_sync` performs an HTTP request, so the ask leg is stubbed
# offline: a spec-only `SessionStack` subclass pushes a spec-only `Session`
# subclass whose `ask_sync` hands control to a probe instead of querying the
# LLM. The probe appends a canned turn to the forked chat so the real
# `extract_conversations` protocol runs deterministically. Everything lives
# in classes only this spec constructs, so no other spec is affected and no
# src/ change is needed.

# Renderer that captures render events. The wiretap test renderer no-ops
# `emit`, which is where `session_pushed` / `session_popped` land.
class AskForkedEventRenderer < EnkaiduWiretapTestRenderer
  getter events = [] of Enkaidu::RenderEvent

  def emit(event : Enkaidu::RenderEvent) : Nil
    @events << event
  end
end

# Probe receiving the session being asked and the query. It records
# observations and decides what (if anything) lands in the chat history.
class AskForkedProbe
  class_property on_ask : Proc(Enkaidu::Session, String, Nil)?
end

# Session subclass asked by the spec-only stack; never queries the LLM.
class AskForkedTestSession < Enkaidu::Session
  def ask_sync(query, attach : LLM::ChatInclusions? = nil,
               response_json_schema : LLM::ResponseSchema? = nil,
               render_query = false) : Nil
    AskForkedProbe.on_ask.not_nil!.call(self, query)
  end

  # Spec-only: append a canned user/assistant turn to this session's chat so
  # the real `extract_conversations` protocol has something to extract.
  def ask_forked_append_canned_turn(query : String, response : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
    chat.append_message(LLM::Message::Response.new(response, reasoning: nil))
  end
end

# Stack subclass that pushes `AskForkedTestSession` forks (mirrors
# `SessionStack#push_session`, which hardcodes `Session.new`).
class AskForkedTestStack < Enkaidu::SessionStack
  def push_session(keep_tools = true, keep_prompts = true, keep_history = true,
                   system_prompt_name : String? = nil, exclude_last_turn = false,
                   sub_agent = false, renderer : Enkaidu::SessionRenderer? = nil,
                   model : String? = nil, toolsets : Array(Enkaidu::Env::SubAgentDefinition::ToolsetSpec)? = nil,
                   sub_agent_guidance : String? = nil,
                   allow_global_state : Bool? = nil, allow_shell_commands : Bool? = nil,
                   allow_skills : Bool? = nil) : Nil
    @session_stack.push AskForkedTestSession.new(fork_from: session,
      keep_tools: keep_tools,
      keep_prompts: keep_prompts,
      keep_history: keep_history,
      system_prompt_name: system_prompt_name,
      exclude_last_turn: exclude_last_turn,
      sub_agent: sub_agent,
      renderer: renderer,
      model: model,
      toolsets: toolsets,
      sub_agent_guidance: sub_agent_guidance)
  end
end

module Enkaidu
  class Session
    # Spec-only: expose the protected `chat` for offline assertions.
    def ask_forked_chat : LLM::Chat
      chat
    end
  end

  class SessionManager
    # Spec-only: swap `@current` for the stack under test.
    def ask_forked_use_stack(stack : SessionStack) : Nil
      @current = stack
    end
  end
end

Spectator.describe "Enkaidu::SessionManager#ask_forked_session" do
  include EnkaiduSessionWiretapHelpers

  CANNED_RESPONSE = "canned forked reply"

  # Builds a manager whose current stack pushes stubbed ask sessions; no
  # config, no live LLM calls.
  def build_ask_forked_manager
    renderer = AskForkedEventRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    prime_session = EnkaiduWiretapTestSession.new(renderer, options)
    manager = Enkaidu::SessionManager.new(prime_session)
    stack = AskForkedTestStack.new("prime", prime_session)
    manager.ask_forked_use_stack(stack)
    {renderer, prime_session, manager, stack}
  end

  # Runs the block with the ask leg stubbed; `yielder` receives the session
  # being asked and the query. Always resets the probe afterwards.
  def with_stubbed_ask(yielder, &)
    AskForkedProbe.on_ask = yielder
    yield
  ensure
    AskForkedProbe.on_ask = ->(_session : Enkaidu::Session, _query : String) { nil }
  end

  it "pushes the forked session while asking and pops it back to the original depth" do
    with_ollama_envs do
      _renderer, prime_session, manager, stack = build_ask_forked_manager
      expect(stack.depth).to eq(1)

      depths = [] of Int32
      sessions = [] of Enkaidu::Session
      with_stubbed_ask(->(session : Enkaidu::Session, query : String) {
        depths << stack.depth
        sessions << stack.session
        session.as(AskForkedTestSession).ask_forked_append_canned_turn(query, CANNED_RESPONSE)
      }) do
        manager.ask_forked_session("forked query")
      end

      # The fork is on the stack exactly while the ask runs...
      expect(depths).to eq([2])
      expect(sessions.first).to_not be(prime_session)
      # ...and `Retain::None` pop restores the original depth and session.
      expect(stack.depth).to eq(1)
      expect(stack.session).to be(prime_session)
    end
  end

  it "reports the push with depth and retention flags, then the pop" do
    with_ollama_envs do
      renderer, _prime_session, manager, _stack = build_ask_forked_manager

      with_stubbed_ask(->(session : Enkaidu::Session, query : String) {
        session.as(AskForkedTestSession).ask_forked_append_canned_turn(query, CANNED_RESPONSE)
      }) do
        manager.ask_forked_session("forked query")
      end

      pushed_events = renderer.events.select { |e| e.is_a?(Enkaidu::SessionPushedEvent) }
        .map(&.as(Enkaidu::SessionPushedEvent))
      popped_events = renderer.events.select { |e| e.is_a?(Enkaidu::SessionPoppedEvent) }
        .map(&.as(Enkaidu::SessionPoppedEvent))

      expect(pushed_events.size).to eq(1)
      pushed = pushed_events.first
      expect(pushed.depth).to eq(2)
      expect(pushed.keep_tools?).to be_true
      expect(pushed.keep_prompts?).to be_true
      expect(pushed.keep_history?).to be_false

      expect(popped_events.size).to eq(1)
      # The pop is reported after the stack entry is removed, at depth 1.
      expect(popped_events.first.depth).to eq(1)

      pushed_index = renderer.events.index { |e| e.is_a?(Enkaidu::SessionPushedEvent) }.not_nil!
      popped_index = renderer.events.index { |e| e.is_a?(Enkaidu::SessionPoppedEvent) }.not_nil!
      expect(pushed_index).to be < popped_index
    end
  end

  it "returns the extracted SessionOuter JSON of the forked session's turn" do
    with_ollama_envs do
      _renderer, _prime_session, manager, _stack = build_ask_forked_manager

      result = nil.as(String?)
      with_stubbed_ask(->(session : Enkaidu::Session, query : String) {
        session.as(AskForkedTestSession).ask_forked_append_canned_turn(query, CANNED_RESPONSE)
      }) do
        result = manager.ask_forked_session("forked query")
      end

      expect(result).to be_a(String)
      parsed = JSON.parse(result.as(String))
      expect(parsed.as_a?.try(&.size)).to eq(2)

      messages = parsed.as_a
      expect(messages.first["role"].as_s).to eq("user")
      expect(messages.last["role"].as_s).to eq("assistant")
      expect(messages.last["content"].as_s).to eq(CANNED_RESPONSE)
    end
  end

  it "does not carry anything back into the parent session (Retain::None)" do
    with_ollama_envs do
      _renderer, prime_session, manager, _stack = build_ask_forked_manager

      with_stubbed_ask(->(session : Enkaidu::Session, query : String) {
        session.as(AskForkedTestSession).ask_forked_append_canned_turn(query, CANNED_RESPONSE)
      }) do
        manager.ask_forked_session("forked query")
      end

      # The canned turn only ever existed on the popped fork; with
      # `Retain::None` nothing is appended back to the prime session, whose
      # history therefore stays empty (extraction yields "[]", not content).
      prime_chat = prime_session.ask_forked_chat
      expect(prime_chat.extract_conversations(LLM::Conversation::LatestOuter)).to eq("[]")
      expect(prime_chat.extract_conversations(LLM::Conversation::SessionOuter)).to eq("[]")
    end
  end

  it "returns an empty JSON array when the ask produced no conversation" do
    with_ollama_envs do
      _renderer, _prime_session, manager, stack = build_ask_forked_manager

      # Stub that appends nothing: extraction still runs (it never raises on
      # this path), yielding an empty message list serialized as "[]" rather
      # than nil -- the source has no rescue, so nil is not actually
      # reachable here; document the real behavior, not the doc comment.
      result = nil.as(String?)
      with_stubbed_ask(->(_session : Enkaidu::Session, _query : String) { nil }) do
        result = manager.ask_forked_session("forked query")
      end

      expect(result).to eq("[]")
      expect(stack.depth).to eq(1)
    end
  end
end
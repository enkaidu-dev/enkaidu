require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 67: Slash `/session pop ...` -- parses `retain=` and
# `replace=` flags, pops the stack, and renders the popped session.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_session_pop_with`,
# src/enkaidu/session_stack.cr, `pop_session`):
# - The command matches `.expect?(NAME, "pop", retain: SESSION_POP_RETAIN_NIL,
#   replace: YES_NO_NIL)` where
#   `SESSION_POP_RETAIN_NIL = ["none", "last_full", "last_outline", "session",
#   "session_outline", nil]` and `YES_NO_NIL = ["yes", "no", nil]`. Any other
#   value (or a stray extra arg) fails `expect?` and falls through to the
#   "Unknown or incomplete sub-command" warning without popping.
# - `retain` defaults to "none" and `replace` defaults to "no"; both are
#   forwarded to `SessionStack#pop_session`, which pops the fork (no-op at
#   depth 1), erases the parent history when `replace` is true, and appends
#   the popped conversation per the `Retain` mode.
# - On a successful pop the block renders `session_popped(depth:)` with the
#   stack depth AFTER the pop (the parent depth).
# - NOTE: the in-code comment above `handle_session_pop_with` documents
#   `retain={none|last|all|outline}`, which does NOT match the actual
#   accepted values (`none|last_full|last_outline|session|session_outline`);
#   the user-facing HELP text is correct.
#
# The wiretap renderer no-ops `emit`, where `SessionPoppedEvent` lands, so
# this spec uses a local event-capturing renderer subclass. Session
# construction emits a "Using model ..." info line; env noise is filtered
# with `non_skill_scan_warnings`. Spec-only reopening uses the unique
# `pop_cmd_spec_` prefix.

# Renderer capturing render events on top of the wiretap test renderer.
class PopCmdSpecEventRenderer < EnkaiduWiretapTestRenderer
  getter events = [] of Enkaidu::RenderEvent

  def emit(event : Enkaidu::RenderEvent) : Nil
    @events << event
  end

  def popped_events : Array(Enkaidu::SessionPoppedEvent)
    events.select { |e| e.is_a?(Enkaidu::SessionPoppedEvent) }
      .map(&.as(Enkaidu::SessionPoppedEvent))
  end
end

class LLM::Context::Legacy::Chat
  # Spec-only: summarize history as {role, text} pairs for offline assertions.
  def pop_cmd_spec_history_summaries : Array(Tuple(String, String))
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
  def pop_cmd_spec_history_summaries : Array(Tuple(String, String))
    chat.as(LLM::Context::Legacy::Chat).pop_cmd_spec_history_summaries
  end

  # Spec-only: append one user/assistant turn without any LLM call.
  def pop_cmd_spec_append_canned_turn(query : String, response : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
    chat.append_message(LLM::Message::Response.new(response, reasoning: nil))
  end

  # Spec-only: append a three-message tool-call turn (user prompt, assistant
  # response with tool calls, tool result) so "outline" retention (first user
  # message plus last message) is distinguishable from "full" retention.
  def pop_cmd_spec_append_tool_turn(prompt : String, call_id : String, tool_name : String, arguments : String, output : String) : Nil
    tool_calls = JSON.parse(%([{"id":"#{call_id}","function":{"name":"#{tool_name}","arguments":#{arguments.to_json}}}])).as_a
    chat.append_message(LLM::Message::MultiContent.new(prompt: prompt))
    chat.append_message(LLM::Message::Response.new(nil, reasoning: nil, tool_calls: tool_calls))
    chat.append_message(LLM::Message::ToolCall.new(call_id, tool_name, output))
  end
end

Spectator.describe "Slash /session pop" do
  include EnkaiduSessionWiretapHelpers

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  PARENT_HISTORY = [
    {"user", "parent prompt"},
    {"assistant", "parent response"},
  ] of Tuple(String, String)

  def build_pop_manager
    renderer = PopCmdSpecEventRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  # Builds a manager at depth 2: the parent session has one canned turn and
  # a fork has been pushed. Returns the pieces plus the fork session.
  def build_popped_manager
    renderer, options, parent, manager = build_pop_manager
    parent.pop_cmd_spec_append_canned_turn("parent prompt", "parent response")
    slash_command.handle(manager, CommandParser.new("/session push"))
    {renderer, options, parent, manager, manager.current.session}
  end

  describe "after a push" do
    it "pops the fork and renders a SessionPopped event at the parent depth" do
      with_ollama_envs do
        renderer, _options, parent, manager, _fork = build_popped_manager
        responses_before = renderer.responses.size
        warnings_before = renderer.warnings.size
        errors_before = renderer.errors.size

        slash_command.handle(manager, CommandParser.new("/session pop"))

        # The fork is gone and the parent is current again.
        expect(manager.current.depth).to eq(1)
        expect(manager.current.session).to be(parent)

        # The pop is rendered with the depth AFTER the pop.
        popped = renderer.popped_events
        expect(popped.size).to eq(1)
        expect(popped.first.depth).to eq(1)

        # Default retain=none: the parent keeps only its own history.
        expect(parent.pop_cmd_spec_history_summaries).to eq(PARENT_HISTORY)

        # Nothing was reported to the user and nothing failed silently.
        expect(renderer.responses.size).to eq(responses_before)
        expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
        expect(renderer.errors.size).to eq(errors_before)
      end
    end
  end

  describe "with retain values" do
    it "parses retain=last_full to carry the last conversation to the parent" do
      with_ollama_envs do
        renderer, _options, parent, manager, fork = build_popped_manager
        fork.pop_cmd_spec_append_canned_turn("fork prompt", "fork response")

        slash_command.handle(manager,
          CommandParser.new("/session pop retain=last_full"))

        expect(manager.current.depth).to eq(1)
        expect(manager.current.session).to be(parent)
        expect(renderer.popped_events.size).to eq(1)
        expect(renderer.popped_events.first.depth).to eq(1)

        # Only the latest conversation crosses the pop.
        expect(parent.pop_cmd_spec_history_summaries).to eq(PARENT_HISTORY + [
          {"user", "fork prompt"},
          {"assistant", "fork response"},
        ])
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "parses retain=last_outline to carry only the outer messages" do
      with_ollama_envs do
        renderer, _options, parent, manager, fork = build_popped_manager
        # A three-message turn: only the first user message and the last
        # message survive an "outline" retention.
        fork.pop_cmd_spec_append_tool_turn("tool question", "call_1", "echo", "{}", "tool output")

        slash_command.handle(manager,
          CommandParser.new("/session pop retain=last_outline"))

        expect(manager.current.depth).to eq(1)
        expect(renderer.popped_events.size).to eq(1)
        expect(parent.pop_cmd_spec_history_summaries).to eq(PARENT_HISTORY + [
          {"user", "tool question"},
          {"tool", "tool output"},
        ])
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "parses retain=session to carry the whole branched session" do
      with_ollama_envs do
        renderer, _options, parent, manager, fork = build_popped_manager
        # Both turns were added after the branch point, so the entire
        # branched session -- not just the latest conversation -- is kept.
        fork.pop_cmd_spec_append_canned_turn("early fork prompt", "early fork response")
        fork.pop_cmd_spec_append_canned_turn("late fork prompt", "late fork response")

        slash_command.handle(manager,
          CommandParser.new("/session pop retain=session"))

        expect(manager.current.depth).to eq(1)
        expect(renderer.popped_events.size).to eq(1)
        expect(parent.pop_cmd_spec_history_summaries).to eq(PARENT_HISTORY + [
          {"user", "early fork prompt"},
          {"assistant", "early fork response"},
          {"user", "late fork prompt"},
          {"assistant", "late fork response"},
        ])
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "parses retain=session_outline to carry the branch prompt and final response" do
      with_ollama_envs do
        renderer, _options, parent, manager, fork = build_popped_manager
        fork.pop_cmd_spec_append_canned_turn("early fork prompt", "early fork response")
        fork.pop_cmd_spec_append_canned_turn("late fork prompt", "late fork response")

        slash_command.handle(manager,
          CommandParser.new("/session pop retain=session_outline"))

        expect(manager.current.depth).to eq(1)
        expect(renderer.popped_events.size).to eq(1)
        # First message from the branch point plus the very last message.
        expect(parent.pop_cmd_spec_history_summaries).to eq(PARENT_HISTORY + [
          {"user", "early fork prompt"},
          {"assistant", "late fork response"},
        ])
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end
  end

  describe "with replace flags" do
    it "parses replace=yes to erase the parent history before retaining" do
      with_ollama_envs do
        renderer, _options, parent, manager, fork = build_popped_manager
        fork.pop_cmd_spec_append_canned_turn("fork prompt", "fork response")

        slash_command.handle(manager,
          CommandParser.new("/session pop retain=last_full replace=yes"))

        expect(manager.current.depth).to eq(1)
        expect(renderer.popped_events.size).to eq(1)

        # The parent's own history was erased; only the retained
        # conversation survives.
        expect(parent.pop_cmd_spec_history_summaries).to eq([
          {"user", "fork prompt"},
          {"assistant", "fork response"},
        ])
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "parses replace=no the same as the default" do
      with_ollama_envs do
        renderer, _options, parent, manager, fork = build_popped_manager
        fork.pop_cmd_spec_append_canned_turn("fork prompt", "fork response")

        slash_command.handle(manager,
          CommandParser.new("/session pop retain=last_full replace=no"))

        expect(manager.current.depth).to eq(1)
        expect(renderer.popped_events.size).to eq(1)

        # The parent keeps its own history and gains the fork's turn.
        expect(parent.pop_cmd_spec_history_summaries).to eq(PARENT_HISTORY + [
          {"user", "fork prompt"},
          {"assistant", "fork response"},
        ])
      end
    end
  end

  describe "with invalid flag values" do
    it "warns and does not pop for an invalid retain value" do
      with_ollama_envs do
        renderer, _options, _parent, manager, _fork = build_popped_manager
        responses_before = renderer.responses.size

        slash_command.handle(manager,
          CommandParser.new("/session pop retain=maybe"))

        # The mismatched retain value fails `expect?` and is reported.
        expect(non_skill_scan_warnings(renderer.warnings)).to contain(
          "Unknown or incomplete sub-command: '/session pop retain=maybe'")
        # Nothing was popped or answered.
        expect(manager.current.depth).to eq(2)
        expect(renderer.popped_events).to be_empty
        expect(renderer.responses.size).to eq(responses_before)
        expect(renderer.errors).to be_empty
      end
    end

    it "warns and does not pop for an invalid replace value" do
      with_ollama_envs do
        renderer, _options, _parent, manager, _fork = build_popped_manager

        slash_command.handle(manager,
          CommandParser.new("/session pop replace=surely"))

        expect(non_skill_scan_warnings(renderer.warnings)).to contain(
          "Unknown or incomplete sub-command: '/session pop replace=surely'")
        expect(manager.current.depth).to eq(2)
        expect(renderer.popped_events).to be_empty
        expect(renderer.errors).to be_empty
      end
    end
  end
end
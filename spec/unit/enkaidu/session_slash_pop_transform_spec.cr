require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 68: Slash `/session pop_and_transform prefix=... response=...
# [replace=...]` -- transforms the popped session's last Response into a
# synthetic user prompt (prefix + that response) plus a new assistant
# response, appends them to the parent, pops the stack, and renders the
# popped session.
#
# Source facts (src/enkaidu/slash/session.cr,
# `handle_session_pop_and_transform`, src/enkaidu/session_stack.cr,
# `pop_session_with_transformed_response`):
# - The command matches
#   `.expect?(NAME, "pop_and_transform", replace: YES_NO_NIL, prefix: String,
#   response: String)`; missing/extra/invalid args fail `expect?` and fall
#   through to the "Unknown or incomplete sub-command" warning without
#   popping.
# - `replace` defaults to "no" and is forwarded to
#   `pop_session_with_transformed_response`, which pops the fork (no-op at
#   depth 1), optionally erases the parent history, and asks the popped
#   session to transform its last Response via
#   `prev.append_last_response_as_prompt(to: parent, prompt_prefix:,
#   new_response:)`. Without a Response in the popped session's history,
#   nothing synthetic is appended.
# - On a successful pop the block renders `session_popped(depth:)` with the
#   stack depth AFTER the pop (the parent depth).
# - Quirk: `pop_session_with_transformed_response` always returns `false`,
#   even when it popped and yielded; the handler ignores the return value,
#   so this is only observable at the stack level (task 56 spec).
#
# The wiretap renderer no-ops `emit`, where `SessionPoppedEvent` lands, so
# this spec uses a local event-capturing renderer subclass. Session
# construction emits a "Using model ..." info line; env noise is filtered
# with `non_skill_scan_warnings`. Spec-only reopening uses the unique
# `pop_transform_cmd_spec_` prefix.

# Renderer capturing render events on top of the wiretap test renderer.
class PopTransformCmdSpecEventRenderer < EnkaiduWiretapTestRenderer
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
  def pop_transform_cmd_spec_history_summaries : Array(Tuple(String, String))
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
  def pop_transform_cmd_spec_history_summaries : Array(Tuple(String, String))
    chat.as(LLM::Context::Legacy::Chat).pop_transform_cmd_spec_history_summaries
  end

  # Spec-only: append one user/assistant turn without any LLM call.
  def pop_transform_cmd_spec_append_canned_turn(query : String, response : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
    chat.append_message(LLM::Message::Response.new(response, reasoning: nil))
  end
end

Spectator.describe "Slash /session pop_and_transform" do
  include EnkaiduSessionWiretapHelpers

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  PARENT_HISTORY = [
    {"user", "parent prompt"},
    {"assistant", "parent response"},
  ] of Tuple(String, String)

  # NOTE: named arg values are K=V without spaces (see CommandParser), so
  # single-word values are used here, matching the HELP text style
  # (`response=NEWRESPONSE`).
  SYNTHETIC_TURN = [
    {"user", "PREFIX:parent response"},
    {"assistant", "NEWRESPONSE"},
  ] of Tuple(String, String)

  def build_pop_transform_manager
    renderer = PopTransformCmdSpecEventRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  # Builds a manager at depth 2: the parent has one canned turn and a fork
  # (also with one canned turn, so the transform has a Response to consume)
  # has been pushed. Returns the pieces plus the fork session.
  def build_popped_manager
    renderer, options, parent, manager = build_pop_transform_manager
    parent.pop_transform_cmd_spec_append_canned_turn("parent prompt", "parent response")
    slash_command.handle(manager, CommandParser.new("/session push"))
    {renderer, options, parent, manager, manager.current.session}
  end

  describe "after a push" do
    it "pops the fork, appends the synthetic turn, and renders a SessionPopped event at the parent depth" do
      with_ollama_envs do
        renderer, _options, parent, manager, _fork = build_popped_manager
        responses_before = renderer.responses.size
        warnings_before = renderer.warnings.size
        errors_before = renderer.errors.size

        slash_command.handle(manager,
          CommandParser.new("/session pop_and_transform prefix=PREFIX: response=NEWRESPONSE"))

        # The fork is gone and the parent is current again.
        expect(manager.current.depth).to eq(1)
        expect(manager.current.session).to be(parent)

        # The pop is rendered with the depth AFTER the pop.
        popped = renderer.popped_events
        expect(popped.size).to eq(1)
        expect(popped.first.depth).to eq(1)

        # The fork's last response was transformed into a synthetic prompt
        # (prefix + that response) and followed by the new response; the
        # parent keeps its own history (replace defaults to "no").
        expect(parent.pop_transform_cmd_spec_history_summaries).to eq(PARENT_HISTORY + SYNTHETIC_TURN)

        # Nothing was answered and nothing failed silently.
        expect(renderer.responses.size).to eq(responses_before)
        expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
        expect(renderer.errors.size).to eq(errors_before)
      end
    end

    it "parses replace=yes to erase the parent history before appending the synthetic turn" do
      with_ollama_envs do
        renderer, _options, parent, manager, _fork = build_popped_manager

        slash_command.handle(manager,
          CommandParser.new("/session pop_and_transform prefix=PREFIX: response=NEWRESPONSE replace=yes"))

        expect(manager.current.depth).to eq(1)
        expect(renderer.popped_events.size).to eq(1)

        # The parent's own history was erased; only the synthetic turn
        # survives.
        expect(parent.pop_transform_cmd_spec_history_summaries).to eq(SYNTHETIC_TURN)
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "parses replace=no the same as the default" do
      with_ollama_envs do
        renderer, _options, parent, manager, _fork = build_popped_manager

        slash_command.handle(manager,
          CommandParser.new("/session pop_and_transform prefix=PREFIX: response=NEWRESPONSE replace=no"))

        expect(manager.current.depth).to eq(1)
        expect(renderer.popped_events.size).to eq(1)

        # The parent keeps its own history and gains the synthetic turn.
        expect(parent.pop_transform_cmd_spec_history_summaries).to eq(PARENT_HISTORY + SYNTHETIC_TURN)
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "pops without appending anything when the fork has no response to transform" do
      with_ollama_envs do
        renderer, _options, parent, manager = build_pop_transform_manager
        # This parent has no history at all; a fork pushed without history
        # has no Response, so the transform has nothing to consume.
        slash_command.handle(manager, CommandParser.new("/session push keep_history=no"))

        slash_command.handle(manager,
          CommandParser.new("/session pop_and_transform prefix=PREFIX: response=NEWRESPONSE"))

        expect(manager.current.depth).to eq(1)
        expect(renderer.popped_events.size).to eq(1)
        # The pop still happened; only the synthetic turn is missing.
        expect(parent.pop_transform_cmd_spec_history_summaries).to be_empty
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end
  end

  describe "with missing or invalid arguments" do
    it "warns and does not pop when prefix is missing" do
      with_ollama_envs do
        renderer, _options, _parent, manager, _fork = build_popped_manager
        responses_before = renderer.responses.size

        slash_command.handle(manager,
          CommandParser.new("/session pop_and_transform response=NEWRESPONSE"))

        expect(non_skill_scan_warnings(renderer.warnings)).to contain(
          "Unknown or incomplete sub-command: '/session pop_and_transform response=NEWRESPONSE'")
        # Nothing was popped or rendered.
        expect(manager.current.depth).to eq(2)
        expect(renderer.popped_events).to be_empty
        expect(renderer.responses.size).to eq(responses_before)
        expect(renderer.errors).to be_empty
      end
    end

    it "warns and does not pop when response is missing" do
      with_ollama_envs do
        renderer, _options, _parent, manager, _fork = build_popped_manager

        slash_command.handle(manager,
          CommandParser.new("/session pop_and_transform prefix=PREFIX:"))

        expect(non_skill_scan_warnings(renderer.warnings)).to contain(
          "Unknown or incomplete sub-command: '/session pop_and_transform prefix=PREFIX:'")
        expect(manager.current.depth).to eq(2)
        expect(renderer.popped_events).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "warns and does not pop for an invalid replace value" do
      with_ollama_envs do
        renderer, _options, _parent, manager, _fork = build_popped_manager

        slash_command.handle(manager,
          CommandParser.new("/session pop_and_transform prefix=PREFIX: response=NEWRESPONSE replace=surely"))

        expect(non_skill_scan_warnings(renderer.warnings)).to contain(
          "Unknown or incomplete sub-command: '/session pop_and_transform prefix=PREFIX: response=NEWRESPONSE replace=surely'")
        expect(manager.current.depth).to eq(2)
        expect(renderer.popped_events).to be_empty
        expect(renderer.errors).to be_empty
      end
    end
  end
end
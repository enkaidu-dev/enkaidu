require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 69: Slash `/session x-squish [exclude_past_turns=N]` -- warns that
# squishing is experimental, squishes the current session history, and responds.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_session_x_squish`):
# - The command matches `.expect?(NAME, "x-squish", exclude_past_turns: String?)`.
# - `exclude_past_turns` is parsed with `cmd.arg_named?("exclude_past_turns").try(&.as(String).to_i32?) || 0`
#   (an unparseable value would fall back to 0, but a non-Single-word value fails
#   `expect?` routing instead -- see task 68 lesson about CommandParser args).
# - Emits `renderer.warning_with("Session squishing is an experimental operation.")`
#   BEFORE squishing, then calls `session.squish_history(exclude_past_turns)`.
# - Responds with "Session squished #{count} messages." when count is positive,
#   otherwise the exact string "Session not squished" (NOTE: the checklist text
#   claimed "Session squished." -- the source does not emit that string).
# - `squish_history` (src/enkaidu/session/lifecycle.cr) reduces history by dropping
#   intermediate responses per turn and clears usage; it returns 0 on an empty
#   session (see spec/unit/enkaidu/session_squish_history_spec.cr).
#
# Session construction emits a "Using model ..." info line; env noise is filtered
# with `non_skill_scan_warnings`. Spec-only reopening uses the unique
# `squish_cmd_spec_` prefix.

class SquishCmdSpecProbeSession < EnkaiduWiretapTestSession
  # `chat` is protected on Enkaidu::Session; expose it via direct ivar access
  # from within the subclass (same pattern as SquishHistoryProbeSession).
  def chat : LLM::Chat
    @chat
  end
end

class LLM::Context::Legacy::Chat
  # Spec-only: number of messages currently in history.
  def squish_cmd_spec_history_size : Int32
    history.size
  end
end

Spectator.describe "Slash /session x-squish" do
  include EnkaiduSessionWiretapHelpers

  def build_squish_manager
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = SquishCmdSpecProbeSession.new(renderer, options)
    manager = Enkaidu::SessionManager.new(session)
    {manager, renderer, session}
  end

  def run_x_squish(manager, input = "/session x-squish")
    Enkaidu::Slash::SessionCommand.new.handle(manager, CommandParser.new(input))
  end

  it "warns experimental and responds 'Session not squished' on an empty session" do
    with_ollama_envs do
      manager, renderer, session = build_squish_manager

      warnings_before = renderer.warnings.size
      responses_before = renderer.responses.size

      run_x_squish(manager)

      new_warnings = non_skill_scan_warnings(renderer.warnings[warnings_before..])
      new_responses = renderer.responses[responses_before..]

      expect(new_warnings).to eq(["Session squishing is an experimental operation."])
      expect(new_responses).to eq(["Session not squished"])
      expect(renderer.errors).to be_empty
      expect(session.chat.squish_cmd_spec_history_size).to eq(0)
    end
  end

  it "squishes a seeded history and responds with the squished message count" do
    with_ollama_envs do
      manager, renderer, session = build_squish_manager

      # Seed a turn with an intermediate response so squishing has work to do
      # (squish drops intermediate responses per turn; a bare prompt+response
      # turn has nothing to squish -- mirrors session_squish_history_spec seeding).
      session.chat.append_message(LLM::Message::MultiContent.new("hello"))
      session.chat.append_message(LLM::Message::Response.new("intermediate", nil))
      session.chat.append_message(LLM::Message::Response.new("world", nil))
      session.chat.append_message(LLM::Message::MultiContent.new("next"))
      session.chat.append_message(LLM::Message::Response.new("done", nil))
      history_before = session.chat.squish_cmd_spec_history_size

      warnings_before = renderer.warnings.size
      responses_before = renderer.responses.size

      run_x_squish(manager)

      new_warnings = non_skill_scan_warnings(renderer.warnings[warnings_before..])
      new_responses = renderer.responses[responses_before..]

      expect(new_warnings).to eq(["Session squishing is an experimental operation."])
      expect(new_responses.size).to eq(1)
      expect(new_responses.first).to match(/^Session squished \d+ messages\.$/)
      expect(session.chat.squish_cmd_spec_history_size).to be < history_before
      expect(renderer.errors).to be_empty
    end
  end

  it "honors the exclude_past_turns=N argument" do
    with_ollama_envs do
      manager, renderer, _session = build_squish_manager

      run_x_squish(manager, "/session x-squish exclude_past_turns=1")

      new_warnings = non_skill_scan_warnings(renderer.warnings)
      new_responses = renderer.responses

      expect(new_warnings).to eq(["Session squishing is an experimental operation."])
      # Fresh session has no history to squish, so the negative branch responds.
      expect(new_responses).to eq(["Session not squished"])
    end
  end
end
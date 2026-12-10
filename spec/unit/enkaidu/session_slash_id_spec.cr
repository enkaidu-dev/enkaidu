require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 59: Slash `/session id` -- responds with the current
# session's unique ID.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_session_id`):
# - The handler is `session.renderer.respond_with(session.id)` with no help
#   argument, so capturing plain `renderer.responses` suffices.
# - `Session#id` is a `UUID.v7` generated once per session
#   (src/enkaidu/session.cr, `getter id = UUID.v7.to_s`), so each new session
#   (e.g. a fresh stack via `new_session_stack`) has a distinct id.
#
# No live LLM calls: everything runs inside `with_ollama_envs`. Session
# construction emits a "Using model ..." info line; messages are sliced or
# filtered, never asserted to be empty without filtering.

Spectator.describe "Slash /session id" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a plain test session with no config side effects.
  def build_id_manager
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  it "responds with the current session's id" do
    with_ollama_envs do
      renderer, _options, session, manager = build_id_manager

      responses_before = renderer.responses.size
      slash_command.handle(manager, CommandParser.new("/session id"))
      new_responses = renderer.responses[responses_before..]

      expect(new_responses).to eq([session.id])
      expect(renderer.warnings).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "gives the same id when invoked repeatedly" do
    with_ollama_envs do
      renderer, _options, session, manager = build_id_manager

      first_before = renderer.responses.size
      slash_command.handle(manager, CommandParser.new("/session id"))
      first = renderer.responses[first_before..]

      second_before = renderer.responses.size
      slash_command.handle(manager, CommandParser.new("/session id"))
      second = renderer.responses[second_before..]

      expect(first).to eq([session.id])
      expect(second).to eq([session.id])
    end
  end

  it "reports a different id after switching to a new stack" do
    with_ollama_envs do
      renderer, _options, session, manager = build_id_manager
      original_id = session.id

      # `new_session_stack` creates a fresh session with its own id.
      manager.new_session_stack("second", nil) { |_new_session| }
      new_session = manager.current.session

      responses_before = renderer.responses.size
      slash_command.handle(manager, CommandParser.new("/session id"))
      new_responses = renderer.responses[responses_before..]

      expect(new_session.id).not_to eq(original_id)
      expect(new_responses).to eq([new_session.id])

      # Going back to the original stack restores the original id.
      manager.goto_session_stack("prime")

      back_before = renderer.responses.size
      slash_command.handle(manager, CommandParser.new("/session id"))
      back_responses = renderer.responses[back_before..]

      expect(back_responses).to eq([original_id])
    end
  end

  it "emits no info, warnings, or errors beyond session setup noise" do
    with_ollama_envs do
      renderer, _options, _session, manager = build_id_manager

      info_before = renderer.info_messages.size
      warnings_before = renderer.warnings.size
      slash_command.handle(manager, CommandParser.new("/session id"))

      expect(renderer.info_messages[info_before..]).to be_empty
      expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
      expect(renderer.errors).to be_empty
    end
  end
end
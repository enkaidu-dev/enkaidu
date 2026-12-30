require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 60: Slash `/session usage` -- formats token usage or a
# no-usage message.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_session_usage`):
# - With usage: `respond_with("Current session usage: #{usage.total_tokens}
#   tokens (prompt: #{usage.prompt_tokens}, completion:
#   #{usage.completion_tokens}})")` -- note the source has a stray `}` after
#   the completion count; asserted exactly as written.
# - Without usage: `respond_with("No usage data for curent session at this
#   time.")` -- the source misspells "current"; asserted exactly as written.
# - `Session#usage` is `delegate usage, to: @chat` (src/enkaidu/session.cr),
#   so a spec-local subclass overrides `usage` directly; no live LLM calls.
#
# Everything runs inside `with_ollama_envs`. Session construction emits a
# "Using model ..." info line; messages are sliced or filtered, never
# asserted to be empty without filtering.

# Session whose `usage` can be stubbed from the spec without touching chat.
class UsageSpecSession < EnkaiduWiretapTestSession
  property usage_spec_usage : LLM::Usage?

  def usage : LLM::Usage?
    usage_spec_usage
  end
end

Spectator.describe "Slash /session usage" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a usage-stubbable test session with no config side
  # effects.
  def build_usage_manager
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = UsageSpecSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  it "responds with a no-usage message for a fresh session" do
    with_ollama_envs do
      renderer, _options, session, manager = build_usage_manager

      expect(session.usage).to be_nil

      responses_before = renderer.responses.size
      slash_command.handle(manager, CommandParser.new("/session usage"))
      new_responses = renderer.responses[responses_before..]

      # Typo "curent" is in the source; asserted as emitted.
      expect(new_responses).to eq(["No usage data for curent session at this time."])
      expect(renderer.warnings).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "formats total, prompt, and completion tokens when usage is present" do
    with_ollama_envs do
      renderer, _options, session, manager = build_usage_manager

      session.usage_spec_usage = LLM::Usage.from_json(
        %({"prompt_tokens": 11, "completion_tokens": 22, "total_tokens": 33})
      )

      responses_before = renderer.responses.size
      slash_command.handle(manager, CommandParser.new("/session usage"))
      new_responses = renderer.responses[responses_before..]

      # Stray "}" after the completion count is in the source; asserted as
      # emitted.
      expect(new_responses).to eq([
        "Current session usage: 33 tokens (prompt: 11, completion: 22})"
      ])
      expect(renderer.warnings).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "emits no info, warnings, or errors beyond session setup noise" do
    with_ollama_envs do
      renderer, _options, session, manager = build_usage_manager
      session.usage_spec_usage = LLM::Usage.from_json("{}")

      info_before = renderer.info_messages.size
      warnings_before = renderer.warnings.size

      slash_command.handle(manager, CommandParser.new("/session usage"))

      expect(renderer.info_messages[info_before..]).to be_empty
      expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
      expect(renderer.errors).to be_empty
    end
  end
end
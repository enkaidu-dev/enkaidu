require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 70: Slash unknown command -- warns "Unknown or incomplete sub-command".
#
# Source facts (src/enkaidu/slash/session.cr):
# - The `else` branch of `handle_compound_commands` (~line 123) emits
#   `session.renderer.warning_with("Unknown or incomplete sub-command: '#{cmd.input}'",
#   help: HELP, markdown: true)`.
# - Reachable for: a bare unknown subcommand (`/session bogus`), an unknown subcommand
#   with extra arguments, a bare `/session` with no subcommand (matches no `expect?`
#   in `handle`, falls through the outer `else` into compound handling), and an invalid
#   flag value on an existing subcommand (`/session push keep_history=maybe` fails the
#   `YES_NO_NIL` expect? and lands in the same branch).
# - The help text is passed via the `help:` argument of `warning_with`; the shared
#   `EnkaiduWiretapTestRenderer#warning_with` only captures the message, so one example
#   uses a spec-local subclass that also captures `help` to assert the help is passed.
#
# Session construction emits a "Using model ..." info line; env noise is filtered with
# `non_skill_scan_warnings` (skill-scan failures are real warnings here). Spec-only
# reopening uses the unique `unknown_cmd_spec_` prefix.

class UnknownCmdSpecHelpRenderer < EnkaiduWiretapTestRenderer
  getter help_messages = [] of String

  def warning_with(message, help = nil, markdown = false) : Nil
    @warnings << message.to_s
    @help_messages << help.to_s if help
  end
end

class UnknownCmdSpecProbeSession < EnkaiduWiretapTestSession
  # `chat` is protected on Enkaidu::Session; expose it from within the subclass
  # (same pattern as SquishCmdSpecProbeSession).
  def chat : LLM::Chat
    @chat
  end
end

Spectator.describe "Slash unknown /session sub-command" do
  include EnkaiduSessionWiretapHelpers

  def build_unknown_manager(renderer : Enkaidu::SessionRenderer = EnkaiduWiretapTestRenderer.new)
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = UnknownCmdSpecProbeSession.new(renderer, options)
    manager = Enkaidu::SessionManager.new(session)
    {manager, renderer, session}
  end

  def run_session_command(manager, input)
    Enkaidu::Slash::SessionCommand.new.handle(manager, CommandParser.new(input))
  end

  it "warns for a bare unknown subcommand" do
    with_ollama_envs do
      manager, renderer, _session = build_unknown_manager

      warnings_before = renderer.warnings.size
      responses_before = renderer.responses.size

      run_session_command(manager, "/session bogus")

      new_warnings = non_skill_scan_warnings(renderer.warnings[warnings_before..])
      expect(new_warnings).to eq(["Unknown or incomplete sub-command: '/session bogus'"])
      # Nothing else happens on the unknown path.
      expect(renderer.responses[responses_before..]).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "warns for an unknown subcommand with extra arguments" do
    with_ollama_envs do
      manager, renderer, _session = build_unknown_manager

      run_session_command(manager, "/session bogus extra arg=1")

      new_warnings = non_skill_scan_warnings(renderer.warnings)
      expect(new_warnings).to eq(["Unknown or incomplete sub-command: '/session bogus extra arg=1'"])
      expect(renderer.errors).to be_empty
    end
  end

  it "warns for a bare /session with no subcommand" do
    with_ollama_envs do
      manager, renderer, _session = build_unknown_manager

      run_session_command(manager, "/session")

      new_warnings = non_skill_scan_warnings(renderer.warnings)
      expect(new_warnings).to eq(["Unknown or incomplete sub-command: '/session'"])
      expect(renderer.errors).to be_empty
    end
  end

  it "warns for an invalid flag value on an existing subcommand" do
    with_ollama_envs do
      manager, renderer, _session = build_unknown_manager

      # `keep_history=maybe` fails the YES_NO_NIL expect? in handle_compound_commands,
      # so the push branch never runs and the unknown/incomplete branch warns instead.
      run_session_command(manager, "/session push keep_history=maybe")

      new_warnings = non_skill_scan_warnings(renderer.warnings)
      expect(new_warnings).to eq(["Unknown or incomplete sub-command: '/session push keep_history=maybe'"])
      expect(renderer.errors).to be_empty
    end
  end

  it "passes the HELP text as the help argument of the warning" do
    with_ollama_envs do
      renderer = UnknownCmdSpecHelpRenderer.new
      manager, _renderer, _session = build_unknown_manager(renderer)

      run_session_command(manager, "/session bogus")

      new_warnings = non_skill_scan_warnings(renderer.warnings)
      expect(new_warnings).to eq(["Unknown or incomplete sub-command: '/session bogus'"])
      expect(renderer.help_messages).to eq([Enkaidu::Slash::SessionCommand::HELP])
    end
  end
end
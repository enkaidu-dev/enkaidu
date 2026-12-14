require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 71: Slash handler exceptions -- render warning with help.
#
# Source facts (src/enkaidu/slash/session.cr):
# - `SessionCommand#handle` wraps every branch in a `rescue e` that emits
#   `session_manager.current.session.renderer.warning_with("#{e.message}",
#   help: HELP, markdown: true)` — the exception is swallowed, never re-raised.
# - Easiest reachable trigger that passes arg parsing but raises downstream:
#   `/session save <path-inside-missing-directory>` — `handle_session_save`
#   calls `File.open(path, "w")` BEFORE any `respond_with`, so the rescue is
#   the only observable and `responses` stays empty.
# - The help text is passed via the `help:` argument of `warning_with`; the
#   shared `EnkaiduWiretapTestRenderer#warning_with` only captures the message,
#   so a spec-local subclass (ExcCmdSpecHelpRenderer) also captures `help`.
#
# Session construction emits a "Using model ..." info line; env noise is filtered
# with `non_skill_scan_warnings`. Spec-only reopening uses the unique
# `exc_cmd_spec_` prefix (the spec binary compiles all files together).

class ExcCmdSpecHelpRenderer < EnkaiduWiretapTestRenderer
  getter help_messages = [] of String

  def warning_with(message, help = nil, markdown = false) : Nil
    @warnings << message.to_s
    @help_messages << help.to_s if help
  end
end

class ExcCmdSpecProbeSession < EnkaiduWiretapTestSession
  # `chat` is protected on Enkaidu::Session; expose it from within the subclass
  # (same pattern as UnknownCmdSpecProbeSession).
  def chat : LLM::Chat
    @chat
  end
end

Spectator.describe "Slash /session handler exceptions" do
  include EnkaiduSessionWiretapHelpers

  def build_exc_manager(renderer : Enkaidu::SessionRenderer = EnkaiduWiretapTestRenderer.new)
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = ExcCmdSpecProbeSession.new(renderer, options)
    manager = Enkaidu::SessionManager.new(session)
    {manager, renderer, session}
  end

  def run_session_command(manager, input)
    Enkaidu::Slash::SessionCommand.new.handle(manager, CommandParser.new(input))
  end

  def missing_dir_path : String
    "tmp/enkaidu_exc_cmd_spec_missing_dir_#{UUID.random}/session.jsonl"
  end

  it "swallows a handler exception into a warning containing the exception message" do
    with_ollama_envs do
      manager, renderer, _session = build_exc_manager

      warnings_before = renderer.warnings.size
      path = missing_dir_path
      # The parent directory does not exist, so File.open(path, "w") raises.
      run_session_command(manager, "/session save #{path}")

      new_warnings = non_skill_scan_warnings(renderer.warnings[warnings_before..])
      expect(new_warnings.size).to eq(1)
      # IO::Error message for a missing parent directory; assert the stable parts.
      expect(new_warnings.first).to contain("No such file or directory")
      expect(new_warnings.first).to contain(path)
      expect(renderer.errors).to be_empty
    end
  end

  it "passes the HELP text as the help argument of the warning" do
    with_ollama_envs do
      renderer = ExcCmdSpecHelpRenderer.new
      manager, _renderer, _session = build_exc_manager(renderer)

      run_session_command(manager, "/session save #{missing_dir_path}")

      new_warnings = non_skill_scan_warnings(renderer.warnings)
      expect(new_warnings.size).to eq(1)
      expect(renderer.help_messages).to eq([Enkaidu::Slash::SessionCommand::HELP])
    end
  end

  it "leaves responses empty because the exception happens before any respond_with" do
    with_ollama_envs do
      manager, renderer, _session = build_exc_manager

      responses_before = renderer.responses.size
      run_session_command(manager, "/session save #{missing_dir_path}")

      # handle_session_save opens the file before responding, so nothing is rendered.
      expect(renderer.responses[responses_before..]).to be_empty
      # The stack/session are untouched: still exactly one stack named "prime".
      names = [] of String
      manager.each { |name, _stack| names << name }
      expect(names).to eq(["prime"])
      expect(manager.current.name).to eq("prime")
    end
  end

  it "does not crash and keeps handling later commands" do
    with_ollama_envs do
      manager, renderer, _session = build_exc_manager

      run_session_command(manager, "/session save #{missing_dir_path}")

      # A subsequent valid command still works after the swallowed exception.
      run_session_command(manager, "/session id")
      expect(renderer.responses.last).to eq(manager.current.session.id)
    end
  end
end
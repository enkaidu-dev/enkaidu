require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 51: `SessionManager#goto_session_stack(name)` switches
# `current` to the named stack; the `/session goto <NAME>` slash handler
# reports unknown stacks via an info line and switches for known ones.
#
# Source facts (src/enkaidu/session_manager.cr, src/enkaidu/slash/session.cr):
# - `goto_session_stack` is a bare `@stacks[name]` lookup, so an unknown name
#   raises `KeyError` and leaves `current` untouched.
# - `handle_stack_goto` has three outcomes: same name as current -> info
#   "No change to session stack: <name>"; known different name -> switches
#   current and calls `session_stack_changed` (a no-op on the test renderer);
#   unknown name -> info "Unknown session stack: <name>" without switching.
#
# No live LLM calls: everything runs inside `with_ollama_envs`. Session
# construction emits a "Using model ..." info line, so renderer messages are
# filtered or matched by substring rather than asserting emptiness.

Spectator.describe "Enkaidu::SessionManager#goto_session_stack" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a plain test session with no config side effects.
  def build_goto_manager
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  describe "direct goto_session_stack" do
    it "keeps `current` on prime when already there" do
      with_ollama_envs do
        _renderer, _options, _session, manager = build_goto_manager
        prime_stack = manager.current

        manager.goto_session_stack("prime")

        expect(manager.current).to be(prime_stack)
        expect(manager.current.name).to eq("prime")
      end
    end

    it "switches `current` to another registered stack" do
      with_ollama_envs do
        _renderer, _options, _session, manager = build_goto_manager
        prime_stack = manager.current

        manager.new_session_stack("second", nil) { |_new_session| }
        second_stack = manager.current
        expect(manager.current.name).to eq("second")

        manager.goto_session_stack("prime")
        expect(manager.current).to be(prime_stack)

        manager.goto_session_stack("second")
        expect(manager.current).to be(second_stack)
        expect(manager.current.name).to eq("second")
      end
    end

    it "raises KeyError for an unknown name and leaves `current` untouched" do
      with_ollama_envs do
        _renderer, _options, _session, manager = build_goto_manager
        manager.new_session_stack("second", nil) { |_new_session| }
        second_stack = manager.current

        expect do
          manager.goto_session_stack("no-such-stack")
        end.to raise_error(KeyError)

        # `current` still points at the previously selected stack.
        expect(manager.current).to be(second_stack)
        expect(manager.current.name).to eq("second")
      end
    end
  end

  describe "/session goto slash handler" do
    let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

    it "reports an unknown stack via an info line without switching" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_goto_manager
        manager.new_session_stack("second", nil) { |_new_session| }
        # `new_session_stack` switches to the new stack, so "second" is current.
        expect(manager.current.name).to eq("second")

        info_before = renderer.info_messages.size
        slash_command.handle(manager, CommandParser.new("/session goto no-such-stack"))
        reported = renderer.info_messages[info_before..]

        expect(reported).to eq(["Unknown session stack: no-such-stack"])
        # `current` did not move; it is still the "second" stack.
        expect(manager.current.name).to eq("second")
        expect(manager.has_session_stack?("no-such-stack")).to be_false
        expect(renderer.warnings).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "switches current to a known stack and reports nothing unusual" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_goto_manager
        prime_stack = manager.current
        manager.new_session_stack("second", nil) { |_new_session| }
        expect(manager.current.name).to eq("second")

        info_before = renderer.info_messages.size
        warnings_before = renderer.warnings.size
        slash_command.handle(manager, CommandParser.new("/session goto prime"))
        new_info = renderer.info_messages[info_before..]
        new_warnings = renderer.warnings[warnings_before..]

        # The switch callback (`session_stack_changed`) is a no-op on the test
        # renderer, so no messages are expected beyond none at all.
        expect(new_info).to be_empty
        expect(new_warnings).to be_empty
        expect(renderer.errors).to be_empty

        expect(manager.current).to be(prime_stack)
        expect(manager.current.name).to eq("prime")
      end
    end

    it "reports 'No change' when going to the already-current stack" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_goto_manager
        prime_stack = manager.current

        info_before = renderer.info_messages.size
        slash_command.handle(manager, CommandParser.new("/session goto prime"))
        reported = renderer.info_messages[info_before..]

        expect(reported).to eq(["No change to session stack: prime"])
        expect(manager.current).to be(prime_stack)
        expect(renderer.warnings).to be_empty
        expect(renderer.errors).to be_empty
      end
    end
  end
end
require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 62: `/session goto NAME` slash routing through
# `Enkaidu::Slash::SessionCommand#handle`.
#
# Focus (relative to session_manager_goto_spec.cr, which covers the
# SessionManager-level goto plus the basic slash outcomes):
# - End-to-end routing: `/session goto <NAME>` dispatches through
#   `handle` -> `handle_one_string_commands` -> `handle_stack_goto`.
# - The `session_stack_changed(name)` renderer callback, which the shared
#   test renderer leaves as a no-op, is recorded here via a spec-local
#   renderer subclass.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_stack_goto`):
# - unknown name -> info "Unknown session stack: <name>", no switch, and NO
#   `session_stack_changed` callback.
# - known different name -> switch plus `session_stack_changed(name)`;
#   no info/warning lines beyond environment noise.
# - name == current -> info "No change to session stack: <name>" AND
#   `session_stack_changed(name)` (both fire on the no-change path).
#
# No live LLM calls: everything runs inside `with_ollama_envs`. Session
# construction emits a "Using model ..." info line, so new messages are
# sliced from a captured index rather than asserted as absolute positions.

# Records `session_stack_changed` callbacks the shared renderer drops.
class EnkaiduGotoSlashTestRenderer < EnkaiduWiretapTestRenderer
  getter goto_cmd_spec_changed_stacks = [] of String

  def session_stack_changed(name) : Nil
    @goto_cmd_spec_changed_stacks << name.to_s
  end
end

Spectator.describe "Enkaidu::Slash::SessionCommand /session goto" do
  include EnkaiduSessionWiretapHelpers

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  # Builds a manager over a recording renderer; returns renderer and manager.
  def build_goto_routing_manager
    renderer = EnkaiduGotoSlashTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, Enkaidu::SessionManager.new(session)}
  end

  it "warns nothing and switches with a session_stack_changed callback for a known stack" do
    with_ollama_envs do
      renderer, manager = build_goto_routing_manager
      prime_stack = manager.current
      manager.new_session_stack("second", nil) { |_new_session| }
      expect(manager.current.name).to eq("second")

      info_before = renderer.info_messages.size
      warnings_before = renderer.warnings.size
      changed_before = renderer.goto_cmd_spec_changed_stacks.size

      slash_command.handle(manager, CommandParser.new("/session goto prime"))

      expect(renderer.info_messages[info_before..]).to be_empty
      expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
      expect(renderer.errors).to be_empty

      # The observable signal for a successful switch.
      expect(renderer.goto_cmd_spec_changed_stacks[changed_before..]).to eq(["prime"])
      expect(manager.current).to be(prime_stack)
    end
  end

  it "reports 'Unknown session stack' without switching or firing the changed callback" do
    with_ollama_envs do
      renderer, manager = build_goto_routing_manager
      manager.new_session_stack("second", nil) { |_new_session| }
      second_stack = manager.current

      info_before = renderer.info_messages.size
      changed_before = renderer.goto_cmd_spec_changed_stacks.size

      slash_command.handle(manager, CommandParser.new("/session goto no-such-stack"))

      expect(renderer.info_messages[info_before..]).to eq(["Unknown session stack: no-such-stack"])
      expect(renderer.errors).to be_empty
      # Unknown stacks are reported via info only; no changed callback.
      expect(renderer.goto_cmd_spec_changed_stacks[changed_before..]).to be_empty
      expect(manager.current).to be(second_stack)
    end
  end

  it "reports info AND fires session_stack_changed when already on the named stack" do
    with_ollama_envs do
      renderer, manager = build_goto_routing_manager
      prime_stack = manager.current

      info_before = renderer.info_messages.size
      changed_before = renderer.goto_cmd_spec_changed_stacks.size

      slash_command.handle(manager, CommandParser.new("/session goto prime"))

      expect(renderer.info_messages[info_before..]).to eq(["No change to session stack: prime"])
      expect(renderer.warnings).to be_empty
      expect(renderer.errors).to be_empty
      # Both the info line and the changed callback fire on the no-change path.
      expect(renderer.goto_cmd_spec_changed_stacks[changed_before..]).to eq(["prime"])
      expect(manager.current).to be(prime_stack)
    end
  end
end
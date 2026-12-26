require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 61: Slash `/session new NAME [model=...]` -- creates a
# named session stack and reports; duplicate names error out.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_stack_new`):
# - Routed via `handle_compound_commands` (`expect?(NAME, "new", String,
#   model: String?)`).
# - Duplicate name -> `renderer.error_with("Another session exist with that
#   name: #{name}")` (grammar typo "exist" -- asserted as-is).
# - Otherwise `session_manager.new_session_stack(name, model_name)` which
#   creates the stack, yields it (`renderer.session_stack_new(name)` inside),
#   and switches to it (`goto_session_stack`). NO `respond_with` on success.
# - `model=` handling lives in `Session#initialize`: with the empty test
#   config, `find_llm_and_model_by?` never matches, so ANY model name emits
#   "Unknown model 'NAME`; using default from config." (mismatched quotes --
#   typo asserted as-is) and falls back to the default connection.
# - New session construction emits a "Using model ..." info line; info
#   messages are filtered/ignored, warnings filtered with
#   `non_skill_scan_warnings` where unrelated.
#
# No live LLM calls: everything runs inside `with_ollama_envs`.

# Renderer that captures `session_stack_new` notifications so the success
# path can be asserted even though it emits no `respond_with`.
class SessionNewSpecRenderer < EnkaiduWiretapTestRenderer
  getter new_spec_stack_names = [] of String

  def session_stack_new(name) : Nil
    @new_spec_stack_names << name.to_s
  end
end

Spectator.describe "Slash /session new" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a stack-creation-capturing test session with no
  # config side effects.
  def build_new_manager
    renderer = SessionNewSpecRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  it "creates a named stack, switches to it, and reports via session_stack_new" do
    with_ollama_envs do
      renderer, _options, _session, manager = build_new_manager
      expect(manager.current.name).to eq("prime")
      expect(manager.has_session_stack?("foo")).to be_false

      slash_command.handle(manager, CommandParser.new("/session new foo"))

      expect(manager.has_session_stack?("foo")).to be_true
      # new_session_stack ends with goto_session_stack: current is the new stack.
      expect(manager.current.name).to eq("foo")
      # Success path reports only through session_stack_new -- no respond_with.
      expect(renderer.new_spec_stack_names).to eq(["foo"])
      expect(renderer.responses).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "handles an optional model= argument (unknown model warns and falls back)" do
    with_ollama_envs do
      renderer, _options, _session, manager = build_new_manager

      warnings_before = renderer.warnings.size
      slash_command.handle(manager, CommandParser.new("/session new bar model=mymodel"))

      # The empty test config never resolves "mymodel", so Session#initialize
      # warns with mismatched quotes (typo asserted exactly as emitted) and
      # falls back to the default config connection.
      new_warnings = non_skill_scan_warnings(renderer.warnings[warnings_before..])
      expect(new_warnings).to eq(["Unknown model 'mymodel`; using default from config."])

      # The stack is still created and current regardless of the fallback.
      expect(manager.has_session_stack?("bar")).to be_true
      expect(manager.current.name).to eq("bar")
      expect(renderer.new_spec_stack_names).to eq(["bar"])
      expect(renderer.responses).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "errors on a duplicate stack name without creating or switching" do
    with_ollama_envs do
      renderer, _options, _session, manager = build_new_manager
      manager.new_session_stack("dup", nil) { |_new_session| }
      expect(manager.current.name).to eq("dup")

      # Reset captures from the direct (non-slash) creation above.
      renderer.new_spec_stack_names.clear
      renderer.errors.clear

      warnings_before = renderer.warnings.size
      slash_command.handle(manager, CommandParser.new("/session new dup"))

      # Grammar typo "exist" asserted exactly as emitted.
      expect(renderer.errors).to eq(["Another session exist with that name: dup"])
      expect(renderer.new_spec_stack_names).to be_empty
      expect(renderer.responses).to be_empty
      # Current stack is untouched and no new stack appeared.
      expect(manager.current.name).to eq("dup")
      expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
    end
  end
end
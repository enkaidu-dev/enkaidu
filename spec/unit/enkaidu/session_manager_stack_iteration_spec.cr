require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 52: `has_session_stack?` and iteration -- `each` yields all
# stacks. `each` yields (name, stack) pairs over the internal `@stacks` hash,
# which has no public getter, so iteration is the only way to observe it.
#
# No live LLM calls: everything runs inside `with_ollama_envs`.

Spectator.describe "Enkaidu::SessionManager#has_session_stack? and #each" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a plain test session with no config side effects.
  def build_iteration_manager : {Enkaidu::Session, Enkaidu::SessionManager, EnkaiduWiretapTestRenderer}
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {session, Enkaidu::SessionManager.new(session), renderer}
  end

  # Collects everything `each` yields as (name, stack) pairs.
  def collect(manager) : Array({String, Enkaidu::SessionStack})
    pairs = [] of {String, Enkaidu::SessionStack}
    manager.each { |name, stack| pairs << {name, stack} }
    pairs
  end

  describe "has_session_stack?" do
    it "is true for the prime stack and false for an unknown name" do
      with_ollama_envs do
        _session, manager, _renderer = build_iteration_manager

        expect(manager.has_session_stack?("prime")).to be_true
        expect(manager.has_session_stack?("no-such-stack")).to be_false
      end
    end

    it "is false for an empty-string name" do
      with_ollama_envs do
        _session, manager, _renderer = build_iteration_manager

        expect(manager.has_session_stack?("")).to be_false
      end
    end
  end

  describe "#each" do
    it "yields (name, stack) pairs starting with just prime" do
      with_ollama_envs do
        session, manager, _renderer = build_iteration_manager

        pairs = collect(manager)
        expect(pairs.size).to eq(1)

        name, stack = pairs.first
        expect(name).to eq("prime")
        expect(stack).to be_a(Enkaidu::SessionStack)
        expect(stack).to be(manager.current)
        expect(stack.name).to eq("prime")
        expect(stack.session).to be(session)
      end
    end

    it "yields every registered stack, including stacks added later" do
      with_ollama_envs do
        _session, manager, _renderer = build_iteration_manager

        prime_stack = manager.current

        manager.new_session_stack("second", nil) { |_new_session| }
        second_stack = manager.current

        manager.new_session_stack("third", nil) { |_new_session| }
        third_stack = manager.current

        pairs = collect(manager)
        expect(pairs.size).to eq(3)
        expect(pairs.map(&.[0])).to eq(["prime", "second", "third"])

        pairs.each do |name, stack|
          expect(stack).to be_a(Enkaidu::SessionStack)
          expect(stack.name).to eq(name)
          expect(manager.has_session_stack?(name)).to be_true
        end

        # Identity: what `each` yields matches `current` and prior lookups.
        yielded = pairs.to_h { |(name, stack)| {name, stack} }
        expect(yielded["prime"]).to be(prime_stack)
        expect(yielded["second"]).to be(second_stack)
        expect(yielded["third"]).to be(third_stack)
        expect(yielded["third"]).to be(manager.current)
        expect(yielded["prime"].session).to_not be(yielded["second"].session)
      end
    end
  end
end
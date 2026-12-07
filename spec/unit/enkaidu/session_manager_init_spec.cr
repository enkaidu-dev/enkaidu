require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 46: `SessionManager` initialization -- creates the `prime`
# stack, `current` points to it, and `global_state` is an in-memory store.
#
# Later tasks (47-53) cover reset_session_stack, new_session_stack, goto,
# iteration, and ask_forked_session in their own spec files.
Spectator.describe "Enkaidu::SessionManager initialization" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a plain test session with no config side effects.
  def build_manager : {Enkaidu::Session, Enkaidu::SessionManager, EnkaiduWiretapTestRenderer}
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {session, Enkaidu::SessionManager.new(session), renderer}
  end

  it "creates a single stack named 'prime'" do
    with_ollama_envs do
      session, manager, _renderer = build_manager

      expect(manager.current).to be_a(Enkaidu::SessionStack)
      expect(manager.current.name).to eq("prime")
      expect(manager.has_session_stack?("prime")).to be_true

      names = [] of String
      manager.each { |name, _stack| names << name }
      expect(names).to eq(["prime"])
    end
  end

  it "points `current` at the prime stack holding the given session" do
    with_ollama_envs do
      session, manager, _renderer = build_manager

      stack = manager.current
      expect(stack.session).to be(session)
      expect(stack.depth).to eq(1)
      # `Session#interrupt_handler` is protected, so only assert the stack's own
      # handler type here; identity with the session's handler is not observable.
      expect(stack.interrupt_handler).to be_a(Enkaidu::InterruptHandler)
      expect(stack).to be(manager.current)
    end
  end

  it "registers the prime stack under its own name" do
    with_ollama_envs do
      _session, manager, _renderer = build_manager

      manager.each do |name, stack|
        expect(name).to eq("prime")
        expect(stack).to be(manager.current)
      end
    end
  end

  it "exposes global_state as an empty in-memory key/value store" do
    with_ollama_envs do
      _session, manager, _renderer = build_manager

      expect(manager.global_state).to be_a(KeyValueStore::InMemory)
      expect(manager.global_state.namespaces).to be_empty
      expect(manager.global_state.revision("anything")).to eq(0_i64)
      expect(manager.global_state.get?("anything", "missing")).to be_nil
    end
  end

  it "gives each manager its own in-memory global_state" do
    with_ollama_envs do
      _session, manager, _renderer = build_manager
      _session2, other_manager, _renderer = build_manager

      manager.global_state.set("ns", "key", "value")

      expect(manager.global_state.get?("ns", "key")).to eq("value")
      expect(other_manager.global_state.get?("ns", "key")).to be_nil
      expect(other_manager.global_state.namespaces).to be_empty
      expect(manager.global_state).to_not be(other_manager.global_state)
    end
  end
end
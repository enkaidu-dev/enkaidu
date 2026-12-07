require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 50: `SessionManager#new_session_stack(name, model_name)` --
# raises `ArgumentError` when the name is already taken; otherwise builds a
# session from the current session's renderer/opts, deploys injected tools,
# registers a fresh depth-1 stack under the given name, yields the new
# session, switches `current` to the new stack, and finally runs `auto_load`
# (quiet with an empty config).
#
# Note the ordering in the source: the block is yielded *before* the switch
# and `auto_load`, so `current` is still the previous stack inside the block.
#
# No live LLM calls: everything runs inside `with_ollama_envs` with an
# empty test config.

# Expose the protected `chat` members the specs need. Reopening `Session`
# spec-only is how protected members stay reachable from these examples.
class Enkaidu::Session
  def spec_new_stack_find_tool(name : String) : LLM::Function?
    chat.find_tool?(name)
  end

  def spec_new_stack_opts : Enkaidu::SessionOptions
    opts
  end
end

Spectator.describe "Enkaidu::SessionManager#new_session_stack" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a plain test session with no config side effects.
  def build_new_stack_manager
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  # A real, cheap injected tool: a `BuiltInFunction` subclass constructed
  # from the test renderer.
  def injected_tool(renderer) : LLM::LocalFunction
    Tools::DateAndTime::GetCurrentDatetimeTool.new(renderer)
  end

  describe "for a fresh name" do
    it "creates and registers a new depth-1 stack alongside prime" do
      with_ollama_envs do
        _renderer, _options, prime_session, manager = build_new_stack_manager

        yielded = nil : Enkaidu::Session?
        manager.new_session_stack("second", nil) { |new_session| yielded = new_session }

        expect(manager.has_session_stack?("second")).to be_true

        # `@stacks` has no public getter; iterate to collect names/stacks.
        stacks = {} of String => Enkaidu::SessionStack
        manager.each { |name, stack| stacks[name] = stack }
        expect(stacks.keys).to eq(["prime", "second"])

        stack = stacks["second"]
        expect(stack.name).to eq("second")
        expect(stack.depth).to eq(1)
        expect(stack.session).to be(yielded.as(Enkaidu::Session))
        expect(stack.session).to_not be(prime_session)
      end
    end

    it "builds the new session from the current session's renderer and options" do
      with_ollama_envs do
        renderer, options, _prime_session, manager = build_new_stack_manager

        yielded = nil : Enkaidu::Session?
        manager.new_session_stack("second", nil) { |new_session| yielded = new_session }

        new_session = yielded.as(Enkaidu::Session)
        expect(new_session).to be_a(Enkaidu::Session)
        expect(new_session.renderer).to be(renderer)
        expect(new_session.spec_new_stack_opts).to be(options)
        expect(new_session.unique_model_name).to be_nil
      end
    end

    it "deploys injected tools into the new session" do
      with_ollama_envs do
        renderer, _options, _prime_session, manager = build_new_stack_manager

        tool = injected_tool(renderer)
        manager.inject_function(tool)
        expect(manager.has_session_stack?("second")).to be_false

        found = nil : LLM::Function?
        manager.new_session_stack("second", nil) do |new_session|
          found = new_session.spec_new_stack_find_tool("date")
        end

        # The injected tool is installed on the session that is yielded,
        # and it stays installed on the registered stack.
        expect(found).to be(tool)
        stacks = {} of String => Enkaidu::SessionStack
        manager.each { |name, stack| stacks[name] = stack }
        expect(stacks["second"].session.spec_new_stack_find_tool("date")).to be(tool)
      end
    end

    it "yields the newly created session to the block" do
      with_ollama_envs do
        _renderer, _options, prime_session, manager = build_new_stack_manager
        prime_stack = manager.current

        yielded = [] of Enkaidu::Session
        manager.new_session_stack("second", nil) { |new_session| yielded << new_session }

        new_session = yielded.first
        expect(yielded.size).to eq(1)
        expect(new_session).to_not be(prime_session)

        stacks = {} of String => Enkaidu::SessionStack
        manager.each { |name, stack| stacks[name] = stack }
        expect(stacks["second"].session).to be(new_session)
        expect(prime_stack.session).to be(prime_session)
      end
    end

    it "switches `current` to the new stack after the block is yielded" do
      with_ollama_envs do
        _renderer, _options, _prime_session, manager = build_new_stack_manager
        prime_stack = manager.current
        expect(prime_stack.name).to eq("prime")

        current_inside_block = [] of String
        manager.new_session_stack("second", nil) { |_new_session| current_inside_block << manager.current.name }

        # `goto_session_stack` runs after `yield`, so the block still sees prime.
        expect(current_inside_block).to eq(["prime"])

        stacks = {} of String => Enkaidu::SessionStack
        manager.each { |name, stack| stacks[name] = stack }

        expect(manager.current).to be(stacks["second"])
        expect(manager.current).to_not be(prime_stack)
        expect(manager.current.name).to eq("second")
        expect(manager.current.depth).to eq(1)
      end
    end

    it "runs auto_load, which stays quiet when the config is empty" do
      with_ollama_envs do
        renderer, _options, _prime_session, manager = build_new_stack_manager

        info_before = renderer.info_messages.size
        warnings_before = renderer.warnings.size

        manager.new_session_stack("second", nil) { |_new_session| }

        new_info = renderer.info_messages[info_before..]
        new_warnings = renderer.warnings[warnings_before..]

        # Building the session announces the model; with an empty test config
        # `auto_load` has nothing to load, so nothing else should surface.
        expect(new_info.reject(&.starts_with?("Using model"))).to be_empty
        expect(new_warnings).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "warns and falls back to the config default for an unknown model name" do
      with_ollama_envs do
        renderer, _options, _prime_session, manager = build_new_stack_manager

        yielded = nil : Enkaidu::Session?
        manager.new_session_stack("second", "no/such_model") { |new_session| yielded = new_session }

        new_session = yielded.as(Enkaidu::Session)
        expect(new_session.unique_model_name).to eq("no/such_model")
        expect(renderer.warnings.any?(&.includes?("Unknown model"))).to be_true
      end
    end
  end

  describe "for an already-registered name" do
    it "raises ArgumentError and leaves all state untouched" do
      with_ollama_envs do
        renderer, _options, prime_session, manager = build_new_stack_manager
        prime_stack = manager.current

        # A fresh stack already occupies this name.
        manager.new_session_stack("second", nil) { |_new_session| }
        second_stack = manager.current

        names = [] of String
        manager.each { |name, _stack| names << name }
        expect(names).to eq(["prime", "second"])

        yielded = [] of Enkaidu::Session
        expect do
          manager.new_session_stack("prime", nil) { |new_session| yielded << new_session }
        end.to raise_error(ArgumentError)

        # No session was built, nothing was yielded, and `current` did not move.
        expect(yielded).to be_empty
        expect(manager.current).to be(second_stack)
        expect(manager.current.session).to_not be(prime_session)

        stacks = {} of String => Enkaidu::SessionStack
        manager.each { |name, stack| stacks[name] = stack }
        expect(stacks.keys).to eq(["prime", "second"])
        expect(stacks["prime"]).to be(prime_stack)
        expect(stacks["prime"].depth).to eq(1)
        expect(renderer.errors).to be_empty
      end
    end
  end
end
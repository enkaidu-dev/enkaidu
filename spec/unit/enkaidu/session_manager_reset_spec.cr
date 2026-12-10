require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 48: `reset_session_stack(name)` for an existing stack --
# builds a replacement session with the same options/model, calls
# `renderer.session_reset`, deploys injected tools, replaces the stack,
# updates `current` when the replaced stack is current, calls `auto_load`
# (no renderer output when config is empty), yields the new session, and
# raises `ArgumentError` for an unknown name.
#
# Checklist task 49 (reset with `load_session_io`) will append a second
# describe block to this file; keep task-48 examples grouped below and
# reuse `build_reset_manager`.
#
# No live LLM calls: everything runs inside `with_ollama_envs` with an
# empty test config.

# Renderer that records `session_reset` invocations while preserving the
# wiretap renderer's message capture.
class ResetSessionStackSpecRenderer < EnkaiduWiretapTestRenderer
  getter session_reset_calls = [] of Tuple(Enkaidu::Session, Enkaidu::Session)

  def session_reset(old_session : Enkaidu::Session, new_session : Enkaidu::Session) : Nil
    @session_reset_calls << {old_session, new_session}
    super
  end
end

# The replacement session is built inside `SessionManager` as a plain
# `Enkaidu::Session`, so a spec-local subclass cannot reach it. Expose the
# protected members the specs need through a spec-local reopening instead.
class Enkaidu::Session
  def spec_find_tool(name : String) : LLM::Function?
    chat.find_tool?(name)
  end

  def spec_opts : Enkaidu::SessionOptions
    opts
  end
end

Spectator.describe "Enkaidu::SessionManager#reset_session_stack" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a plain test session with no config side effects.
  def build_reset_manager
    renderer = ResetSessionStackSpecRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  def datetime_tool(renderer) : Tools::DateAndTime::GetCurrentDatetimeTool
    Tools::DateAndTime::GetCurrentDatetimeTool.new(renderer)
  end

  describe "with an existing stack" do
    it "builds a replacement session with the same renderer, options, and model, then yields it" do
      with_ollama_envs do
        renderer, options, old_session, manager = build_reset_manager

        yielded = nil : Enkaidu::Session?
        manager.reset_session_stack("prime") do |new_session|
          yielded = new_session
        end

        new_session = yielded.as(Enkaidu::Session)
        expect(new_session).to_not be(old_session)
        expect(new_session.renderer).to be(renderer)
        expect(new_session.spec_opts).to be(options)
        expect(new_session.spec_opts).to be(old_session.spec_opts)
        expect(new_session.unique_model_name).to eq(old_session.unique_model_name)
      end
    end

    it "calls renderer.session_reset with the old and new sessions" do
      with_ollama_envs do
        renderer, _options, old_session, manager = build_reset_manager

        yielded = nil : Enkaidu::Session?
        manager.reset_session_stack("prime") { |new_session| yielded = new_session }

        calls = renderer.session_reset_calls
        expect(calls.size).to eq(1)
        old, new = calls.first
        expect(old).to be(old_session)
        expect(new).to be(yielded.as(Enkaidu::Session))
      end
    end

    it "deploys injected tools into the replacement session" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_reset_manager

        tool = datetime_tool(renderer)
        manager.inject_function(tool)

        found = nil : LLM::Function?
        manager.reset_session_stack("prime") do |new_session|
          found = new_session.spec_find_tool("date")
        end

        expect(found).to be(tool)
      end
    end

    it "replaces the stack under the same name with a fresh single-session stack" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_reset_manager
        old_stack = manager.current

        yielded = nil : Enkaidu::Session?
        manager.reset_session_stack("prime") { |new_session| yielded = new_session }

        # `@stacks` has no public getter; iterate instead.
        stacks = {} of String => Enkaidu::SessionStack
        manager.each { |name, stack| stacks[name] = stack }
        expect(stacks.keys).to eq(["prime"])

        stack = stacks["prime"]
        expect(stack).to_not be(old_stack)
        expect(stack.session).to be(yielded.as(Enkaidu::Session))
        expect(stack.depth).to eq(1)
      end
    end

    it "updates `current` when the replaced stack is the current one" do
      with_ollama_envs do
        _renderer, _options, _session, manager = build_reset_manager
        old_stack = manager.current
        expect(manager.current.name).to eq("prime")

        yielded = nil : Enkaidu::Session?
        manager.reset_session_stack("prime") { |new_session| yielded = new_session }

        expect(manager.current).to_not be(old_stack)
        expect(manager.current.name).to eq("prime")
        expect(manager.current.session).to be(yielded.as(Enkaidu::Session))
      end
    end

    it "leaves `current` untouched when a non-current stack is replaced" do
      with_ollama_envs do
        _renderer, _options, _session, manager = build_reset_manager

        # Switch current to a second stack, then reset the non-current "prime".
        manager.new_session_stack("second", nil) { |_s| }
        second_stack = manager.current
        expect(second_stack.name).to eq("second")

        manager.reset_session_stack("prime") { |_new_session| }

        prime_stack = nil : Enkaidu::SessionStack?
        manager.each do |name, stack|
          prime_stack = stack if name == "prime"
        end

        expect(manager.current).to be(second_stack)
        expect(manager.current).to_not be(prime_stack.as(Enkaidu::SessionStack))
      end
    end

    it "calls auto_load, which emits nothing to the renderer when the config is empty" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_reset_manager

        info_before = renderer.info_messages.size
        warnings_before = renderer.warnings.size
        errors_before = renderer.errors.size

        manager.reset_session_stack("prime") { |_new_session| }

        new_info = renderer.info_messages[info_before..]
        new_warnings = renderer.warnings[warnings_before..]

        # Building the replacement session announces the model, but the empty
        # test config gives `auto_load` nothing to load: no auto-load messages
        # and no warnings or errors should surface.
        expect(new_info.reject(&.starts_with?("Using model"))).to be_empty
        expect(new_warnings).to be_empty
        expect(renderer.errors.size).to eq(errors_before)
      end
    end

    it "raises ArgumentError and leaves state untouched for an unknown stack name" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_reset_manager
        old_stack = manager.current

        expect do
          manager.reset_session_stack("nope") { |_new_session| }
        end.to raise_error(ArgumentError)

        expect(renderer.session_reset_calls).to be_empty
        expect(manager.current).to be(old_stack)
        expect(manager.current.session).to be(_session)
        names = [] of String
        manager.each { |name, _stack| names << name }
        expect(names).to eq(["prime"])
      end
    end
  end
end

# ---------------------------------------------------------------------------
# Checklist task 49: `reset_session_stack(name)` with `load_session_io` --
# the replacement session is constructed with the saved-session IO, so
# `Session#import_loaded_session` runs during initialization and `auto_load`
# is skipped (guarded by `unless load_session_io`). These examples verify the
# import through the replacement session's chat history and installed tools
# rather than by spying on `auto_load` (which is a no-op with the empty test
# config anyway). Task-48 examples above are untouched; helpers are
# re-declared locally in the new describe block.

# Exposes `chat` so a base session can be seeded with history before saving.
class ResetImportProbeSession < EnkaiduWiretapTestSession
  def chat : LLM::Chat
    @chat
  end
end

# Reach the protected history size on the legacy chat implementation.
abstract class LLM::Context::Legacy::Chat
  def spec_history_size : Int32
    @history.size
  end
end

# Reach the replacement session's history size through `Session`.
class Enkaidu::Session
  def spec_history_size : Int32
    chat.spec_history_size
  end
end

Spectator.describe "Enkaidu::SessionManager#reset_session_stack with load_session_io" do
  include EnkaiduSessionWiretapHelpers

  # Same shape as the task-48 helper; re-declared here so the new describe
  # block stays self-contained without touching the block above.
  def build_reset_manager
    renderer = ResetSessionStackSpecRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  # Builds a saved-session IO in the 4-line JSONL format by constructing a
  # base session, optionally seeding history and toolsets, and saving it.
  def saved_session_io(loaded_toolset : String? = nil, messages = [] of String)
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    base = ResetImportProbeSession.new(renderer, options)
    messages.each do |text|
      base.chat.append_message(LLM::Message::MultiContent.new(text))
    end
    base.load_toolset_by(name: loaded_toolset) if loaded_toolset
    io = IO::Memory.new
    base.save_session(io)
    io.rewind
    io
  end

  describe "with a saved session" do
    it "imports the saved session's chat history into the replacement session" do
      with_ollama_envs do
        _renderer, _options, _session, manager = build_reset_manager
        io = saved_session_io(messages: ["hello world from saved session"])

        yielded = nil : Enkaidu::Session?
        manager.reset_session_stack("prime", load_session_io: io) do |new_session|
          yielded = new_session
        end

        new_session = yielded.as(Enkaidu::Session)
        expect(new_session.spec_history_size).to eq(1)

        # Round-trip the imported history back out to confirm its contents.
        roundtrip = IO::Memory.new
        new_session.save_session(roundtrip)
        roundtrip.rewind
        lines = roundtrip.each_line.to_a
        history = JSON.parse(lines[3])
        messages_json = history["messages"].as(JSON::Any)
        expect(messages_json.size).to eq(1)
        expect(messages_json[0]["message"]["content"][0]["text"]).to eq("hello world from saved session")
      end
    end

    it "imports the saved session's loaded toolsets into the replacement session" do
      with_ollama_envs do
        _renderer, _options, _session, manager = build_reset_manager
        io = saved_session_io(loaded_toolset: "DateAndTime")

        yielded = nil : Enkaidu::Session?
        manager.reset_session_stack("prime", load_session_io: io) do |new_session|
          yielded = new_session
        end

        new_session = yielded.as(Enkaidu::Session)
        expect(new_session.spec_find_tool("date")).to_not be_nil
      end
    end

    it "still renders session_reset, replaces the stack, and yields the new session" do
      with_ollama_envs do
        renderer, _options, old_session, manager = build_reset_manager
        old_stack = manager.current
        io = saved_session_io(messages: ["saved turn"])
        info_before = renderer.info_messages.size
        warnings_before = renderer.warnings.size

        yielded = nil : Enkaidu::Session?
        manager.reset_session_stack("prime", load_session_io: io) do |new_session|
          yielded = new_session
        end

        new_session = yielded.as(Enkaidu::Session)

        calls = renderer.session_reset_calls
        expect(calls.size).to eq(1)
        old, reset_new = calls.first
        expect(old).to be(old_session)
        expect(reset_new).to be(new_session)

        stacks = {} of String => Enkaidu::SessionStack
        manager.each { |name, stack| stacks[name] = stack }
        expect(stacks.keys).to eq(["prime"])
        expect(stacks["prime"]).to_not be(old_stack)
        expect(stacks["prime"].session).to be(new_session)
        expect(manager.current).to be(stacks["prime"])

        # Building the session announces the model; skipping `auto_load`
        # means nothing else surfaces from the reset.
        expect(renderer.info_messages[info_before..].reject(&.starts_with?("Using model"))).to be_empty
        expect(renderer.warnings[warnings_before..]).to be_empty
      end
    end
  end
end
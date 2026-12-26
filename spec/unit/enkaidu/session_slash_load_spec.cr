require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 64: Slash `/session load PATH [tail=N]` -- resets the
# current stack from a previously saved JSONL file and optionally tails
# the N most recent events.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_session_load`):
# - Responds with "Loading previously saved session: <path>" first.
# - Parses `tail=` as an integer, defaulting to -1 when absent.
# - Delegates to `SessionManager#reset_session_stack(name, file)` and
#   yields the new session, calling `tail_session_events(tail_n)` on it.
# - Any internal exception (e.g. a missing file) is swallowed by
#   `handle`'s `rescue` into `warning_with`, so a missing path surfaces
#   as a warning rather than a crash.
#
# No live LLM calls: everything runs inside `with_ollama_envs` with an
# empty test config. Session construction emits a "Using model ..." info
# line; message arrays are sliced from captured indexes rather than
# asserted empty absolutely.

# Renderer capturing the events `tail_session_events` may render while
# preserving the wiretap renderer's message capture.
class LoadCmdSpecRenderer < EnkaiduWiretapTestRenderer
  getter text_blocks = [] of Tuple(String, Bool)
  getter query_texts = [] of String

  def llm_text_block(text, reasoning : Bool) : Nil
    @text_blocks << {text.to_s, reasoning}
  end

  def user_query_text(query, via_query_queue = false) : Nil
    @query_texts << query.to_s
  end
end

# Probe session exposing the (protected) chat so a base session can be
# seeded with history and toolsets before saving.
class LoadCmdSpecProbeSession < EnkaiduWiretapTestSession
  def load_cmd_spec_chat : LLM::Chat
    chat
  end
end

# The replacement session is a plain `Enkaidu::Session`; expose the
# protected members the specs need via spec-only reopening with the
# unique `load_cmd_spec_` prefix.
abstract class LLM::Context::Legacy::Chat
  def load_cmd_spec_history_size : Int32
    @history.size
  end
end

class Enkaidu::Session
  def load_cmd_spec_history_size : Int32
    chat.load_cmd_spec_history_size
  end

  def load_cmd_spec_find_tool(name : String) : LLM::Function?
    chat.find_tool?(name)
  end
end

Spectator.describe "Slash /session load" do
  include EnkaiduSessionWiretapHelpers

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  # Unique tmp file per example; removed even on failure.
  def with_load_path
    path = Path.new("tmp", "session_slash_load_spec_#{UUID.random}.jsonl")
    Dir.mkdir_p(path.dirname)
    begin
      yield path
    ensure
      File.delete?(path.to_s)
    end
  end

  def build_load_manager
    renderer = LoadCmdSpecRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  # Builds and saves a session seeded with the given user message texts
  # (each followed by a plain text response) plus an optional toolset.
  def save_seeded_session(path : Path, messages = [] of String, toolset : String? = nil)
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    base = LoadCmdSpecProbeSession.new(renderer, options)
    messages.each do |text|
      base.load_cmd_spec_chat.append_message(LLM::Message::MultiContent.new(text))
      base.load_cmd_spec_chat.append_message(LLM::Message::Response.new("reply to: #{text}", nil))
    end
    base.load_toolset_by(name: toolset) if toolset
    File.open(path.to_s, "w") { |file| base.save_session(file) }
  end

  describe "with a previously saved session file" do
    it "resets the current stack from the file, restoring history and toolsets" do
      with_ollama_envs do
        with_load_path do |path|
          save_seeded_session(path, messages: ["first saved turn", "second saved turn"],
            toolset: "DateAndTime")

          renderer, _options, _session, manager = build_load_manager
          old_stack = manager.current
          responses_before = renderer.responses.size
          warnings_before = renderer.warnings.size

          slash_command.handle(manager, CommandParser.new("/session load #{path}"))

          # The load announces the file before resetting.
          new_responses = renderer.responses[responses_before..]
          expect(new_responses.first).to eq("Loading previously saved session: #{path}")

          # The stack under the same name is replaced with a fresh one.
          expect(manager.current.name).to eq("prime")
          expect(manager.current).to_not be(old_stack)
          expect(manager.current.depth).to eq(1)

          # The replacement session imported the saved history and tools.
          new_session = manager.current.session
          expect(new_session.load_cmd_spec_history_size).to eq(4)
          expect(new_session.load_cmd_spec_find_tool("date")).to_not be_nil

          # Round-trip the history out to confirm its contents survived.
          roundtrip = IO::Memory.new
          new_session.save_session(roundtrip)
          roundtrip.rewind
          lines = roundtrip.each_line.to_a
          history = JSON.parse(lines[3])
          messages_json = history["messages"].as(JSON::Any)
          expect(messages_json.size).to eq(4)
          expect(messages_json[0]["message"]["content"][0]["text"]).to eq("first saved turn")
          # The final (assistant) message round-trips its text.
          expect(messages_json[3].to_json).to contain("reply to: second saved turn")

          # No internal failures swallowed into warnings.
          expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
          expect(renderer.errors).to be_empty
        end
      end
    end

    it "renders the full loaded session when no tail is given" do
      with_ollama_envs do
        with_load_path do |path|
          save_seeded_session(path, messages: ["turn one", "turn two"])

          renderer, _options, _session, manager = build_load_manager

          slash_command.handle(manager, CommandParser.new("/session load #{path}"))

          # tail defaults to -1: every user query and text response renders.
          expect(renderer.query_texts).to eq(["turn one", "turn two"])
          expect(renderer.text_blocks).to eq([
            {"reply to: turn one", false},
            {"reply to: turn two", false},
          ])
          expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
          expect(renderer.errors).to be_empty
        end
      end
    end

    it "tails only the N most recent events when tail=N is given" do
      with_ollama_envs do
        with_load_path do |path|
          save_seeded_session(path, messages: ["turn one", "turn two", "turn three"])

          renderer, _options, _session, manager = build_load_manager

          slash_command.handle(manager, CommandParser.new("/session load #{path} tail=1"))

          # tail=1 renders only the last turn (its query and response).
          expect(renderer.query_texts).to eq(["turn three"])
          expect(renderer.text_blocks).to eq([{"reply to: turn three", false}])

          # History is still fully restored regardless of the tail.
          expect(manager.current.session.load_cmd_spec_history_size).to eq(6)
          expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
          expect(renderer.errors).to be_empty
        end
      end
    end
  end

  describe "with a missing file" do
    it "warns with the file error without crashing or replacing the stack" do
      with_ollama_envs do
        with_load_path do |path|
          renderer, _options, _session, manager = build_load_manager
          old_stack = manager.current
          responses_before = renderer.responses.size
          warnings_before = renderer.warnings.size
          errors_before = renderer.errors.size

          slash_command.handle(manager, CommandParser.new("/session load #{path}"))

          # The load response is emitted before the file is opened.
          new_responses = renderer.responses[responses_before..]
          expect(new_responses.first).to eq("Loading previously saved session: #{path}")

          # The missing file surfaces as a warning naming the OS error,
          # not as an unhandled exception.
          new_warnings = non_skill_scan_warnings(renderer.warnings[warnings_before..])
          expect(new_warnings.size).to eq(1)
          expect(new_warnings.first).to contain("No such file or directory")

          # Nothing escalated to an error and the stack is untouched.
          expect(renderer.errors.size).to eq(errors_before)
          expect(manager.current).to be(old_stack)
        end
      end
    end
  end
end
require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 63: Slash `/session save PATH` -- writes the saved session
# format to the given file.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_session_save`):
# - Opens the path with `File.open(path, "w")` and calls
#   `session.save_session(file)`.
# - Then responds with "Session saved to JSONL file: <path>".
# - Any internal exception is swallowed by `handle`'s `rescue` into
#   `warning_with`, so a happy-path run must also show no warnings
#   (filtered with `non_skill_scan_warnings`).
#
# Saved-session format (src/enkaidu/session/lifecycle.cr, `Session#save_session`):
#   line 1: About JSON
#   line 2: {"mcp_servers": [...]} (server names found in config, else warning)
#   line 3: {"toolsets": [...]}
#   line 4: chat JSON (format + messages), then a trailing blank line
#
# No live LLM calls: everything runs inside `with_ollama_envs`. Session
# construction emits a "Using model ..." info line; message arrays are
# sliced from captured indexes rather than asserted empty absolutely.

class SaveCmdSpecProbeSession < EnkaiduWiretapTestSession
  def save_cmd_spec_chat : LLM::Chat
    chat
  end
end

Spectator.describe "Slash /session save" do
  include EnkaiduSessionWiretapHelpers

  # Unique tmp file per example; removed even on failure.
  def with_save_path(&)
    path = Path.new("tmp", "session_slash_save_spec_#{UUID.random}.jsonl")
    Dir.mkdir_p(path.dirname)
    begin
      yield path
    ensure
      File.delete?(path.to_s)
    end
  end

  def build_save_manager
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = SaveCmdSpecProbeSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  it "saves the session to the given path and responds with the confirmation" do
    with_ollama_envs do
      with_save_path do |path|
        renderer, _options, _session, manager = build_save_manager

        responses_before = renderer.responses.size
        slash_command.handle(manager, CommandParser.new("/session save #{path}"))
        new_responses = renderer.responses[responses_before..]

        expect(File.exists?(path.to_s)).to be_true
        expect(new_responses).to eq(["Session saved to JSONL file: #{path}"])

        # A silent internal failure would surface only as a warning.
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
        expect(renderer.errors).to be_empty
      end
    end
  end

  it "writes the saved-session format (about, mcp, toolsets, chat) to the file" do
    with_ollama_envs do
      with_save_path do |path|
        renderer, _options, session, manager = build_save_manager

        # Put a known user message in the chat history before saving.
        session.save_cmd_spec_chat.append_message(
          LLM::Message::MultiContent.new("saved via slash"))

        slash_command.handle(manager, CommandParser.new("/session save #{path}"))

        content = File.open(path.to_s) { |f| f.gets_to_end }
        lines = IO::Memory.new(content).tap(&.rewind).each_line.to_a
        # About + mcp + toolsets + chat (each line newline-terminated).
        expect(lines.size).to eq(4)

        # Line 1: About JSON
        about = JSON.parse(lines[0])
        expect(about["app"]).to eq("Enkaidu")
        expect(about["ver"]).not_to be_nil

        # Line 2: MCP server names (empty for a fresh session)
        mcp = JSON.parse(lines[1])
        expect(mcp["mcp_servers"]).to eq([] of JSON::Any)

        # Line 3: toolset selection (empty for a fresh session)
        toolsets = JSON.parse(lines[2])
        expect(toolsets["toolsets"]).to eq([] of JSON::Any)

        # Line 4: chat JSON containing the appended message
        history = JSON.parse(lines[3])
        expect(history["format"]).to eq("LLM::Context::Legacy::History")
        messages = history["messages"].as(JSON::Any)
        expect(messages.size).to eq(1)
        first_msg = messages[0]
        expect(first_msg["message"]["role"]).to eq("user")
        expect(first_msg["message"]["content"][0]["text"]).to eq("saved via slash")

        # File content ends with a single newline after the chat JSON.
        expect(content.ends_with?("\n")).to be_true
      end
    end
  end
end

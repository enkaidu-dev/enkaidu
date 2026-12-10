require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 57: Retain mode enum parsing -- the `/session pop` slash
# command maps the strings "none|last_full|last_outline|session|session_outline"
# to `Enkaidu::SessionStack::Retain` enum members, with a nil/omitted
# argument defaulting to `none`.
#
# Source facts (src/enkaidu/slash/session.cr, src/enkaidu/session_stack.cr):
# - `SESSION_POP_RETAIN_NIL` whitelists exactly those five strings plus nil.
# - `handle_session_pop_with` reads `cmd.arg_named?("retain", "none")` and
#   converts it with `SessionStack::Retain.parse`, so an omitted argument
#   defaults to "none" and therefore `Retain::None`.
# - A retain value outside the whitelist makes the compound-command
#   `expect?` fail, producing an "Unknown or incomplete sub-command" warning
#   and no pop at all.
# - `Retain.parse` raises `ArgumentError` for unknown strings; `Retain.parse?`
#   returns nil instead.
#
# Spec-only accessors on reopened `Enkaidu::Session` use a unique
# `retain_parse_spec_` prefix so they cannot collide with names added by
# other specs (pop_spec_*, push_spec_*, transform_spec_* are taken).

class LLM::Context::Legacy::Chat
  # Spec-only: summarize history as {role, text} pairs for offline assertions.
  # Defined inside the reopened class so the protected `history` is reachable.
  def retain_parse_spec_history_summaries : Array(Tuple(String, String))
    summaries = [] of Tuple(String, String)
    history.each_message(reverse: false) do |msg|
      text = case msg
             when LLM::Message::MultiContent
               msg.content.compact_map { |c| c.as?(LLM::Content::Text) }.map(&.text).join(" ")
             when LLM::Message::Response
               msg.content.to_s
             when LLM::Message::ToolCall
               msg.content
             else
               ""
             end
      summaries << {msg.role, text}
    end
    summaries
  end
end

class Enkaidu::Session
  # Spec-only: append one user/assistant turn without any LLM call.
  def retain_parse_spec_append_canned_turn(query : String, response : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
    chat.append_message(LLM::Message::Response.new(response, reasoning: nil))
  end

  # Spec-only: append a three-message tool-call turn (user prompt, assistant
  # response with tool calls, tool result) so outline retention (first user
  # message plus last message) is distinguishable from full retention.
  def retain_parse_spec_append_tool_turn(prompt : String, call_id : String, tool_name : String, arguments : String, output : String) : Nil
    tool_calls = JSON.parse(%([{"id":"#{call_id}","function":{"name":"#{tool_name}","arguments":#{arguments.to_json}}}])).as_a
    chat.append_message(LLM::Message::MultiContent.new(prompt: prompt))
    chat.append_message(LLM::Message::Response.new(nil, reasoning: nil, tool_calls: tool_calls))
    chat.append_message(LLM::Message::ToolCall.new(call_id, tool_name, output))
  end

  # Spec-only: summarize this session's chat history as {role, text} pairs
  # for offline assertions.
  def retain_parse_spec_history_summaries : Array(Tuple(String, String))
    chat.as(LLM::Context::Legacy::Chat).retain_parse_spec_history_summaries
  end
end

Spectator.describe "Retain parsing for /session pop" do
  include EnkaiduSessionWiretapHelpers

  alias Retain = Enkaidu::SessionStack::Retain

  # Builds a manager over a plain test session with no config side effects;
  # construction emits a "Using model ..." info line which assertions filter
  # around by slicing renderer message arrays after the fact.
  def build_retain_manager
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  describe "direct enum parsing" do
    it "maps each checklist string to its Retain member" do
      expect(Retain.parse("none")).to be(Retain::None)
      expect(Retain.parse("last_full")).to be(Retain::LastFull)
      expect(Retain.parse("last_outline")).to be(Retain::LastOutline)
      expect(Retain.parse("session")).to be(Retain::Session)
      expect(Retain.parse("session_outline")).to be(Retain::SessionOutline)
    end

    it "raises ArgumentError when parsing an unknown string with parse" do
      expect { Retain.parse("bogus") }.to raise_error(ArgumentError)
    end

    it "returns nil from parse? for an unknown string" do
      expect(Retain.parse?("bogus")).to be_nil
    end
  end

  describe "/session pop through the slash handler" do
    let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

    it "defaults the parser argument to 'none' for a bare /session pop" do
      cmd = CommandParser.new("/session pop")
      retain_arg = cmd.arg_named?("retain", "none").as(String)
      expect(retain_arg).to eq("none")
      expect(Retain.parse(retain_arg)).to be(Retain::None)
    end

    it "retains nothing when retain is omitted (nil default is none)" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_retain_manager
        parent = manager.current.session
        parent.retain_parse_spec_append_canned_turn("parent prompt", "parent response")

        slash_command.handle(manager, CommandParser.new("/session push"))
        expect(manager.current.depth).to eq(2)
        manager.current.session.retain_parse_spec_append_canned_turn("fork prompt", "fork response")

        warnings_before = renderer.warnings.size
        slash_command.handle(manager, CommandParser.new("/session pop"))
        reported = non_skill_scan_warnings(renderer.warnings[warnings_before..])

        expect(reported).to be_empty
        expect(renderer.errors).to be_empty
        expect(manager.current.depth).to eq(1)
        # Retain::None: nothing from the fork crosses into the parent.
        expect(parent.retain_parse_spec_history_summaries).to eq([
          {"user", "parent prompt"},
          {"assistant", "parent response"},
        ])
      end
    end

    it "maps retain=session_outline through the handler and retains only outer messages" do
      with_ollama_envs do
        _renderer, _options, _session, manager = build_retain_manager
        parent = manager.current.session
        parent.retain_parse_spec_append_canned_turn("parent prompt", "parent response")

        slash_command.handle(manager, CommandParser.new("/session push"))
        # A three-message turn: only the first user message and the last
        # message survive outline retention.
        manager.current.session.retain_parse_spec_append_tool_turn(
          "tool question", "call_1", "echo", "{}", "tool output")

        slash_command.handle(manager, CommandParser.new("/session pop retain=session_outline"))

        expect(manager.current.depth).to eq(1)
        expect(parent.retain_parse_spec_history_summaries).to eq([
          {"user", "parent prompt"},
          {"assistant", "parent response"},
          {"user", "tool question"},
          {"tool", "tool output"},
        ])
      end
    end

    it "rejects an unknown retain value with a warning and no pop" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_retain_manager
        slash_command.handle(manager, CommandParser.new("/session push"))
        expect(manager.current.depth).to eq(2)

        warnings_before = renderer.warnings.size
        slash_command.handle(manager, CommandParser.new("/session pop retain=bogus"))
        reported = non_skill_scan_warnings(renderer.warnings[warnings_before..])

        expect(reported).to eq(["Unknown or incomplete sub-command: '/session pop retain=bogus'"])
        expect(renderer.errors).to be_empty
        # The stack was left untouched since the command never parsed.
        expect(manager.current.depth).to eq(2)
      end
    end
  end
end
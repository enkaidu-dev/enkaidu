require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 66: Slash `/session push ...` -- parses yes/no retention
# flags and a system prompt name, pushes a fork, and renders the push.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_session_push`):
# - The command matches `.expect?(NAME, "push", system_prompt_name: String?,
#   keep_tools: YES_NO_NIL, keep_prompts: YES_NO_NIL, keep_history: YES_NO_NIL)`,
#   so the slash-level flags are exactly `keep_tools=`, `keep_prompts=`,
#   `keep_history=` (each `yes`/`no`, default `yes`) plus
#   `system_prompt_name=`. `sub_agent`, `exclude_last_turn`, `model`,
#   `tools`, and `sub_agent_guidance` exist on `SessionStack#push_session`
#   but are NOT exposed through the slash command.
# - Flags are parsed as `!= "no"` booleans and forwarded to
#   `SessionStack#push_session`, which hardcodes `Session.new(fork_from:)`.
# - After the push, `session_pushed(depth:, keep_history:, keep_tools:,
#   keep_prompts:)` renders a `SessionPushedEvent` through the renderer.
# - An invalid flag value (e.g. `keep_history=maybe`) fails `expect?` and
#   falls through to the "Unknown or incomplete sub-command" warning; no
#   push happens.
# - An unknown `system_prompt_name` warns "Unable to find system prompt
#   named: <name>" (from `render_system_prompt`) and the fork still pushes
#   with the default system message.
# - Any internal exception is swallowed by `handle`'s `rescue` into
#   `warning_with`, so warnings are checked even on happy paths.
#
# The wiretap renderer no-ops `emit`, where `SessionPushedEvent` lands, so
# this spec uses a local event-capturing renderer subclass. Session
# construction emits a "Using model ..." info line; env noise is filtered
# with `non_skill_scan_warnings`. Spec-only reopening uses the unique
# `push_cmd_spec_` prefix.

# Renderer capturing render events on top of the wiretap test renderer.
class PushCmdSpecEventRenderer < EnkaiduWiretapTestRenderer
  getter events = [] of Enkaidu::RenderEvent

  def emit(event : Enkaidu::RenderEvent) : Nil
    @events << event
  end

  def pushed_events : Array(Enkaidu::SessionPushedEvent)
    events.select { |e| e.is_a?(Enkaidu::SessionPushedEvent) }
      .map(&.as(Enkaidu::SessionPushedEvent))
  end
end

class LLM::Context::Legacy::Chat
  def push_cmd_spec_history_size : Int32
    history.size
  end
end

class Enkaidu::Session
  def push_cmd_spec_history_size : Int32
    chat.as(LLM::Context::Legacy::Chat).push_cmd_spec_history_size
  end

  def push_cmd_spec_tool_names : Array(String)
    names = [] of String
    chat.each_tool { |tool| names << tool.name }
    names
  end

  def push_cmd_spec_prompts_by_name_count : Int32
    prompts_by_name.size
  end

  def push_cmd_spec_system_message : String?
    chat.system_message
  end

  # Appends one user/assistant turn without any LLM call.
  def push_cmd_spec_append_canned_turn(query : String, response : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(prompt: query))
    chat.append_message(LLM::Message::Response.new(response, reasoning: nil))
  end
end

Spectator.describe "Slash /session push" do
  include EnkaiduSessionWiretapHelpers

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  # Config with a named system prompt and a template prompt the push
  # examples can apply / carry over.
  PUSH_PROMPTS_YAML = <<-YAML
  system_prompts:
    greeting:
      template: "Hello from the push prompt"
      description: "push greeting prompt"
  prompts:
    helper:
      template: "hi"
      description: "helper prompt"
  YAML

  def build_push_manager
    renderer = PushCmdSpecEventRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  def build_push_manager_with_prompts_yaml
    renderer = PushCmdSpecEventRenderer.new
    options = EnkaiduUniqueModelTestOptions.new(renderer, PUSH_PROMPTS_YAML)
    session = EnkaiduWiretapTestSession.new(renderer, options)
    # Config system/template prompts are only registered by `auto_load`.
    session.auto_load
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  describe "with no flags" do
    it "pushes a fork keeping all state and renders a SessionPushed event" do
      with_ollama_envs do
        renderer, _options, session, manager = build_push_manager
        session.push_cmd_spec_append_canned_turn("hello", "hi there")
        responses_before = renderer.responses.size
        warnings_before = renderer.warnings.size
        errors_before = renderer.errors.size

        slash_command.handle(manager, CommandParser.new("/session push"))

        # The fork is pushed on the stack and becomes the current session.
        expect(manager.current.depth).to eq(2)
        expect(manager.current.session).to_not be(session)

        # The push is rendered with the default retention flags at depth 2.
        pushed = renderer.pushed_events
        expect(pushed.size).to eq(1)
        expect(pushed.first.depth).to eq(2)
        expect(pushed.first.keep_tools?).to be_true
        expect(pushed.first.keep_prompts?).to be_true
        expect(pushed.first.keep_history?).to be_true

        # Default retention: the fork carries the parent's chat history.
        expect(manager.current.session.push_cmd_spec_history_size).to eq(2)
        expect(session.push_cmd_spec_history_size).to eq(2)

        # Nothing was reported to the user and nothing failed silently.
        expect(renderer.responses.size).to eq(responses_before)
        expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
        expect(renderer.errors.size).to eq(errors_before)
      end
    end
  end

  describe "with yes/no flags" do
    it "parses keep_history=no to fork without chat history" do
      with_ollama_envs do
        renderer, _options, session, manager = build_push_manager
        session.push_cmd_spec_append_canned_turn("hello", "hi there")
        warnings_before = renderer.warnings.size

        slash_command.handle(manager,
          CommandParser.new("/session push keep_history=no"))

        pushed = renderer.pushed_events
        expect(pushed.size).to eq(1)
        expect(pushed.first.keep_history?).to be_false
        expect(pushed.first.keep_tools?).to be_true
        expect(pushed.first.keep_prompts?).to be_true

        # Only the fork loses history; the parent keeps its turn.
        expect(manager.current.session.push_cmd_spec_history_size).to eq(0)
        expect(session.push_cmd_spec_history_size).to eq(2)
        expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
      end
    end

    it "parses keep_history=yes the same as the default" do
      with_ollama_envs do
        renderer, _options, session, manager = build_push_manager
        session.push_cmd_spec_append_canned_turn("hello", "hi there")

        slash_command.handle(manager,
          CommandParser.new("/session push keep_history=yes"))

        pushed = renderer.pushed_events
        expect(pushed.size).to eq(1)
        expect(pushed.first.keep_history?).to be_true
        expect(manager.current.session.push_cmd_spec_history_size).to eq(2)
      end
    end

    it "parses keep_tools=no and keep_prompts=no to drop tools and prompts" do
      with_ollama_envs do
        renderer, _options, session, manager = build_push_manager_with_prompts_yaml
        session.install_tool(TestEchoTool.new)
        session.install_tool(Tools::DateAndTime::GetCurrentDatetimeTool.new(renderer))
        expect(session.push_cmd_spec_tool_names.sort).to eq(["date", "echo"])
        expect(session.push_cmd_spec_prompts_by_name_count).to eq(1)

        slash_command.handle(manager,
          CommandParser.new("/session push keep_tools=no keep_prompts=no"))

        pushed = renderer.pushed_events
        expect(pushed.size).to eq(1)
        expect(pushed.first.keep_tools?).to be_false
        expect(pushed.first.keep_prompts?).to be_false
        expect(pushed.first.keep_history?).to be_true

        fork = manager.current.session
        expect(fork.push_cmd_spec_tool_names).to be_empty
        expect(fork.push_cmd_spec_prompts_by_name_count).to eq(0)
        # The parent is untouched.
        expect(session.push_cmd_spec_tool_names.sort).to eq(["date", "echo"])
        expect(session.push_cmd_spec_prompts_by_name_count).to eq(1)
        expect(non_skill_scan_warnings(renderer.warnings)).to be_empty
      end
    end

    it "warns and does not push for an invalid flag value" do
      with_ollama_envs do
        renderer, _options, session, manager = build_push_manager
        responses_before = renderer.responses.size

        slash_command.handle(manager,
          CommandParser.new("/session push keep_history=maybe"))

        # The mismatched flag fails `expect?` and is reported as unknown.
        expect(non_skill_scan_warnings(renderer.warnings)).to contain(
          "Unknown or incomplete sub-command: '/session push keep_history=maybe'")
        # Nothing was pushed or answered.
        expect(manager.current.depth).to eq(1)
        expect(renderer.pushed_events).to be_empty
        expect(renderer.responses.size).to eq(responses_before)
        expect(renderer.errors).to be_empty
      end
    end
  end

  describe "with system_prompt_name" do
    it "applies the named system prompt to the pushed fork" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_push_manager_with_prompts_yaml
        warnings_before = renderer.warnings.size

        slash_command.handle(manager,
          CommandParser.new("/session push system_prompt_name=greeting"))

        # The push happened and was rendered.
        pushed = renderer.pushed_events
        expect(pushed.size).to eq(1)
        expect(pushed.first.depth).to eq(2)

        # The fork carries the rendered system prompt and announced its
        # description through the shared renderer.
        expect(manager.current.session.push_cmd_spec_system_message).to_not be_nil
        expect(manager.current.session.push_cmd_spec_system_message).to contain("Hello from the push prompt")
        expect(renderer.info_messages).to contain("System prompt: push greeting prompt")

        expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "warns for an unknown prompt name and still pushes the fork" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_push_manager_with_prompts_yaml
        warnings_before = renderer.warnings.size

        slash_command.handle(manager,
          CommandParser.new("/session push system_prompt_name=nonexistent"))

        # The fork is pushed despite the unknown prompt name.
        pushed = renderer.pushed_events
        expect(pushed.size).to eq(1)
        expect(manager.current.depth).to eq(2)

        # The unknown name warns and the fork keeps the default system
        # message rather than the named one.
        expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to contain(
          "Unable to find system prompt named: nonexistent")
        expect(manager.current.session.push_cmd_spec_system_message).to contain("You are Enkaidu")
        expect(manager.current.session.push_cmd_spec_system_message).to_not contain("Hello from the push prompt")

        expect(renderer.errors).to be_empty
      end
    end
  end
end
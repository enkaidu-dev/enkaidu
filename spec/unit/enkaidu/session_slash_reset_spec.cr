require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 65: Slash `/session reset [system_prompt_name=...]` --
# resets the current stack and optionally resets the system prompt.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_session_reset`):
# - Responds with "Resetting current session" first.
# - Delegates to `SessionManager#reset_session_stack(name)` and yields the
#   new session; when `system_prompt_name=` is given the block responds with
#   "Resetting system prompt" and calls `new_session.reset_system_prompt`.
# - `reset_session_stack` builds a replacement session with the same
#   renderer/options/model, calls `renderer.session_reset`, redeploys
#   injected tools, replaces the stack, updates `current`, and runs
#   `auto_load` before yielding -- so config system prompts are registered
#   by the time the block applies the named one.
# - `reset_system_prompt` renders "System prompt: <description>" info and
#   sets the chat system message when the name is known; an unknown name
#   warns "Unable to find system prompt named: <name>" and leaves the
#   system message untouched.
# - Any internal exception is swallowed by `handle`'s `rescue` into
#   `warning_with`, so warnings are checked even on happy paths.
#
# No live LLM calls: everything runs inside `with_ollama_envs`. Session
# construction emits a "Using model ..." info line; message arrays are
# sliced from captured indexes and env noise filtered with
# `non_skill_scan_warnings`.

# Reach the replacement session's (protected) chat members through the
# spec-only reopening, with the unique `reset_cmd_spec_` prefix.
abstract class LLM::Context::Legacy::Chat
  def reset_cmd_spec_history_size : Int32
    @history.size
  end
end

class Enkaidu::Session
  def reset_cmd_spec_history_size : Int32
    chat.reset_cmd_spec_history_size
  end

  def reset_cmd_spec_system_message : String?
    chat.system_message
  end

  def reset_cmd_spec_find_tool(name : String) : LLM::Function?
    chat.find_tool?(name)
  end

  def reset_cmd_spec_append_message(text : String) : Nil
    chat.append_message(LLM::Message::MultiContent.new(text))
  end
end

Spectator.describe "Slash /session reset" do
  include EnkaiduSessionWiretapHelpers

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  # Config with a named system prompt the reset examples can apply.
  RESET_PROMPT_YAML = <<-YAML
  system_prompts:
    greeting:
      template: "Hello from the reset prompt"
      description: "reset greeting prompt"
  YAML

  def build_reset_manager
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  def build_reset_manager_with_prompt_yaml
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduUniqueModelTestOptions.new(renderer, RESET_PROMPT_YAML)
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  describe "without a system prompt name" do
    it "replaces the current stack with a fresh empty session" do
      with_ollama_envs do
        renderer, _options, session, manager = build_reset_manager
        session.reset_cmd_spec_append_message("prior context before reset")
        old_stack = manager.current
        responses_before = renderer.responses.size
        warnings_before = renderer.warnings.size
        errors_before = renderer.errors.size

        slash_command.handle(manager, CommandParser.new("/session reset"))

        # The reset response is emitted before the stack is replaced.
        expect(renderer.responses[responses_before..]).to eq(["Resetting current session"])

        # The stack under the same name is replaced with a fresh one.
        expect(manager.current.name).to eq("prime")
        expect(manager.current).to_not be(old_stack)
        expect(manager.current.depth).to eq(1)

        # The replacement session starts with empty history.
        expect(manager.current.session.reset_cmd_spec_history_size).to eq(0)

        # Nothing failed silently and no unrelated messages surfaced.
        expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
        expect(renderer.errors.size).to eq(errors_before)
      end
    end

    it "redeploys injected tools into the replacement session" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_reset_manager

        tool = Tools::DateAndTime::GetCurrentDatetimeTool.new(renderer)
        manager.inject_function(tool)

        slash_command.handle(manager, CommandParser.new("/session reset"))

        expect(manager.current.session.reset_cmd_spec_find_tool("date")).to be(tool)
      end
    end
  end

  describe "with system_prompt_name" do
    it "applies the named system prompt to the replacement session" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_reset_manager_with_prompt_yaml
        responses_before = renderer.responses.size
        warnings_before = renderer.warnings.size

        slash_command.handle(manager,
          CommandParser.new("/session reset system_prompt_name=greeting"))

        # Both reset responses are emitted, in order.
        expect(renderer.responses[responses_before..]).to eq([
          "Resetting current session",
          "Resetting system prompt",
        ])

        # The replacement session carries the rendered system prompt and
        # announced its description while applying it.
        expect(manager.current.session.reset_cmd_spec_system_message).to_not be_nil
        expect(manager.current.session.reset_cmd_spec_system_message).to contain("Hello from the reset prompt")
        expect(renderer.info_messages).to contain("System prompt: reset greeting prompt")

        expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
        expect(renderer.errors).to be_empty
      end
    end

    it "warns and leaves the system message untouched for an unknown prompt name" do
      with_ollama_envs do
        renderer, _options, _session, manager = build_reset_manager_with_prompt_yaml
        responses_before = renderer.responses.size
        warnings_before = renderer.warnings.size

        slash_command.handle(manager,
          CommandParser.new("/session reset system_prompt_name=nonexistent"))

        # The reset responses are still emitted even though the prompt
        # cannot be applied.
        expect(renderer.responses[responses_before..]).to eq([
          "Resetting current session",
          "Resetting system prompt",
        ])

        # The unknown name warns and the replacement session keeps its
        # default (built-in Enkaidu) system message rather than the named one.
        new_warnings = non_skill_scan_warnings(renderer.warnings[warnings_before..])
        expect(new_warnings).to contain("Unable to find system prompt named: nonexistent")
        expect(manager.current.session.reset_cmd_spec_system_message).to contain("You are Enkaidu")
        expect(manager.current.session.reset_cmd_spec_system_message).to_not contain("Hello from the reset prompt")

        expect(renderer.errors).to be_empty
      end
    end
  end
end
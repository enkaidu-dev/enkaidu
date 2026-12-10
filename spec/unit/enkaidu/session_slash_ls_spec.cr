require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Checklist task 58: Slash `/session ls` -- lists session stack names, the
# current-stack marker, depths, and the model in use.
#
# Source facts (src/enkaidu/slash/session.cr, `handle_stack_list`):
# - Iterates `session_manager.each` (Hash insertion order) building one line
#   per stack: "* " plus the name (bolded with `**` when current), a
#   "_depth:_ `N`" fragment only when `depth > 1`, "_model:_ `NAME`", and
#   " <-- _(current)_" appended for the current stack.
# - The listing itself is passed as the `help:` argument of
#   `respond_with("Active session stacks by name:", help: content, ...)`,
#   but `EnkaiduWiretapTestRenderer#respond_with` only captures `message`.
#   A spec-local renderer subclass captures the `help` argument too.
#
# No live LLM calls: everything runs inside `with_ollama_envs`. Session
# construction emits a "Using model ..." info line; messages are matched by
# slice or filtered, never asserted to be empty without filtering.

# Renderer that additionally captures the `help:` and `markdown:` arguments
# of `respond_with` so the stack listing content can be asserted on.
class SessionLsSpecRenderer < EnkaiduWiretapTestRenderer
  getter ls_spec_messages = [] of String
  getter ls_spec_helps = [] of String
  getter ls_spec_markdowns = [] of Bool

  def respond_with(message, help = nil, markdown = false) : Nil
    @ls_spec_messages << message.to_s
    @ls_spec_helps << help.to_s
    @ls_spec_markdowns << markdown
    super
  end
end

Spectator.describe "Slash /session ls" do
  include EnkaiduSessionWiretapHelpers

  # Builds a manager over a help-capturing test session with no config
  # side effects.
  def build_ls_manager
    renderer = SessionLsSpecRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    session = EnkaiduWiretapTestSession.new(renderer, options)
    {renderer, options, session, Enkaidu::SessionManager.new(session)}
  end

  let(:slash_command) { Enkaidu::Slash::SessionCommand.new }

  it "lists every stack with name, model, and the current marker" do
    with_ollama_envs do
      renderer, _options, _session, manager = build_ls_manager
      # "second" is created and switched to; push once so its depth is 2.
      manager.new_session_stack("second", nil) { |_new_session| }
      manager.current.push_session

      messages_before = renderer.ls_spec_messages.size
      slash_command.handle(manager, CommandParser.new("/session ls"))
      new_messages = renderer.ls_spec_messages[messages_before..]

      expect(new_messages).to eq(["Active session stacks by name:"])

      help = renderer.ls_spec_helps.last
      expect(renderer.ls_spec_markdowns[messages_before..]).to eq([true])
      # Hash iteration follows insertion order: "prime" then "second".
      # Depth is only shown when > 1, so "prime" (depth 1) has no depth.
      expect(help).to eq(
        "* `prime` _model:_ `#{LLMSpecHelpers::MODEL}`\n" \
        "* **`second`** _depth:_ `2` _model:_ `#{LLMSpecHelpers::MODEL}` <-- _(current)_\n"
      )
    end
  end

  it "omits the depth fragment for single-session stacks" do
    with_ollama_envs do
      renderer, _options, session, manager = build_ls_manager

      messages_before = renderer.ls_spec_messages.size
      slash_command.handle(manager, CommandParser.new("/session ls"))
      help = renderer.ls_spec_helps.last

      expect(renderer.ls_spec_messages[messages_before..])
        .to eq(["Active session stacks by name:"])
      expect(help).to eq(
        "* **`prime`** _model:_ `#{LLMSpecHelpers::MODEL}` <-- _(current)_\n"
      )
      expect(help).not_to contain("_depth:_")
    end
  end

  it "marks only the current stack when several stacks exist" do
    with_ollama_envs do
      renderer, _options, _session, manager = build_ls_manager
      manager.new_session_stack("second", nil) { |_new_session| }
      # Switch back so the marker follows `current`, not insertion order.
      manager.goto_session_stack("prime")

      messages_before = renderer.ls_spec_messages.size
      slash_command.handle(manager, CommandParser.new("/session ls"))
      help = renderer.ls_spec_helps.last

      # Exactly one bolded name and one current marker.
      expect(help.scan("**`").size).to eq(1)
      expect(help.scan("<-- _(current)_").size).to eq(1)
      expect(help).to contain("**`prime`**")
      expect(help).not_to contain("**`second`**")
      expect(renderer.warnings).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "emits no info or warnings beyond session setup noise" do
    with_ollama_envs do
      renderer, _options, _session, manager = build_ls_manager
      manager.new_session_stack("second", nil) { |_new_session| }

      info_before = renderer.info_messages.size
      warnings_before = renderer.warnings.size
      slash_command.handle(manager, CommandParser.new("/session ls"))

      expect(renderer.info_messages[info_before..]).to be_empty
      expect(non_skill_scan_warnings(renderer.warnings[warnings_before..])).to be_empty
      expect(renderer.errors).to be_empty
    end
  end
end
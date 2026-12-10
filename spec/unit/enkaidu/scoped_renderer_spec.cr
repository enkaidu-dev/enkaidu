require "../../spec_helper"

private class ScopedRendererTestParent < Enkaidu::SessionRenderer
  getter events = [] of Enkaidu::RenderEvent

  def emit(event : Enkaidu::RenderEvent)
    @events << event
  end

  def ask_permission(description, subject : String | Array(String),
                     caution : String? = nil, banner : Banner? = nil) : Permission
    Permission.new(approved: true, remember: false)
  end

  def ask_confirmation?(description, subject : String | Array(String),
                        banner : NamedTuple(safe: Bool, message: String)? = nil) : Bool
    true
  end

  def ask_inputs(prompt : Enkaidu::TemplatePrompt | Enkaidu::MCPPrompt,
                 params : Hash? = nil) : Hash(String, String)
    {} of String => String
  end
end

Spectator.describe Enkaidu::ScopedRenderer do
  it "forwards events to parent in Passthrough mode" do
    parent = ScopedRendererTestParent.new
    scoped = Enkaidu::ScopedRenderer.new(parent: parent, mode: Enkaidu::ScopedRenderer::Mode::Passthrough)

    scoped.info_with("hello")
    scoped.warning_with("careful")

    expect(parent.events.size).to eq(2)
    expect(scoped.captured_events).to be_empty
  end

  it "drops events in Suppress mode" do
    parent = ScopedRendererTestParent.new
    scoped = Enkaidu::ScopedRenderer.new(parent: parent, mode: Enkaidu::ScopedRenderer::Mode::Suppress)

    scoped.info_with("hidden")
    scoped.error_with("also hidden")

    expect(parent.events).to be_empty
    expect(scoped.captured_events).to be_empty
  end

  it "buffers events in Capture mode and replays or clears them" do
    parent = ScopedRendererTestParent.new
    scoped = Enkaidu::ScopedRenderer.new(parent: parent, mode: Enkaidu::ScopedRenderer::Mode::Capture)

    scoped.info_with("first")
    scoped.warning_with("second")

    expect(parent.events).to be_empty
    expect(scoped.captured_events.size).to eq(2)

    scoped.replay
    expect(parent.events.size).to eq(2)

    scoped.clear_captured
    expect(scoped.captured_events).to be_empty
  end

  it "always delegates interactive prompts to parent regardless of mode" do
    parent = ScopedRendererTestParent.new
    [
      Enkaidu::ScopedRenderer::Mode::Passthrough,
      Enkaidu::ScopedRenderer::Mode::Suppress,
      Enkaidu::ScopedRenderer::Mode::Capture,
    ].each do |mode|
      scoped = Enkaidu::ScopedRenderer.new(parent: parent, mode: mode)

      perm = scoped.ask_permission("Run?", "ls")
      expect(perm.approved?).to be_true

      confirmed = scoped.ask_confirmation?("Continue?", "yes")
      expect(confirmed).to be_true
    end
  end
end

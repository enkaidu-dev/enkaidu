require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Renderer capturing text blocks (with reasoning flag), query text/image,
# info messages, and tool calls so counting side effects can be asserted.
class RenderSessionEventTestRenderer < EnkaiduWiretapTestRenderer
  getter text_blocks = [] of Tuple(String, Bool)
  getter query_texts = [] of String
  getter query_image_urls = [] of String

  def llm_text_block(text, reasoning : Bool) : Nil
    @text_blocks << {text.to_s, reasoning}
  end

  def user_query_text(query, via_query_queue = false) : Nil
    @query_texts << query.to_s
  end

  def user_query_image_url(url) : Nil
    @query_image_urls << url.to_s
  end
end

# Probe session exposing the private render_session_event so the returned
# running text count can be observed directly.
class RenderSessionEventProbeSession < EnkaiduWiretapTestSession
  def render_event(chat_ev, text_count) : Int32
    render_session_event(chat_ev, text_count)
  end
end

Spectator.describe "Enkaidu::Session#render_session_event text counting" do
  include EnkaiduSessionWiretapHelpers

  def new_session(renderer)
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    RenderSessionEventProbeSession.new(renderer, options)
  end

  # Event builders with distinct content so rendered side effects are traceable.
  def text_ev(content)
    {type: LLM::Event::Text, content: JSON::Any.new(content)}
  end

  def reasoning_ev(content)
    {type: LLM::Event::ReasoningEvent, content: JSON::Any.new(content)}
  end

  def query_text_ev(content)
    {type: LLM::Event::QueryText, content: JSON::Any.new(content)}
  end

  def tool_call_ev(id, name, arguments = "{}")
    {type: LLM::Event::ToolCallRequested, content: LLM::FunctionCall.new(id, name, arguments).json}
  end

  it "increments the counter for each Text event" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      expect(session.render_event(text_ev("first"), 0)).to eq(1)
      expect(session.render_event(text_ev("second"), 1)).to eq(2)
      expect(session.render_event(text_ev("third"), 2)).to eq(3)

      expect(renderer.text_blocks).to eq([
        {"first", false},
        {"second", false},
        {"third", false},
      ])
      expect(renderer.errors).to be_empty
    end
  end

  it "increments the counter for each ReasoningEvent and renders it with reasoning: true" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      count = 0
      count = session.render_event(reasoning_ev("pondering"), count)
      expect(count).to eq(1)
      count = session.render_event(reasoning_ev("still pondering"), count)
      expect(count).to eq(2)

      expect(renderer.text_blocks).to eq([
        {"pondering", true},
        {"still pondering", true},
      ])
    end
  end

  it "increments the counter for QueryText events" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      # Starts from a nonzero count and accumulates across queries.
      expect(session.render_event(query_text_ev("question one"), 4)).to eq(5)
      expect(session.render_event(query_text_ev("question two"), 5)).to eq(6)

      expect(renderer.query_texts).to eq(["question one", "question two"])
      expect(renderer.text_blocks).to be_empty
    end
  end

  it "does not change the counter for query image URLs or file data, but still renders them" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      expect(session.render_event(
        {type: LLM::Event::QueryImageUrl, content: JSON::Any.new("https://example.com/a.png")}, 3)).to eq(3)
      expect(session.render_event(
        {type: LLM::Event::QueryFileData, content: JSON::Any.new("ZmlsZWRhdGE=")}, 3)).to eq(3)

      expect(renderer.query_image_urls).to eq(["https://example.com/a.png"])
      expect(renderer.info_messages.select { |m| m.starts_with?("INCLUDE file:") }).to eq(["INCLUDE file: ZmlsZWRhdGE="])
      expect(renderer.text_blocks).to be_empty
    end
  end

  it "leaves the counter and renderer untouched for non-content events" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      non_content_events = [
        {type: LLM::Event::CallingTool, content: JSON::Any.new("echo")},
        {type: LLM::Event::ToolCallDone, content: JSON::Any.new("done")},
        {type: LLM::Event::FinishReason, content: JSON::Any.new("stop")},
        {type: LLM::Event::Done, content: JSON::Any.new("")},
        {type: LLM::Event::Usage, content: JSON::Any.new("")},
      ]

      non_content_events.each do |ev|
        expect(session.render_event(ev, 9)).to eq(9)
      end

      expect(renderer.text_blocks).to be_empty
      expect(renderer.tool_calls).to be_empty
      expect(renderer.info_messages.select { |m| m.starts_with?("INCLUDE file:") }).to be_empty
    end
  end

  it "resets the counter to zero on a tool call and renders the call" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      count = session.render_event(tool_call_ev("call_1", "echo", "{\"q\":\"hi\"}"), 7)
      expect(count).to eq(0)
      expect(renderer.tool_calls).to eq(["echo"])
      expect(renderer.text_blocks).to be_empty
    end
  end

  it "keeps the counter at zero across consecutive tool calls" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      count = session.render_event(tool_call_ev("c1", "echo"), 4)
      expect(count).to eq(0)
      count = session.render_event(tool_call_ev("c2", "multiply", "{\"a\":2}"), count)
      expect(count).to eq(0)
      count = session.render_event(tool_call_ev("c3", "echo"), count)
      expect(count).to eq(0)

      expect(renderer.tool_calls).to eq(["echo", "multiply", "echo"])
    end
  end

  it "counts text before a tool call and resumes counting after the reset" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      count = session.render_event(text_ev("before tool"), 0)
      expect(count).to eq(1)
      count = session.render_event(text_ev("more text"), count)
      expect(count).to eq(2)

      count = session.render_event(tool_call_ev("c1", "echo"), count)
      expect(count).to eq(0)

      count = session.render_event(text_ev("after tool"), count)
      expect(count).to eq(1)

      expect(renderer.text_blocks).to eq([
        {"before tool", false},
        {"more text", false},
        {"after tool", false},
      ])
    end
  end

  it "accumulates through interleaved reasoning, text, and queries with only attachments held neutral" do
    with_ollama_envs do
      renderer = RenderSessionEventTestRenderer.new
      session = new_session(renderer)

      count = 0
      count = session.render_event(query_text_ev("look here"), count)
      expect(count).to eq(1)
      count = session.render_event(
        {type: LLM::Event::QueryImageUrl, content: JSON::Any.new("data:image/png;base64,img")}, count)
      expect(count).to eq(1)
      count = session.render_event(reasoning_ev("hmm"), count)
      expect(count).to eq(2)
      count = session.render_event(text_ev("answering"), count)
      expect(count).to eq(3)
      # A tool call boundary discards all accumulated text.
      count = session.render_event(tool_call_ev("c1", "echo"), count)
      expect(count).to eq(0)
      count = session.render_event(text_ev("final"), count)
      expect(count).to eq(1)

      expect(renderer.text_blocks).to eq([
        {"hmm", true},
        {"answering", false},
        {"final", false},
      ])
      expect(renderer.tool_calls).to eq(["echo"])
    end
  end
end
require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

# Renderer capturing everything `tail_session_events` / `render_session_event`
# may render: text blocks (with reasoning flag), user query text/image, and
# tool calls with their arguments.
class TailSessionEventsTestRenderer < EnkaiduWiretapTestRenderer
  getter text_blocks = [] of Tuple(String, Bool)
  getter query_texts = [] of String
  getter query_image_urls = [] of String
  getter tool_call_requests = [] of Tuple(String, JSON::Any)

  def llm_text_block(text, reasoning : Bool) : Nil
    @text_blocks << {text.to_s, reasoning}
  end

  def user_query_text(query, via_query_queue = false) : Nil
    @query_texts << query.to_s
  end

  def user_query_image_url(url) : Nil
    @query_image_urls << url.to_s
  end

  def llm_tool_call(name, args) : Nil
    super
    @tool_call_requests << {name.to_s, args.as(JSON::Any)}
  end
end

# Probe session that exposes the (protected) chat for seeding history and the
# (private) render_session_event so the text-count update can be observed.
class TailSessionEventsProbeSession < EnkaiduWiretapTestSession
  def chat : LLM::Chat
    @chat
  end

  def render_session_event_public(chat_ev, text_count) : Int32
    render_session_event(chat_ev, text_count)
  end
end

Spectator.describe "Enkaidu::Session#tail_session_events" do
  include EnkaiduSessionWiretapHelpers

  def new_session(renderer)
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    TailSessionEventsProbeSession.new(renderer, options)
  end

  # A wire-shaped tool call as stored in history: {id, function: {name, arguments}}
  def wire_tool_call(id : String, name : String, arguments : String) : JSON::Any
    JSON::Any.new({
      "id"       => JSON::Any.new(id),
      "function" => JSON::Any.new({
        "name"      => JSON::Any.new(name),
        "arguments" => JSON::Any.new(arguments),
      }),
    })
  end

  it "renders text, reasoning, tool calls, and query text/image/file for the whole session" do
    with_ollama_envs do
      renderer = TailSessionEventsTestRenderer.new
      session = new_session(renderer)

      # Turn 1: plain text query and text response
      session.chat.append_message(LLM::Message::MultiContent.new("hello"))
      session.chat.append_message(LLM::Message::Response.new("hi there", nil))

      # Turn 2: query with image and file attachments
      attach = LLM::ChatInclusions.new
      attach.image_data("data:image/png;base64,abc123", "img.png")
      attach.file_data("ZmlsZWRhdGE=", "file.txt")
      session.chat.append_message(LLM::Message::MultiContent.new("look at this", attach))

      # Response with reasoning then text
      session.chat.append_message(LLM::Message::Response.new("sure thing", "thinking hard"))

      # Response that only requests a tool call
      session.chat.append_message(LLM::Message::Response.new(nil, nil, [wire_tool_call("call_1", "echo", "{}")]))

      session.tail_session_events(-1)

      expect(renderer.query_texts).to eq(["hello", "look at this"])
      expect(renderer.query_image_urls).to eq(["data:image/png;base64,abc123"])
      # File data renders as an INFO message (session init also emits info
      # messages, so filter to the file one).
      expect(renderer.info_messages.select { |m| m.starts_with?("INCLUDE file:") }).to eq(["INCLUDE file: file.txt"])
      # History order: turn 1 text, then turn 2 reasoning before its text.
      expect(renderer.text_blocks).to eq([
        {"hi there", false},
        {"thinking hard", true},
        {"sure thing", false},
      ])
      # `args` is the dig of "arguments" from the canonical FunctionCall JSON,
      # i.e. the JSON string "{}".
      expect(renderer.tool_call_requests).to eq([{"echo", JSON::Any.new("{}")}])
      expect(renderer.errors).to be_empty
    end
  end

  it "renders only the tail of the last turn when num_chats is 1" do
    with_ollama_envs do
      renderer = TailSessionEventsTestRenderer.new
      session = new_session(renderer)

      session.chat.append_message(LLM::Message::MultiContent.new("hello"))
      session.chat.append_message(LLM::Message::Response.new("hi there", nil))
      session.chat.append_message(LLM::Message::MultiContent.new("look at this"))
      session.chat.append_message(LLM::Message::Response.new("sure thing", "thinking hard"))

      session.tail_session_events(1)

      # Only the last turn (starting from its user query) is rendered.
      expect(renderer.query_texts).to eq(["look at this"])
      expect(renderer.text_blocks).to eq([{"thinking hard", true}, {"sure thing", false}])
      expect(renderer.tool_calls).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "renders nothing when num_chats is 0" do
    with_ollama_envs do
      renderer = TailSessionEventsTestRenderer.new
      session = new_session(renderer)

      session.chat.append_message(LLM::Message::MultiContent.new("hello"))
      session.chat.append_message(LLM::Message::Response.new("hi there", nil))

      session.tail_session_events(0)

      expect(renderer.query_texts).to be_empty
      expect(renderer.text_blocks).to be_empty
      expect(renderer.tool_calls).to be_empty
      expect(renderer.errors).to be_empty
    end
  end

  it "updates the running text count: increments on text, reasoning, and query text; resets on tool call" do
    with_ollama_envs do
      renderer = TailSessionEventsTestRenderer.new
      session = new_session(renderer)

      text_ev = {type: LLM::Event::Text, content: JSON::Any.new("some text")}
      reasoning_ev = {type: LLM::Event::ReasoningEvent, content: JSON::Any.new("some reasoning")}
      query_text_ev = {type: LLM::Event::QueryText, content: JSON::Any.new("a query")}
      tool_call_ev = {
        type:    LLM::Event::ToolCallRequested,
        content: LLM::FunctionCall.new("call_1", "echo", "{}").json,
      }

      count = session.render_session_event_public(text_ev, 0)
      expect(count).to eq(1)

      count = session.render_session_event_public(reasoning_ev, count)
      expect(count).to eq(2)

      count = session.render_session_event_public(query_text_ev, count)
      expect(count).to eq(3)

      # Tool call resets the count to 0 and renders the call.
      count = session.render_session_event_public(tool_call_ev, count)
      expect(count).to eq(0)
      expect(renderer.tool_call_requests).to eq([{"echo", JSON::Any.new("{}")}])

      # Counting resumes after the reset.
      count = session.render_session_event_public(text_ev, count)
      expect(count).to eq(1)
    end
  end
end
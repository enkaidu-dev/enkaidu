require "./function"
require "./events"
require "./response_schema"
require "./chat_inclusions"
require "./function_call"
require "./usage"
require "../sucre/mcp_types"

module LLM
  enum Conversation
    LatestFull
    LatestOuter
    SessionFull
    SessionOuter
  end

  enum Reasoning
    None
    Low
    Medium
    High
    Max
    Default

    # Ordered fallbacks when a requested reasoning level is explicitly disabled
    # in a model's `reasoning_map`. `Default` is the terminal fallback (omits
    # the wire parameter so the model uses its own default).
    def fallback_chain : Array(Reasoning)
      case self
      in .max?     then [High, Medium, Low, Default]
      in .high?    then [Medium, Low, Default]
      in .medium?  then [Low, Default]
      in .low?     then [Default]
      in .none?    then [Default]
      in .default? then [] of Reasoning
      end
    end
  end

  alias ReasoningMap = Hash(Reasoning, String?)

  class UnexpectedMCPPrompt < Exception; end

  # `Chat` is the interface module for LLM chat implementations.
  # Include this module to declare the chat API contract.
  module Chat
    # --- Readers ---
    abstract def model : String?
    abstract def system_message : String?
    abstract def reasoning : Reasoning
    abstract def streaming? : Bool
    abstract def readonly? : Bool
    abstract def debug? : Bool
    abstract def usage : Usage?
    abstract def effective_reasoning_effort : String?

    # --- Configuration ---
    abstract def with_debug
    abstract def with_session_id(sid : String)
    abstract def with_reasoning_map(map : ReasoningMap) : Reasoning
    abstract def with_reasoning_map(map : ReasoningMap, & : Reasoning, Reasoning ->) : Reasoning
    abstract def with_reasoning(effort : Reasoning) : Reasoning
    abstract def with_reasoning(effort : Reasoning, & : Reasoning, Reasoning ->) : Reasoning
    abstract def with_streaming
    abstract def with_temperature(level : Float32?)
    abstract def with_readonly
    abstract def with_model(model : String)
    abstract def with_system_message(content : String)

    # --- Tool management ---
    abstract def with_tool(function : Function) : Function?
    abstract def without_tool(function_name)
    abstract def find_tool?(name)
    abstract def each_tool_origin(& : String ->)
    abstract def each_tool(origin : String? = nil, & : Function ->)
    abstract def each_tool : Enumerable(Function)

    # --- Session operations ---
    abstract def erase_history : Nil
    abstract def import(prompt : MCP::PromptResult, emit = false, & : ChatEvent ->) : Nil
    abstract def call_tools_and_setup_ask(tool_calls : Array(FunctionCall), & : ChatEvent ->) : Int32
    abstract def re_ask(response_schema : ResponseSchema? = nil,
                         exclude_reasoning_in_history = false,
                         exclude_reasoning_skip = 0,
                         & : ChatEvent ->) : Nil
    abstract def ask(content : String,
                     attach : ChatInclusions? = nil,
                     response_schema : ResponseSchema? = nil,
                     exclude_reasoning_in_history = false,
                     exclude_reasoning_skip = 0,
                     & : ChatEvent ->) : Nil
    abstract def append_last_response_as_prompt(to : Chat, prompt_prefix : String, new_response : String) : Bool
    abstract def fork(from : Chat, exclude_last_turn = false) : Nil
    abstract def interrupt_and_rollback : Bool
    abstract def interrupt_and_cleanup(tool_cancel_message : String = "Execution cancelled by user.",
                                        final_response : String? = nil) : Bool
    abstract def save(io : IO | JSON::Builder) : Nil
    abstract def load(io : IO | String) : Nil
    abstract def squish(skip_recent_turns = 0) : Int32
    abstract def tail(num_responses = 1, & : ChatEvent ->) : Nil
    abstract def send_tail(to : Chat, num_responses = 1, filter_by_role : String? = nil) : Nil
    abstract def append_conversations(to : Chat, which : Conversation) : Bool
    abstract def extract_conversations(which : Conversation) : String?
  end
end

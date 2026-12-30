require "json"
require "option_parser"
require "uuid"

require "../llm"
require "../tools"
require "../sucre/thread_safe"
require "../sucre/repetition_tripwire"

require "./waiting"
require "./about"
require "./mcp_connection"
require "./interrupt_handler"
require "./tools/*"
require "./recorder"
require "./session_options"
require "./session_renderer"
require "./progress"

require "./session/*"

module Enkaidu
  enum PromptInterruptReason
    None
    User
    Tripwire
    Error
  end

  class InvalidSessionData < Exception; end

  class InvalidSessionQuery < Exception; end

  class UnexpectedError < Exception; end

  LLM::Connection.http_user_agent = "Enkaidu #{VERSION}"

  # The Session class manages connection setup, logging, and the processing of
  # different types of events for user queries via the command line app
  class Session
    getter recorder : Recorder
    getter renderer : SessionRenderer
    getter last_prompt_interrupt : PromptInterruptReason = PromptInterruptReason::None

    protected getter interrupt_handler : InterruptHandler
    protected getter opts : SessionOptions
    protected getter connection : LLM::Connection
    protected getter chat : LLM::Chat

    protected getter mcp_functions = [] of MCPFunction
    protected getter mcp_prompts = [] of MCPPrompt
    getter mcp_connections = [] of McpConnection

    protected getter config_prompts = [] of TemplatePrompt
    protected getter prompts_by_name = {} of String => MCPPrompt | TemplatePrompt

    protected getter system_prompts = {} of String => TemplatePrompt

    protected getter loaded_toolsets = {} of String => Tools::ToolSet
    @sub_agent_guidance : String? = nil

    # Queue of pending simulated user queries that CLI will
    # insert into the user input flow
    private getter pending_queries = [] of String

    include Session::Toolsets
    include Session::Lifecycle
    include Session::AutoLoad
    include Session::Prompts
    include Session::SystemPrompts
    include Session::McpServers
    include Session::Skills

    # Memoized skills catalog, loaded lazily on first access
    @skill_catalog : Env::SkillCatalog? = nil

    getter id = UUID.v7.to_s
    getter unique_model_name : String?

    # Be aware when forked from a parent session.
    getter parent : Session? = nil
    # Track if this is a sub-agent session
    getter? sub_agent = false

    delegate streaming?, usage, to: @chat
    delegate debug?, to: @opts
    delegate readonly?, to: @opts

    private def verify_loaded_session(io : IO?) : Nil
      if io
        # Four lines
        about = JSON.parse(io.gets.as(String))
        raise InvalidSessionData.new("Invalid or missing `about.app`") unless about["app"]? == About.me.app
        raise InvalidSessionData.new("Invalid or missing `about.version`") unless about["ver"]? == About.me.ver
      end
    end

    private def import_loaded_session(io : IO)
      mcps = NamedTuple(mcp_servers: Array(String)).from_json(io.gets.as(String))
      toolsets = NamedTuple(toolsets: Array(Hash(String, String | Array(String)))).from_json(io.gets.as(String))
      # load the toolsets
      toolsets[:toolsets].each do |toolset_spec|
        load_toolset_by(
          name: toolset_spec["name"].as(String),
          select_tools: toolset_spec["select"]?.try(&.as(Array(String))))
      end

      # load MCP servers
      mcps[:mcp_servers].each do |config_name|
        use_mcp_by(config_name)
      end

      # load chat session
      sess = io.gets.as(String)
      @chat.load(sess)
    end

    def initialize(@renderer, @opts,
                   @unique_model_name : String? = nil,
                   load_session_io : IO? = nil,
                   @interrupt_handler : InterruptHandler = InterruptHandler.new)
      # Attempt to verify the session contents
      verify_loaded_session(load_session_io)

      @recorder = Recorder.new(opts.recorder_file)

      provider_type = nil
      model_name = nil
      if unique_model_name
        if ai = opts.config.find_llm_and_model_by?(unique_model_name)
          @llm_config = ai[:llm]
          @model_config = ai[:model]
          provider_type = ai[:llm].provider
          model_name = ai[:model].model
        else
          renderer.warning_with("Unknown model '#{unique_model_name}`; using default from config.")
        end
      elsif opts.provider_type
        # options received model to use and knows the config for llm and model
        @llm_config = opts.config_for_llm
        @model_config = opts.config_for_model
      end

      setup_envs_from_config
      llm_conn = if provider_name = provider_type || opts.provider_type
                   LLM.connection_by(provider: provider_name, tls_cert_file: @llm_config.try(&.tls_cert_file))
                 end
      @connection = llm_conn ||
                    opts.error_and_exit_with "FATAL: Unknown provider type: #{opts.provider_type}", opts.help

      @chat = setup_chat(override_model_name: model_name)
      @renderer.streaming = chat.streaming?

      if load_session_io
        import_loaded_session(load_session_io)
      end
    end

    private def connection_provider_type
      LLM.connection_provider_label(@connection)
    end

    # Create a new session "forked" from a given `Session` to create a duplicate session.
    def initialize(fork_from : Session,
                   keep_tools = true, keep_prompts = true, keep_history = true,
                   system_prompt_name = nil, exclude_last_turn = false, @sub_agent = false,
                   @interrupt_handler : InterruptHandler = fork_from.interrupt_handler,
                   renderer : SessionRenderer? = nil,
                   model : String? = nil,
                   toolsets : Array(Env::SubAgentDefinition::ToolsetSpec)? = nil,
                   @sub_agent_guidance : String? = nil,
                   @allow_global_state : Bool? = nil,
                   @allow_shell_commands : Bool? = nil,
                   @allow_skills : Bool? = nil)
      @parent = fork_from
      @recorder = fork_from.recorder
      @opts = fork_from.opts
      @renderer = renderer || fork_from.renderer
      @connection = fork_from.connection
      @last_prompt_interrupt = fork_from.last_prompt_interrupt
      @system_prompts = fork_from.system_prompts.dup

      override_sys_prompt = if system_prompt_name
                              render_system_prompt(system_prompt_name)
                            end

      @unique_model_name = fork_from.unique_model_name
      @llm_config = fork_from.llm_config
      @model_config = fork_from.model_config
      resolved_model_name = if model
                              if ai = opts.config.find_llm_and_model_by?(model)
                                @unique_model_name = model
                                @llm_config = ai[:llm]
                                @model_config = ai[:model]
                                @connection = LLM.connection_by(provider: ai[:llm].provider, tls_cert_file: ai[:llm].tls_cert_file) || fork_from.connection
                                ai[:model].model
                              else
                                model
                              end
                            end
      @chat = setup_chat(override_system_prompt: override_sys_prompt,
        override_model_name: resolved_model_name || fork_from.chat.model)
      # Preserve runtime reasoning effort from parent session (e.g. if changed via `/think set`)
      chat.with_reasoning(fork_from.chat.reasoning)
      chat.fork(fork_from.chat, exclude_last_turn) if keep_history

      copy_forked_tools(fork_from, keep_tools, toolsets)
      if keep_prompts
        @mcp_prompts = fork_from.mcp_prompts.dup
        @prompts_by_name = fork_from.prompts_by_name.dup
      end
    end

    private def copy_forked_tools(fork_from : Session, keep_tools : Bool,
                                  toolsets : Array(Env::SubAgentDefinition::ToolsetSpec)?) : Nil
      if toolsets
        if keep_tools
          @mcp_functions = fork_from.mcp_functions.dup
          @mcp_connections = fork_from.mcp_connections.dup
          fork_from.chat.each_tool do |tool|
            chat.with_tool tool if @mcp_functions.any? { |func| func.name == tool.name }
          end
        end
        load_toolsets(toolsets)
      elsif keep_tools
        @mcp_functions = fork_from.mcp_functions.dup
        @mcp_connections = fork_from.mcp_connections.dup
        @loaded_toolsets = fork_from.loaded_toolsets.dup
        fork_from.chat.each_tool do |tool|
          next if @allow_global_state == false && tool.name.in?("global_state_get", "global_state_set")
          next if @allow_shell_commands == false && tool.name == "shell_command"
          next if @allow_skills == false && tool.name == "load_skill"
          chat.with_tool tool
        end
      end
    end

    # Keep track of config's LLM and Model so we can use settings when needed
    protected getter llm_config : Config::LLM?
    protected getter model_config : Config::LLM::Model?

    private def resolve_llm_and_model_config(actual_model_name : String?) : Nil
      if uname = @unique_model_name
        if ai = opts.config.find_llm_and_model_by?(uname)
          @llm_config = ai[:llm]
          @model_config = ai[:model]
          return
        end
      end

      if (opt_model = opts.config_for_model) &&
         (actual_model_name.nil? || opt_model.model == actual_model_name)
        @llm_config ||= opts.config_for_llm
        @model_config = opt_model
        return
      end

      if m = actual_model_name
        if ai = opts.config.find_llm_and_model_by_actual?(connection_provider_type, m)
          @llm_config = ai[:llm]
          @model_config = ai[:model]
          return
        end
      end

      @llm_config ||= opts.config_for_llm || opts.config.find_llm_by_provider?(connection_provider_type)
    end

    private def merged_reasoning_map : LLM::ReasoningMap
      map = LLM::ReasoningMap.new
      if llm_map = @llm_config.try(&.settings.try(&.think_map))
        map.merge!(llm_map.to_reasoning_map)
      end
      if model_map = @model_config.try(&.settings.try(&.think_map))
        map.merge!(model_map.to_reasoning_map)
      end
      map
    end

    private def configured_think_effort : LLM::Reasoning
      model_settings = @model_config.try(&.settings)
      if model_settings && model_settings.think_present?
        return model_settings.think || LLM::Reasoning::Default
      end
      if llm_think = @llm_config.try(&.settings.try(&.think))
        return llm_think
      end
      LLM::Reasoning::Default
    end

    private def configured_temperature : (Int32 | Float32)?
      model_settings = @model_config.try(&.settings)
      if model_settings && model_settings.temperature_present?
        return model_settings.temperature
      end
      llm_settings = @llm_config.try(&.settings)
      if llm_settings && llm_settings.temperature_present?
        return llm_settings.temperature
      end
      nil
    end

    private def configured_temperature_present? : Bool
      (@model_config.try(&.settings.try(&.temperature_present?)) ||
        @llm_config.try(&.settings.try(&.temperature_present?))) || false
    end

    private def configured_exclude_past_reasoning : (Bool | Int32)?
      session_settings = opts.config.session
      if session_settings && session_settings.exclude_past_reasoning_present? && !session_settings.exclude_past_reasoning.nil?
        return session_settings.exclude_past_reasoning
      end
      model_settings = @model_config.try(&.settings)
      if model_settings && model_settings.exclude_past_reasoning_present?
        return model_settings.exclude_past_reasoning
      end
      llm_settings = @llm_config.try(&.settings)
      if llm_settings && llm_settings.exclude_past_reasoning_present?
        return llm_settings.exclude_past_reasoning
      end
      nil
    end

    # Apply a reasoning effort to the session's chat, warning if the model's
    # `think_map` disables the requested level and falls back to a lower one.
    def reasoning_effort=(effort : LLM::Reasoning) : LLM::Reasoning
      chat.with_reasoning(effort) do |requested, actual|
        model_label = chat.model || "current model"
        renderer.warning_with(
          "Thinking effort '#{requested.to_s.downcase}' is not supported by #{model_label}; using '#{actual.to_s.downcase}' instead.")
      end
    end

    # Helper to setup the Chat's initial config
    private def setup_chat(override_system_prompt : String? = nil,
                           override_model_name : String? = nil)
      active_model = override_model_name || opts.model_name
      resolve_llm_and_model_config(active_model)

      connection.new_chat do
        unless active_model.nil?
          with_model active_model
          renderer.info_with("Using model #{active_model} over #{connection.protocol} protocol")
        end
        with_debug if opts.debug?
        with_streaming if opts.stream?
        with_readonly if readonly?
        with_session_id id
        with_system_message system_prompt(override_system_prompt)

        rmap = merged_reasoning_map
        with_reasoning_map(rmap) unless rmap.empty?

        initial_think = configured_think_effort
        with_reasoning(initial_think) do |requested, actual|
          model_label = model || "current model"
          renderer.warning_with(
            "Thinking effort '#{requested.to_s.downcase}' is not supported by #{model_label}; using '#{actual.to_s.downcase}' instead.")
        end

        if configured_temperature_present?
          begin
            with_temperature(configured_temperature.try(&.to_f32))
          rescue ex
            renderer.warning_with("Unable to set temperature for #{model}: #{ex.message}")
          end
        end
      end
    end

    def exclude_past_reasoning? : Bool
      case value = configured_exclude_past_reasoning
      when Nil  then false
      when Bool then value
      else           !value.negative?
      end
    end

    # Return based on session override, or model settings
    def exclude_past_reasoning_from : Int32
      case value = configured_exclude_past_reasoning
      when Nil   then -1
      when Int32 then value.negative? ? -1 : value
      when false then -1
      else            0
      end
    end

    # Return depth of sub-agents; in effect returns the number of
    # sub agents in the parent chain, including self
    def sub_agent_depth
      depth = 0
      session = self
      while session
        depth += 1 if session.sub_agent?
        session = session.parent
      end
      depth
    end

    # Return based on model settings, if any. Nil means
    # default for server.
    def temperature : Float32?
      configured_temperature.try(&.to_f32)
    end

    # Return based on session override
    def allow_tool_discovery? : Bool
      opts.config.session.try(&.allow_tool_discovery?) || false
    end

    # Return based on session override
    def allow_sub_agents? : Bool
      opts.config.session.try(&.allow_sub_agents?) || false
    end

    # Return based on session override
    def allow_global_state? : Bool
      case @allow_global_state
      when Bool then @allow_global_state.as(Bool)
      else           opts.config.session.try(&.allow_global_state?) || false
      end
    end

    # Return based on session override
    def allow_shell_commands? : Bool
      case @allow_shell_commands
      when Bool then @allow_shell_commands.as(Bool)
      else           opts.config.session.try(&.allow_shell_commands?) || false
      end
    end

    # Return based on session override
    def repetition_tripwire? : Bool
      case value = opts.config.session.try(&.repetition_tripwire?)
      when Bool then value
      else           true
      end
    end

    getter text_tripwire = RepetitionTripwire.new
    getter reasoning_tripwire = RepetitionTripwire.new

    private def reset_tripwires : Nil
      text_tripwire.reset
      reasoning_tripwire.reset
    end

    # Load the selected LLM's environment variable values into
    # `ENV`; call this method before initializing an LLM connection
    private def setup_envs_from_config
      return unless env = (@llm_config || opts.config_for_llm).try(&.env)
      env.each do |name, value|
        ENV[name] = value
      end
    end

    private SYSPROMPT_TOOL_DISCOVERY = <<-EMPOWERED
      <empowered>
      * If you need tools to solve a task, REMEMBER to look up and install them using the following tools _since not all tools are pre-installed_:
        - `list_installable_tools` to find available tools.
        - `install_tools` to activate tools
      </empowered>
      EMPOWERED

    private SYSPROMPT_SUB_AGENT_COMMON = <<-AGENTCOMMON
      Spawn when:
      - Task is self-contained (prompt + paths/URLs/tools suffice) -> CLEAN sub-agent, no history.
      - Task needs prior session context -> distill 2-4 key facts into the prompt first; attach full history only if that fails.
      - Task would read/generate more than ~5K tokens of intermediate content -> spawn; have it write files, return a summary.
      - Several independent tasks -> spawn in parallel.

      Otherwise: keep it local.

      Rules:
      - Pass work by reference (paths/URLs), never by value.
      - Sub-agent returns only a conclusion (summary, verdict, or file path) - never raw dumps.
      - One sub-agent, one scoped task.
      </agentic>
      AGENTCOMMON

    private SYSPROMPT_SUB_AGENT_ALLOWED_V3 = <<-AGENTIC3
      <agentic>
      You have a small context window. Guard it: offload work volume to sub-agents, keep only conclusions.

      #{SYSPROMPT_SUB_AGENT_COMMON}
      AGENTIC3

    private SYSPROMPT_YOU_ARE_SUB_AGENT_V1 = <<-SUBAGENTIC1
      <agentic>
      You are a sub-agent running with a separate session.

      Do not spawn further sub-agents UNLESS you determine after investigation that you need to
      break down your work into smaller tasks to avoid overrunning your context window.

      #{SYSPROMPT_SUB_AGENT_COMMON}
      SUBAGENTIC1

    private SYSPROMPT_GLOBAL_STATE = <<-STATEFUL
      <stateful>
      * Set and get global state using key/value pairs that can be grouped under namespaces using the `set_global_state` and `get_global_state` tools.
      * Use the global state for
        - tracking progress with iterative tasks, or
        - communicating between agents, turns, and/or sessions
      </stateful>
      STATEFUL

    private SYSPROMPT_SKILLS = <<-SKILLS
      Skills are reusable instruction documents that carry detailed guidance for specific tasks or domains. Only load a skill when it is relevant to the current task; its full instructions arrive only on demand.
      SKILLS

    private SYSPROMPT_WEBUI = <<-WEBUI
      <web-ui>
      You are presenting via a graphical UI. Please consider the following iff the user asks for:
      - Tabulated data: generate in CSV format within a code fence unless the user asks for a different format.
      - Charts: generate in Vega-lite JSON format within a code fence unless the user asks for a different format.
      - Diagrams: generate Mermaid diagrams for flow, sequence, and other applicable diagrams unless the user asks for a different format.
      - DO NOT write data, charts, or diagrams to a file unless asked to do so.
      </web-ui>
      WEBUI

    # Re-render the system prompt from the current profile/config state and
    # apply it to this session's chat, so that runtime changes (e.g. a
    # refreshed skill or sub-agent catalog) take effect without restarting
    # the session.
    def refresh_system_message : Nil
      @chat.with_system_message(system_prompt(nil))
    end

    private def system_prompt(override_system_prompt : String?)
      <<-WRAPPED
        You are Enkaidu, a capable assistant with tool calling and the ability to handle complex requests with planning and consideration.
        <attitude>
        * Keep a natural, conversational tone and use minimal formatting - no bold, no headers, no lists - unless the user explicitly asks or the content is multi-faceted.
        * Never use emojis unless requested, and even then only judiciously.
        </attitude>
        <planner>
        * Plan what it will take to answer a question or complete a task.
        * When a user poses a multi-part question, limit yourself to one question per response
        * Resolve each question before asking follow-ups.
        * Proceed with the plan unless the plan is complicated and warrants user feedback.
        </planner>
        <cooperative>
        * After thinking through a problem present your conclusion briefly so the user stays connected.
        </cooperative>
        #{if allow_sub_agents?
            if sub_agent?
              SYSPROMPT_YOU_ARE_SUB_AGENT_V1
            else
              SYSPROMPT_SUB_AGENT_ALLOWED_V3
            end
          end}#{if sub_agent? && (guidance = @sub_agent_guidance) && !guidance.empty?
                  "\n<subagent-guidance>\n#{guidance.strip}\n</subagent-guidance>"
                end}#{if allow_sub_agents? && !opts.profile.sub_agents.empty?
                        "\n#{opts.profile.sub_agents.to_prompt_xml}"
                      end}#{if allow_global_state?
                              SYSPROMPT_GLOBAL_STATE
                            end}#{skills_system_prompt_section}#{if allow_tool_discovery?
                                                                   SYSPROMPT_TOOL_DISCOVERY
                                                                 end}#{if opts.webui?
                                                                         SYSPROMPT_WEBUI
                                                                       end}#{if prompt = override_system_prompt
                                                                               "\n<additional-guidance>\n#{prompt.strip}\n</additional-guidance>"
                                                                             end}
        WRAPPED
    end

    private macro m_process_and_record_ask_event(event, prev_event)
      interrupt_handler.check!
      recorder.if_recording? do |io|
        io.puts "," if ix.positive?
        io.puts {{ event }}.to_json
      end
      case type = {{ event }}[:type]
      when LLM::Event::Done
        detect_text_ending(type, prev_event)
      else
        ix += 1
        process_event({{ event }}, {{ prev_event }}) do |tool_call|
          tools << tool_call
        end
      end
    end

    private def detect_text_ending(curr_event_type, prev_event) : Nil
      return unless streaming?

      prev_type = prev_event.try(&.[:type])
      return unless curr_event_type != prev_type

      # When starting to handle a new event, check if the last event is something
      # we need to close off; in particular, text and reasoning events when streaming.
      case prev_type
      when LLM::Event::ReasoningEvent
        renderer.llm_text("", reasoning: true, ending: true)
      when LLM::Event::Text
        renderer.llm_text("", reasoning: false, ending: true)
      end
    end

    # Process the given event and yield tool call if any
    protected def process_event(event, prev_event, &) : Nil
      type = event[:type]
      return if type.debug_event?

      # Handle text/reasoning ending detection first
      detect_text_ending(type, prev_event)

      case type
      when LLM::Event::ToolCallRequested
        yield LLM::FunctionCall.from_json(event[:content])
      when LLM::Event::CallingTool
        renderer.llm_tool_call(
          name: event[:content].dig("name").as_s,
          args: event[:content].dig("arguments"))
      when LLM::Event::ReasoningEvent
        handle_reasoning_event(event, prev_event)
      when LLM::Event::Text
        handle_text_event(event, prev_event)
      when .warn_event?
        handle_warn_event(type, event)
      end
    end

    private def handle_reasoning_event(event, prev_event) : Nil
      text = event[:content].as_s
      if repetition_tripwire? && !text.empty?
        reasoning_tripwire << text
        if reasoning_tripwire.tripped?
          trip_msg = reasoning_tripwire.trip.try(&.message) || "Reasoning loop detected"
          raise InterruptHandler::TripwireInterruptError.new("Repetition tripwire tripped: #{trip_msg}")
        end
      end
      if streaming?
        renderer.llm_text(text,
          reasoning: true, starting: prev_event.try(&.[:type]) != event[:type])
      else
        renderer.llm_text_block(text, reasoning: true)
      end
    end

    private def handle_text_event(event, prev_event) : Nil
      text = event[:content].as_s
      if repetition_tripwire? && !text.empty?
        text_tripwire << text
        if text_tripwire.tripped?
          trip_msg = text_tripwire.trip.try(&.message) || "Repetition loop detected"
          raise InterruptHandler::TripwireInterruptError.new("Repetition tripwire tripped: #{trip_msg}")
        end
      end
      if streaming?
        renderer.llm_text(text,
          reasoning: false, starting: prev_event.try(&.[:type]) != event[:type])
      else
        renderer.llm_text_block(text, reasoning: false)
      end
    end

    private def handle_warn_event(type, event) : Nil
      case type
      when LLM::Event::WarnTooManyRequestsDelay
        renderer.warning_with(Waiting::QUOTES.sample)
      when LLM::Event::WarnUnknownToolCall
        tool_name = event[:content].dig("name").as_s
        renderer.llm_error(event, message: "The tool `#{tool_name}` is not installed.")
      else
        renderer.llm_error(event)
      end
    end

    private def report_time_taken(prefix = nil, &)
      tm_start = Time.utc
      yield
      tm_taken = Time.utc - tm_start
      renderer.time_elapsed(tm_taken, prefix)
    end

    # Perform tool calls and subsequent events repeatedly until
    # no more tool calls remain
    private def consume_tool_calls_sync(tools : Array(LLM::FunctionCall), progress,
                                        response_json_schema : LLM::ResponseSchema? = nil)
      prev_event = nil
      begin
        until tools.empty?
          interrupt_handler.check!
          calls = tools
          tools = [] of LLM::FunctionCall
          ix = 0
          # Invoke the tool calls first since we
          # cannot do this concurrently since tool calls can prompt user for input
          ncalls = chat.call_tools_and_setup_ask(calls) do |event|
            m_process_and_record_ask_event(event, prev_event)
            prev_event = event unless event[:type].debug_event?
          ensure
            detect_text_ending(nil, prev_event)
          end
          interrupt_handler.check!
          if ncalls.positive?
            # Hand over to the LLM to process the tool call responses
            prev_event = nil
            progress.label = "Processing"
            progress.start
            begin
              chat.re_ask(response_schema: response_json_schema) do |event|
                check_and_show_progress(event, progress)
                m_process_and_record_ask_event(event, prev_event)
                prev_event = event
              end
            ensure
              detect_text_ending(nil, prev_event)
            end
          end
        end
      end
    end

    def with_progress(label : String, &)
      progress = Progress.new(label, interrupt_handler: interrupt_handler)
      progress.start
      begin
        yield progress
      ensure
        progress.stop
      end
    end

    private def track_and_time(label, &)
      progress = Progress.new(label, interrupt_handler: interrupt_handler)
      report_time_taken(prefix: "Total ") do
        progress.start
        yield progress
      ensure
        progress.stop
      end
    end

    protected def check_and_show_progress(event, progress)
      case event[:type]
      when .receiving_tool_call?
        progress.label = "Receiving #{event[:content]}(~)"
        progress.start
      when .warn_too_many_requests_delay?
        progress.label = "Waiting"
        progress.start
      else
        progress.stop
      end
    end

    # Re-query LLM using current session history
    private def re_ask_sync(response_json_schema : LLM::ResponseSchema? = nil)
      @last_prompt_interrupt = PromptInterruptReason::None
      interrupt_handler.begin_turn
      reset_tripwires
      recorder << "["
      # ask and handle the initial query and its events
      track_and_time("Engaging") do |progress|
        tools = [] of LLM::FunctionCall
        ix = 0
        prev_event = nil
        begin
          chat.re_ask(response_schema: response_json_schema,
            exclude_reasoning_in_history: exclude_past_reasoning?) do |event|
            check_and_show_progress(event, progress)
            m_process_and_record_ask_event(event, prev_event)
            prev_event = event
          end
        ensure
          detect_text_ending(nil, prev_event)
        end
        consume_tool_calls_sync(tools, progress, response_json_schema)
      rescue ex : InterruptHandler::TripwireInterruptError
        @last_prompt_interrupt = PromptInterruptReason::Tripwire
        renderer.warning_with("[#{ex.message}]")
        chat.interrupt_and_cleanup(
          tool_cancel_message: InterruptHandler::DEFAULT_CANCEL_MSG,
          final_response: "[#{ex.message}]"
        )
      rescue ex : InterruptHandler::UserInterruptError
        @last_prompt_interrupt = PromptInterruptReason::User
        renderer.warning_with("[#{ex.message}]")
        chat.interrupt_and_cleanup(
          tool_cancel_message: InterruptHandler::DEFAULT_CANCEL_MSG,
          final_response: "[#{ex.message}]"
        )
      rescue ex
        @last_prompt_interrupt = PromptInterruptReason::Error
        notify_unexpected_connection_error(ex)
        chat.interrupt_and_cleanup(
          tool_cancel_message: InterruptHandler::DEFAULT_CANCEL_MSG,
          final_response: "[Unexpected error: #{ex.message}]"
        )
      end
    ensure
      interrupt_handler.end_turn
      recorder << "]"
    end

    private SPINNER = ['|', '/', '-', '\\']

    private def spinner(count)
      SPINNER[count % SPINNER.size]
    end

    private def notify_unexpected_connection_error(ex)
      renderer.error_with("\rUnexpected error, try your prompt again: #{ex}")
    end

    # Query LLM using a prompt and optional attachments
    def ask_sync(query, attach : LLM::ChatInclusions? = nil,
                 response_json_schema : LLM::ResponseSchema? = nil,
                 render_query = false)
      @last_prompt_interrupt = PromptInterruptReason::None
      interrupt_handler.begin_turn
      reset_tripwires
      recorder << "["
      track_and_time("Engaging") do |progress|
        tools = [] of LLM::FunctionCall
        ix = 0
        prev_event = nil
        # ask and handle the initial query and its events
        renderer.user_query_text(query) if render_query
        # Run the chat query
        begin
          chat.ask(query,
            attach: attach,
            response_schema: response_json_schema,
            exclude_reasoning_in_history: exclude_past_reasoning?,
            exclude_reasoning_skip: exclude_past_reasoning_from) do |event|
            check_and_show_progress(event, progress)
            m_process_and_record_ask_event(event, prev_event)
            prev_event = event
          end
        ensure
          detect_text_ending(nil, prev_event)
        end
        consume_tool_calls_sync(tools, progress, response_json_schema)
      end
    rescue ex : InterruptHandler::TripwireInterruptError
      @last_prompt_interrupt = PromptInterruptReason::Tripwire
      renderer.warning_with("[#{ex.message}]")
      chat.interrupt_and_cleanup(
        tool_cancel_message: InterruptHandler::DEFAULT_CANCEL_MSG,
        final_response: "[#{ex.message}]"
      )
    rescue ex : InterruptHandler::UserInterruptError
      @last_prompt_interrupt = PromptInterruptReason::User
      renderer.warning_with("[#{ex.message}]")
      chat.interrupt_and_cleanup(
        tool_cancel_message: InterruptHandler::DEFAULT_CANCEL_MSG,
        final_response: "[#{ex.message}]"
      )
    rescue ex
      @last_prompt_interrupt = PromptInterruptReason::Error
      notify_unexpected_connection_error(ex)
      chat.interrupt_and_cleanup(
        tool_cancel_message: InterruptHandler::DEFAULT_CANCEL_MSG,
        final_response: "[Unexpected error: #{ex.message}]"
      )
    ensure
      interrupt_handler.end_turn
      recorder << "]"
    end

    def append_last_response_as_prompt(to : Session, prompt_prefix : String, new_response : String) : Bool
      chat.append_last_response_as_prompt(to: to.chat, prompt_prefix: prompt_prefix, new_response: new_response)
    end

    def append_conversations(to : Session, which : LLM::Conversation)
      chat.append_conversations(to: to.chat, which: which)
    end

    def transfer_tail_chats(to : Session, num = 1, filter_by_role : String? = nil)
      chat.send_tail(to: to.chat, num_responses: num, filter_by_role: filter_by_role)
    end

    def queue_query(query)
      input = query.strip
      return if input.empty?

      pending_queries << input
    end

    def take_pending_queries : Array(String)?
      return if pending_queries.empty?

      hold_queries = pending_queries
      @pending_queries = [] of String
      hold_queries
    end
  end
end

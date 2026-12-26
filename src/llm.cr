require "./llm/local_function"
require "./llm/connection"
require "./llm/function_call"
require "./llm/events"
require "./llm/protocol_kind"
require "./llm/providers/azure_openai"
require "./llm/providers/azure_foundry"
require "./llm/providers/google_ai_studio"
require "./llm/providers/ollama"

module LLM
  # Development use; set to `true` to trace HTTP
  TRACE = false

  protected def self.show_error_trace(ex : Exception, data_label : String, data)
    msg = <<-ERROR
      ~~~{ unexpected - please report }~~~
      #{ex.inspect_with_backtrace}
      ~~~{ #{data_label} }~~~~~
      #{data}
      ~~~~~~~~~~~~~~~~~~~~
      ERROR
    STDERR.puts msg.colorize(:magenta)
  end

  # Returns an instance of a provider-specific `LLM::Connection`, for known `provider` (one of
  # `openai`, `ollama`, `azure_openai`, or `google_ai_studio`) or `nil` if unknown.
  def self.connection_by(provider : String, tls_cert_file : String? = nil) : Connection?
    conn = case provider
           when "openai"                  then OpenAI::Connection.new
           when "openai:responses"        then OpenAI::Connection.new(LLM::ProtocolKind::Responses)
           when "ollama"                  then Ollama::Connection.new
           when "ollama:responses"        then Ollama::Connection.new(LLM::ProtocolKind::Responses)
           when "azure_foundry"           then AzureFoundry::Connection.new
           when "azure_foundry:responses" then AzureFoundry::Connection.new(LLM::ProtocolKind::Responses)
           when "azure_openai"            then AzureOpenAI::Connection.new
           when "google_ai_studio"        then GoogleAIStudio::Connection.new
           end
    conn.try &.tls_cert_file = tls_cert_file
    conn
  end

  # Returns the provider label for the given connection instance
  def self.connection_provider_label(connection : Connection) : String
    protocol = ":responses" if connection.protocol.responses?
    case connection
    when LLM::Ollama::Connection       then "ollama#{protocol}"
    when LLM::AzureFoundry::Connection then "azure_foundry#{protocol}"
    when LLM::AzureOpenAI::Connection  then "azure_openai"
    when GoogleAIStudio::Connection    then "google_ai_studio"
    when LLM::OpenAI::Connection       then "openai#{protocol}" # keep last since above are subclasses
    else
      raise Error.new("Unknown connection implementation: #{connection.class}")
    end
  end
end

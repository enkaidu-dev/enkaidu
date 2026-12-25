require "colorize"
require "crinja"

require "../config"
require "../env"

module Enkaidu
  # Defines a templated prompt that can be invoked with arguments as well as
  # system and profile properties.
  #
  # - Arguments are available with the `arg.` prefix
  # - Profile variables are available with the `var.` prefix
  # - System properties are available via the `sys.` prefix
  class TemplatePrompt
    protected getter cli : Session
    getter origin : String

    class Argument < Config::Prompt::Arg
      getter name : String

      def initialize(@name, arg)
        @description = arg.description
      end
    end

    CRINJA_ENV = begin
      env = Crinja.new
      env.config.autoescape = Crinja::Config::Autoescape::DISABLED
      env.context.autoescape = false
      env
    end

    getter arguments = [] of Argument
    getter description : String
    getter name : String
    @template : Crinja::Template

    def initialize(@name, prompt : Config::Prompt, @cli, @origin = "Enkaidu/Config")
      @description = prompt.description
      @template = CRINJA_ENV.from_string(prompt.template)
      prompt.arguments.try(&.each { |arg_name, arg| arguments << Argument.new(arg_name, arg) })
    end

    def initialize(@name, sys_prompt : Config::SystemPrompt, @cli, @origin = "Enkaidu/Config")
      @description = sys_prompt.description || "(A system prompt)"
      @template = CRINJA_ENV.from_string(sys_prompt.template)
    end

    def render(args : Hash(String, String)? = nil, profile : Env::Profile? = nil) : String
      ctx = {
        "arg" => args || ({} of String => String),
        "var" => profile.try(&.variables) || ({} of String => String),
        "sys" => Env::SYSTEM_PROPERTIES,
      } of String => Crinja::Value | Hash(String, String) | Hash(String, String | Array(String) | Hash(String, String | Array(String)))

      @template.render(ctx)
    end
  end
end

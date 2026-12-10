require "./style_sheet"
require "./input_reader"
require "../session_renderer"

module Enkaidu::Console
  class Prompter
    def initialize(@styler : StyleApplicator)
    end

    private def fmt(style, text)
      @styler.fmt(style, text)
    end

    # Internal input for prompt args
    private def input
      @input ||= InputReader.new("> ", styler: @styler)
    end

    # Prompt the user with an allow once / allow / deny request for security confirmation
    # by presenting the `description` followed by the `subject` of the question.
    # The renderer should further emphasize the `subject` when presenting the question.
    def ask_permission(description,
                       subject : String | Array(String),
                       caution : String? = nil,
                       banner : SessionRenderer::Banner? = nil) : SessionRenderer::Permission
      render_banner(banner) if banner
      puts fmt(:confirm_question, "  CONFIRM: #{description}\n")
      subjects = if subject.is_a? String
                   [subject]
                 else
                   subject # already array
                 end
      subjects.each do |str|
        puts fmt(:confirm_content, "  > #{str}")
      end

      puts
      puts fmt(:confirm_question, "  #{caution}\n") if caution
      print fmt(:confirm_question, permission_options)
      response = STDIN.raw &.read_char
      puts fmt(:confirm_input, response.to_s)

      SessionRenderer::Permission.new(
        approved: ['a', 'A'].includes?(response),
        remember: ['A', 'D'].includes?(response),
      )
    end

    private def permission_options : String
      String.build do |io|
        io << "  ("
        io << fmt(:confirm_hotkey, "d") << ')' << "eny / ("
        io << fmt(:confirm_hotkey, "a") << ')' << "llow / Always ("
        io << fmt(:confirm_hotkey, "D") << ')' << "eny / Always ("
        io << fmt(:confirm_hotkey, "A") << ')' << "llow [d/a/D/A] "
      end
    end

    private def render_banner(banner : SessionRenderer::Banner)
      style = banner.safe? ? :confirm_banner_safe : :confirm_banner_unsafe
      msg = banner.message
      bar = "─" * msg.size
      puts fmt(style, <<-BANNER)
        ┌#{bar}┐
        │#{msg}│
        └#{bar}┘
        BANNER
    end

    private def render_question(description, subject : String | Array(String), banner : SessionRenderer::Banner?)
      render_banner(banner) if banner

      puts fmt(:confirm_question, "  APPROVE: #{description}\n")
      subjects = if subject.is_a? String
                   [subject]
                 else
                   subject # already array
                 end
      subjects.each do |str|
        puts fmt(:confirm_content, "  > #{str}")
      end
    end

    # Prompt the user with a confirmation request for security confirmation
    # by presenting the `description` followed by the `subject` of the question.
    # The renderer should further emphasize the `subject` when presenting the question.
    # @return True to confirm, false otherwise.
    def ask_confirmation?(description, subject : String | Array(String),
                          banner : NamedTuple(safe: Bool, message: String)? = nil) : Bool
      render_question(
        description,
        subject,
        banner ? SessionRenderer::Banner.new(safe: banner[:safe], message: banner[:message]) : nil)
      puts

      puts fmt(:confirm_question, "  Please review carefully for any operations that could adversely affect your system.\n")
      print fmt(:confirm_question, "  Allow? [y/N] ")
      response = STDIN.raw &.read_char
      puts fmt(:confirm_input, response.to_s)

      ['y', 'Y'].includes?(response)
    end

    # Show parameter input prompt, and either present value if any or
    # ask for value
    private def ask_param_input(name, description, value)
      text = if description
               "    #{name} [#{description}] :"
             else
               "    #{name} : "
             end
      puts fmt(:prompt_question, text)
      input.label = fmt(:prompt_input, "    > ")
      if value
        input.prompt(STDOUT, 0, true)
        puts fmt(:prompt_auto_input, value)
      else
        value = input.read_next
      end
      value
    end

    private def ask_prompt_inputs(prompt, params : Hash? = nil) : Hash(String, String)
      text = <<-PREFIX
        #{prompt.description}

        PREFIX
      puts fmt(:prompt_content, text)

      arg_inputs = {} of String => String
      prompt.arguments.try &.each do |arg|
        unless (value = ask_param_input(
                 arg.name,
                 arg.description,
                 params.try(&.[arg.name]?).try(&.to_s))).nil?
          arg_inputs[arg.name] = value
        end
      end
      puts
      arg_inputs
    end

    def ask_inputs(prompt : TemplatePrompt | MCPPrompt, params : Hash? = nil) : Hash(String, String)
      case prompt
      when MCPPrompt
        ask_prompt_inputs(prompt)
      when TemplatePrompt
        ask_prompt_inputs(prompt, params)
      else
        {} of String => String
      end
    end
  end
end

require "colorize"
require "termify"

module Enkaidu::Console
  module Markdown
    private macro mdr_heading_style(prefix = "", underline = false)
      {
        bold: true,
        underline: {{ underline }},
        {% unless prefix.empty? %}
        line_prefix: "#{{{ prefix }}} ".colorize(:dark_gray).to_s,
        {% end %}
        newline_before: true, newline_after: true,
      }
    end

    # Markdown rendering stylesheet for use with Termify
    MDR_STYLESHEET = Termify::Markdown::Stylesheet.new(
      {
        :h1          => mdr_heading_style(prefix: "#"),
        :h2          => mdr_heading_style(prefix: "##"),
        :h3          => mdr_heading_style(prefix: "###"),
        :h4          => mdr_heading_style(prefix: "####"),
        :h5          => mdr_heading_style(prefix: "----"),
        :h6          => mdr_heading_style(underline: true),
        "code_block" => {
          highlight_theme: "catppuccin-macchiato",
        },
        :code_inline => {fg: "cyan"},
        :html_tag    => {dim: true},
        :block_html  => {dim: true},
        :table       => {fg: "white"},
        :block_quote => {
          line_prefix: "▌ ",
          newline_before: true, newline_after: true,
        },
      },
      # Pick up styles for those elements we don't define
      merge: Termify::Markdown::Stylesheet.default
    )

    # Render Markdown to string using Termify
    def markdown_to_term(text)
      String.build do |str_io|
        Termify.render_markdown(str_io, style_sheet: MDR_STYLESHEET) do |io|
          io << text.to_s
        end
      end
    end

    private def prepare_text(help, markdown)
      markdown ? markdown_to_term(help.to_s) : help
    end

    private def md_renderer
      @md_renderer ||= Termify::Markdown::Renderer.new(
        STDOUT,
        MDR_STYLESHEET,
        on_gather: ->(event : Termify::Markdown::GatherEvent) {
          case event.phase
          when .started?
            progress.label = case event.kind
                             in .table?      then "Receiving table"
                             in .code_block? then "Receiving code"
                             end
            progress.start
          when .finished?
            progress.stop
          end
        }
      )
    end
  end
end

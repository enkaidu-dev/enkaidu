require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

Spectator.describe Enkaidu::TemplatePrompt do
  include EnkaiduSessionWiretapHelpers

  let(session) do
    renderer = EnkaiduWiretapTestRenderer.new
    options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
    EnkaiduWiretapTestSession.new(renderer, options)
  end

  describe "initialization" do
    it "parses a Config::Prompt with arguments" do
      prompt_cfg = Enkaidu::Config::Prompt.from_yaml(<<-YAML)
        description: "Test prompt"
        template: "Hello {{ arg.name }}"
        arguments:
          name:
            description: "Name to greet"
      YAML

      tp = Enkaidu::TemplatePrompt.new("greet", prompt_cfg, session)
      expect(tp.name).to eq("greet")
      expect(tp.description).to eq("Test prompt")
      expect(tp.origin).to eq("Enkaidu/Config")
      expect(tp.arguments.size).to eq(1)
      expect(tp.arguments[0].name).to eq("name")
      expect(tp.arguments[0].description).to eq("Name to greet")
    end

    it "parses a Config::SystemPrompt with default description" do
      sys_cfg = Enkaidu::Config::SystemPrompt.from_yaml(<<-YAML)
        template: "System: {{ sys.os }}"
      YAML

      tp = Enkaidu::TemplatePrompt.new("sys_test", sys_cfg, session, origin: "Custom")
      expect(tp.name).to eq("sys_test")
      expect(tp.description).to eq("(A system prompt)")
      expect(tp.origin).to eq("Custom")
    end
  end

  describe "#render" do
    it "interpolates arg, var, and sys properties" do
      sys_key = Enkaidu::Env::SYSTEM_PROPERTIES.keys.first
      prompt_cfg = Enkaidu::Config::Prompt.from_yaml(<<-YAML)
        description: "Greeting"
        template: "Hi {{ arg.user }}, project={{ var.project }}, sys={{ sys.#{sys_key} }}"
      YAML

      profile = Enkaidu::Env::Profile.new(Dir.tempdir, session.renderer, quiet: true)
      profile.variables["project"] = "enkaidu"

      tp = Enkaidu::TemplatePrompt.new("greet", prompt_cfg, session)
      rendered = tp.render(args: {"user" => "Alice"}, profile: profile)

      expect(rendered).to eq("Hi Alice, project=enkaidu, sys=#{Enkaidu::Env::SYSTEM_PROPERTIES[sys_key]}")
    end

    it "renders when args and profile are nil" do
      prompt_cfg = Enkaidu::Config::Prompt.from_yaml(<<-YAML)
        description: "Fallback"
        template: "Hello {{ arg.user | default('World') }}!"
      YAML

      tp = Enkaidu::TemplatePrompt.new("fallback", prompt_cfg, session)
      expect(tp.render).to eq("Hello World!")
    end

    it "does not HTML-escape special characters" do
      prompt_cfg = Enkaidu::Config::Prompt.from_yaml(<<-YAML)
        description: "Raw"
        template: "Code: {{ arg.snippet }} & <tag>"
      YAML

      tp = Enkaidu::TemplatePrompt.new("raw", prompt_cfg, session)
      rendered = tp.render(args: {"snippet" => "a < b && \"c\" > d"})

      expect(rendered).to eq("Code: a < b && \"c\" > d & <tag>")
    end

    it "supports Jinja2 control structures" do
      prompt_cfg = Enkaidu::Config::Prompt.from_yaml(<<-YAML)
        description: "Loop"
        template: "{% for item in var.items %}[{{ item }}]{% endfor %}"
      YAML

      profile = Enkaidu::Env::Profile.new(Dir.tempdir, session.renderer, quiet: true)
      profile.variables["items"] = ["one", "two"]

      tp = Enkaidu::TemplatePrompt.new("loop", prompt_cfg, session)
      expect(tp.render(profile: profile)).to eq("[one][two]")
    end

    it "warns once with all undefined variables when rendering undefined values" do
      prompt_cfg = Enkaidu::Config::Prompt.from_yaml(<<-YAML)
        description: "Undefined"
        template: "Hello {{ arg.missing }}, {{ var.missing_var }}, and {{ arg.missing }}!"
      YAML

      tp = Enkaidu::TemplatePrompt.new("undef_test", prompt_cfg, session)
      rendered = tp.render

      expect(rendered).to eq("Hello , , and !")
      warnings = session.renderer.as(EnkaiduWiretapTestRenderer).warnings
      expect(warnings).to eq(["Template 'undef_test' referenced undefined variable(s): arg.missing, var.missing_var"])
    end

    it "does not warn when undefined variables are handled by default filter" do
      prompt_cfg = Enkaidu::Config::Prompt.from_yaml(<<-YAML)
        description: "Defaulted"
        template: "Hello {{ word | default('world') }}!"
      YAML

      tp = Enkaidu::TemplatePrompt.new("default_test", prompt_cfg, session)
      rendered = tp.render

      expect(rendered).to eq("Hello world!")
      warnings = session.renderer.as(EnkaiduWiretapTestRenderer).warnings
      expect(warnings).to be_empty
    end
  end
end

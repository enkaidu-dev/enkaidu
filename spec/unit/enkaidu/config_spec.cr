require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

Spectator.describe Enkaidu::Config do
  describe ".from_yaml" do
    it "parses cordon workspace using_crystal as UsingCrystal" do
      yaml = <<-YAML
        cordon:
          mode: commands
          workspace:
            using_crystal:
              shared_cache_path: /tmp/crystal-cache
        YAML

      config = Enkaidu::Config.from_yaml(yaml)
      expect(config.cordon).not_to be_nil
      cordon = config.cordon.not_nil!
      expect(cordon.mode).to eq(Enkaidu::ProfileConfig::Cordon::Mode::COMMANDS)
      expect(cordon.workspace).not_to be_nil
      workspace = cordon.workspace.not_nil!
      using_crystal = workspace.using_crystal.as(Enkaidu::ProfileConfig::Cordon::Workspace::UsingCrystal)
      expect(using_crystal.shared_cache_path).to eq("/tmp/crystal-cache")
    end

    it "parses llms and converts ThinkMap to LLM::ReasoningMap" do
      yaml = <<-YAML
        llms:
          openai:
            provider: openai
            models:
              - name: gpt-5
                model: gpt-5-2025
                settings:
                  think: high
                  think_map:
                    low: low-wire
                    high: high-wire
                    max: ~
        YAML

      config = Enkaidu::Config.from_yaml(yaml)
      expect(config.find_llm_and_model_by?("gpt-5")).not_to be_nil
      found = config.find_llm_and_model_by?("gpt-5").not_nil!
      expect(found[:llm].provider).to eq("openai")
      expect(found[:model].model).to eq("gpt-5-2025")

      expect(found[:model].settings).not_to be_nil
      settings = found[:model].settings.not_nil!
      expect(settings.think).to eq(LLM::Reasoning::High)
      expect(settings.think_map).not_to be_nil
      rmap = settings.think_map.not_nil!
      reasoning_map = rmap.to_reasoning_map
      expect(reasoning_map[::LLM::Reasoning::Low]).to eq("low-wire")
      expect(reasoning_map[::LLM::Reasoning::High]).to eq("high-wire")
      expect(reasoning_map[::LLM::Reasoning::Max]).to be_nil
      expect(reasoning_map.has_key?(::LLM::Reasoning::Max)).to be_true
    end

    it "parses optional tls_cert_file on llms entries" do
      yaml = <<-YAML
        llms:
          local_tls:
            provider: openai
            tls_cert_file: /etc/ssl/certs/local-llm.pem
            models:
              - name: local-model
                model: llama3
          default_tls:
            provider: openai
            models:
              - name: remote-model
                model: gpt-5
        YAML

      config = Enkaidu::Config.from_yaml(yaml)
      local = config.find_llm_and_model_by?("local-model").not_nil!
      expect(local[:llm].tls_cert_file).to eq("/etc/ssl/certs/local-llm.pem")

      remote = config.find_llm_and_model_by?("remote-model").not_nil!
      expect(remote[:llm].tls_cert_file).to be_nil
    end

    it "finds llms and models by actual name, provider, and mcp_server by url" do
      yaml = <<-YAML
        llms:
          local:
            provider: ollama
            models:
              - name: llama
                model: llama3.2:latest
        mcp_servers:
          docs:
            url: http://localhost:8080/mcp
        YAML

      config = Enkaidu::Config.from_yaml(yaml)
      expect(config.find_llm_by_provider?("ollama")).not_to be_nil
      expect(config.find_llm_by_provider?("missing")).to be_nil

      expect(config.find_llm_model_by_actual?("ollama", "llama3.2:latest")).not_to be_nil
      model = config.find_llm_model_by_actual?("ollama", "llama3.2:latest").not_nil!
      expect(model.name).to eq("llama")
      expect(config.find_llm_model_by_actual?("ollama", "nope")).to be_nil

      expect(config.find_mcp_server_by_url?("http://localhost:8080/mcp")).to eq("docs")
      expect(config.find_mcp_server_by_url?("http://localhost:9999/mcp")).to be_nil
    end
  end

  describe ".find_config_file" do
    it "returns nil when no config file exists" do
      dir = File.tempname("enkaidu_cfg_empty")
      Dir.mkdir_p(dir)
      begin
        expect(Enkaidu::Config.find_config_file(Path.new(dir))).to be_nil
      ensure
        Dir.delete(dir)
      end
    end

    it "finds a single .yaml config file" do
      dir = File.tempname("enkaidu_cfg_one")
      Dir.mkdir_p(dir)
      file = Path.new(dir, "enkaidu.yaml")
      File.write(file, "session:\n  quiet: true\n")
      begin
        expect(Enkaidu::Config.find_config_file(Path.new(dir))).to eq(file)
      ensure
        File.delete(file)
        Dir.delete(dir)
      end
    end

    it "raises TooManyDefaultConfigFiles when both .yaml and .yml exist" do
      dir = File.tempname("enkaidu_cfg_two")
      Dir.mkdir_p(dir)
      f1 = Path.new(dir, "enkaidu.yaml")
      f2 = Path.new(dir, "enkaidu.yml")
      File.write(f1, "")
      File.write(f2, "")
      begin
        expect_raises(Enkaidu::TooManyDefaultConfigFiles) do
          Enkaidu::Config.find_config_file(Path.new(dir))
        end
      ensure
        File.delete(f1)
        File.delete(f2)
        Dir.delete(dir)
      end
    end
  end
  describe "session skills config" do
    let(renderer) { EnkaiduWiretapTestRenderer.new }

    it "leaves the skills section unset when the session section is absent" do
      config = Enkaidu::Config.from_yaml("session: ~")
      expect(config.session).to be_nil
      # Skills are disabled by default: no section means no allowed sources.
      session = Enkaidu::ProfileConfig::Session.new
      expect(session.skills).to be_nil
      expect(session.skills_present?).to be_false
    end

    it "leaves the skills section unset when the session section omits it" do
      config = Enkaidu::Config.from_yaml("session:\n  quiet: true\n")
      session = config.session.not_nil!
      expect(session.skills).to be_nil
      expect(session.skills_present?).to be_false
    end

    it "parses skills.allow and skills.external" do
      config = Enkaidu::Config.from_yaml(<<-YAML)
        session:
          skills:
            allow: [profile, home, external]
            external:
              - /tmp/skills
              - /opt/skills
      YAML
      session = config.session.not_nil!
      skills = session.skills.not_nil!
      expect(skills.allow).to eq(["profile", "home", "external"])
      expect(skills.allow_present?).to be_true
      expect(skills.external).to eq(["/tmp/skills", "/opt/skills"])
      expect(skills.external_present?).to be_true
      expect(skills.allow_sources).to eq([
        Enkaidu::ProfileConfig::Session::SkillSource::Profile,
        Enkaidu::ProfileConfig::Session::SkillSource::Home,
        Enkaidu::ProfileConfig::Session::SkillSource::External,
      ])
      expect(skills.unknown_allow).to be_empty
    end

    it "reports allow_sources in fixed precedence regardless of config order" do
      config = Enkaidu::Config.from_yaml("session:\n  skills:\n    allow: [external, home, profile, profile]\n")
      skills = config.session.not_nil!.skills.not_nil!
      expect(skills.allow_sources).to eq([
        Enkaidu::ProfileConfig::Session::SkillSource::Profile,
        Enkaidu::ProfileConfig::Session::SkillSource::Home,
        Enkaidu::ProfileConfig::Session::SkillSource::External,
      ])
    end

    it "reports an unknown allow flag instead of raising" do
      config = Enkaidu::Config.from_yaml("session:\n  skills:\n    allow: [profile, bogus]\n")
      skills = config.session.not_nil!.skills.not_nil!
      expect(skills.unknown_allow).to eq(["bogus"])
      expect(skills.allow_sources).to eq([
        Enkaidu::ProfileConfig::Session::SkillSource::Profile,
      ])
    end

    it "leaves allow and external unset when the section is empty" do
      config = Enkaidu::Config.from_yaml("session:\n  skills: {}\n")
      skills = config.session.not_nil!.skills.not_nil!
      expect(skills.allow).to be_nil
      expect(skills.external).to be_nil
      expect(skills.allow_sources).to be_empty
      expect(skills.unknown_allow).to be_empty
    end

    it "merges the profile skills section over the app session" do
      app = Enkaidu::Config.from_yaml(<<-YAML)
        session:
          skills:
            allow: [profile]
            external: [/tmp/app-skills]
      YAML
      profile = Enkaidu::ProfileConfig.from_yaml(<<-YAML)
        session:
          skills:
            allow: [profile, home]
      YAML
      app.merge_profile_config(profile, renderer)

      expect(app.session.not_nil!.skills.not_nil!.allow).to eq(["profile", "home"])
    end

    it "keeps app session values when the profile sets none" do
      app = Enkaidu::Config.from_yaml(<<-YAML)
        session:
          skills:
            allow: [profile]
            external: [/tmp/app-skills]
      YAML
      profile = Enkaidu::ProfileConfig.from_yaml("session:\n  quiet: true\n")
      app.merge_profile_config(profile, renderer)

      skills = app.session.not_nil!.skills.not_nil!
      expect(skills.allow).to eq(["profile"])
      expect(skills.external).to eq(["/tmp/app-skills"])
    end
  end
end

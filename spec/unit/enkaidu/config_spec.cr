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

    it "defaults allow_skills to true when the session section is absent" do
      config = Enkaidu::Config.from_yaml("session: ~")
      expect(config.session).to be_nil
      # A freshly constructed session still reports skills enabled
      session = Enkaidu::ProfileConfig::Session.new
      expect(session.allow_skills?).to be_true
      expect(session.allow_skills_present?).to be_false
    end

    it "defaults allow_skills to true when the session section omits it" do
      config = Enkaidu::Config.from_yaml("session:\n  quiet: true\n")
      session = config.session.not_nil!
      expect(session.allow_skills?).to be_true
      expect(session.allow_skills_present?).to be_false
    end

    it "parses allow_skills set to false" do
      config = Enkaidu::Config.from_yaml("session:\n  allow_skills: false\n")
      session = config.session.not_nil!
      expect(session.allow_skills?).to be_false
      expect(session.allow_skills_present?).to be_true
    end

    it "parses skill_dirs as an array of strings" do
      config = Enkaidu::Config.from_yaml(<<-YAML)
        session:
          skill_dirs:
            - /tmp/skills
            - /opt/skills
      YAML
      session = config.session.not_nil!
      expect(session.skill_dirs).to eq(["/tmp/skills", "/opt/skills"])
      expect(session.skill_dirs_present?).to be_true
    end

    it "leaves skill_dirs unset when not configured" do
      config = Enkaidu::Config.from_yaml("session:\n  quiet: true\n")
      session = config.session.not_nil!
      expect(session.skill_dirs).to be_nil
      expect(session.skill_dirs_present?).to be_false
    end

    it "merges profile skill_dirs and allow_skills over the app session" do
      app = Enkaidu::Config.from_yaml(<<-YAML)
        session:
          allow_skills: true
          skill_dirs: [/tmp/app-skills]
      YAML
      profile = Enkaidu::ProfileConfig.from_yaml(<<-YAML)
        session:
          allow_skills: false
          skill_dirs: [/tmp/profile-skills]
      YAML
      app.merge_profile_config(profile, renderer)

      session = app.session.not_nil!
      expect(session.allow_skills?).to be_false
      expect(session.skill_dirs).to eq(["/tmp/profile-skills"])
    end

    it "keeps app session values when the profile sets none" do
      app = Enkaidu::Config.from_yaml(<<-YAML)
        session:
          allow_skills: false
          skill_dirs: [/tmp/app-skills]
      YAML
      profile = Enkaidu::ProfileConfig.from_yaml("session:\n  quiet: true\n")
      app.merge_profile_config(profile, renderer)

      session = app.session.not_nil!
      expect(session.allow_skills?).to be_false
      expect(session.skill_dirs).to eq(["/tmp/app-skills"])
    end
  end
end

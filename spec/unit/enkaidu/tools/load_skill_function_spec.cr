require "file_utils"

require "../../../spec_helper"
require "../../../support/enkaidu_session_helpers"

# A Session that serves a fixed skill catalog instead of scanning disk.
class SkillLoadTestSession < Enkaidu::Session
  getter test_catalog : Enkaidu::Env::SkillCatalog

  def initialize(renderer : Enkaidu::SessionRenderer,
                 opts : EnkaiduWiretapTestOptions,
                 @test_catalog : Enkaidu::Env::SkillCatalog)
    super(renderer, opts)
  end

  def skill_catalog : Enkaidu::Env::SkillCatalog
    @test_catalog
  end
end

Spectator.describe Enkaidu::LoadSkillFunction do
  include LLMSpecHelpers

  # Builds a skills root containing one skill directory:
  #   <dir>/demo/SKILL.md         (instructions "\nDo the demo thing.\n")
  #   <dir>/demo/notes.txt        (contents "SECRET RESOURCE CONTENTS")
  #   <dir>/demo/references/g.md  (contents "REFERENCE DOC CONTENTS")
  # Returns the skills root path.
  def self.build_skills_root(body : String = "\nDo the demo thing.\n") : String
    dir = File.tempname("enkaidu_load_skill")
    root = File.join(dir, "demo")
    FileUtils.mkdir_p(File.join(root, "references"))
    File.write(File.join(root, Enkaidu::Env::SkillCatalog::SKILL_FILE),
      "---\ndescription: A demo skill\n---\n#{body}")
    File.write(File.join(root, "notes.txt"), "SECRET RESOURCE CONTENTS")
    File.write(File.join(root, "references", "g.md"), "REFERENCE DOC CONTENTS")
    dir
  end

  def with_runner(dir : String, &)
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
      catalog = Enkaidu::Env::SkillCatalog.load([dir])
      session = SkillLoadTestSession.new(renderer, options, catalog)
      session_manager = Enkaidu::SessionManager.new(session)
      tool_context = Enkaidu::ToolContext.new(
        renderer: renderer,
        config: options.config,
        session_manager: session_manager,
      )
      func = Enkaidu::LoadSkillFunction.new(tool_context)
      yield Enkaidu::LoadSkillFunction::Runner.new(func)
    end
  end

  it "errors on an unknown skill" do
    dir = self.class.build_skills_root
    begin
      with_runner(dir) do |runner|
        args = {"skill" => "nope", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["error"].as_s).to eq("Unknown skill: nope")
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "returns instructions, source, root_dir, and the resource manifest" do
    dir = self.class.build_skills_root
    begin
      with_runner(dir) do |runner|
        args = {"skill" => "demo", "include_resources" => true, "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["name"].as_s).to eq("demo")
        expect(result["source"].as_s).to eq("external")
        expect(result["root_dir"].as_s).to eq(File.join(dir, "demo"))
        expect(result["instructions"].as_s).to eq("\nDo the demo thing.\n")
        # `.md` references are first-class resources; SKILL.md is not listed.
        expect(result["resources"].as_a.map(&.as_s)).to eq(["notes.txt", "references/g.md"])
        # Resource contents must never leak without an explicit `resource` param.
        expect(result.to_s).to_not contain("SECRET RESOURCE CONTENTS")
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "omits the resource manifest unless include_resources is set" do
    dir = self.class.build_skills_root
    begin
      with_runner(dir) do |runner|
        args = {"skill" => "demo", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["instructions"].as_s).to eq("\nDo the demo thing.\n")
        expect(result["resources"]?).to be_nil
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "errors when the skill argument is missing" do
    dir = self.class.build_skills_root
    begin
      with_runner(dir) do |runner|
        args = {"reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["error"].as_s).to eq("Required `skill` was not specified")
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "errors when the instructions are larger than SIZE_MAX, still returning the manifest" do
    dir = self.class.build_skills_root("\n" + ("x" * (Enkaidu::LoadSkillFunction::SIZE_MAX + 1)))
    begin
      with_runner(dir) do |runner|
        args = {"skill" => "demo", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["error"].as_s).to contain("too big")
        expect(result["resources"].as_a.map(&.as_s)).to eq(["notes.txt", "references/g.md"])
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "returns a resource's content when the resource param is given" do
    dir = self.class.build_skills_root
    begin
      with_runner(dir) do |runner|
        args = {"skill" => "demo", "resource" => "notes.txt", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["name"].as_s).to eq("demo")
        expect(result["resource"].as_s).to eq("notes.txt")
        expect(result["content"].as_s).to eq("SECRET RESOURCE CONTENTS")
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "reads a nested .md reference relative to the skill root" do
    dir = self.class.build_skills_root
    begin
      with_runner(dir) do |runner|
        args = {"skill" => "demo", "resource" => "references/g.md", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["content"].as_s).to eq("REFERENCE DOC CONTENTS")
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "rejects a resource path that escapes the skill directory" do
    dir = self.class.build_skills_root
    begin
      with_runner(dir) do |runner|
        ["../outside.txt", "demo/../../outside.txt"].each do |resource|
          args = {"skill" => "demo", "resource" => resource, "reason" => "test"}
          result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
          expect(result["error"].as_s).to contain("escapes")
        end
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "rejects a missing resource file" do
    dir = self.class.build_skills_root
    begin
      with_runner(dir) do |runner|
        args = {"skill" => "demo", "resource" => "nope.txt", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["error"].as_s).to eq("Resource not found: nope.txt")
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "allows a resource between SIZE_MAX and RESOURCE_SIZE_MAX" do
    dir = self.class.build_skills_root
    begin
      File.write(File.join(dir, "demo", "medium.txt"), "y" * (Enkaidu::LoadSkillFunction::SIZE_MAX + 1))
      with_runner(dir) do |runner|
        args = {"skill" => "demo", "resource" => "medium.txt", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["content"].as_s.bytesize).to eq(Enkaidu::LoadSkillFunction::SIZE_MAX + 1)
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "rejects a resource larger than RESOURCE_SIZE_MAX" do
    dir = self.class.build_skills_root
    begin
      File.write(File.join(dir, "demo", "big.txt"), "y" * (Enkaidu::LoadSkillFunction::RESOURCE_SIZE_MAX + 1))
      with_runner(dir) do |runner|
        args = {"skill" => "demo", "resource" => "big.txt", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["error"].as_s).to contain("too big")
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "reads resources for a skill whose directory is outside the cwd" do
    dir = File.tempname("enkaidu_load_skill_outside")
    root = File.join(dir, "demo")
    FileUtils.mkdir_p(root)
    begin
      # Deliberately construct an absolute out-of-tree skill directory and
      # load it via the catalog; the runner must still resolve resources.
      File.write(File.join(root, Enkaidu::Env::SkillCatalog::SKILL_FILE),
        "---\ndescription: A demo skill\n---\n\nDo the demo thing.\n")
      File.write(File.join(root, "notes.txt"), "SECRET RESOURCE CONTENTS")
      catalog = Enkaidu::Env::SkillCatalog.load([dir])
      expect(catalog["demo"]?.try(&.root_dir)).to eq(root)

      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        session = SkillLoadTestSession.new(renderer, options, catalog)
        session_manager = Enkaidu::SessionManager.new(session)
        tool_context = Enkaidu::ToolContext.new(
          renderer: renderer,
          config: options.config,
          session_manager: session_manager,
        )
        func = Enkaidu::LoadSkillFunction.new(tool_context)
        runner = Enkaidu::LoadSkillFunction::Runner.new(func)

        args = {"skill" => "demo", "resource" => "notes.txt", "reason" => "test"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["content"].as_s).to eq("SECRET RESOURCE CONTENTS")
      end
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end
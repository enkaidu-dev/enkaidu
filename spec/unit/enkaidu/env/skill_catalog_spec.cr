require "../../../spec_helper"
require "file_utils"
require "../../../../src/enkaidu/env/skill_catalog"

private def with_temp_dir(&)
  dir = File.tempname("skill_catalog_spec")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

# Writes a skill: a directory named `dir` containing a `SKILL.md` with the
# given front-matter body.
private def write_skill(dir : String, name : String?, description : String, extra_front_matter = "")
  FileUtils.mkdir_p(dir)
  front_matter = ["---"]
  front_matter << "name: #{name}" if name
  front_matter << "description: #{description}"
  front_matter << extra_front_matter unless extra_front_matter.empty?
  front_matter << "---"
  File.write(File.join(dir, Enkaidu::Env::SkillCatalog::SKILL_FILE), front_matter.join("\n") + "\nDo the thing.\n")
end

Spectator.describe Enkaidu::Env::SkillCatalog do
  describe ".load" do
    it "returns an empty catalog with no warnings when the directories do not exist" do
      catalog = Enkaidu::Env::SkillCatalog.load(["/nonexistent/path/to/skills"])
      expect(catalog.empty?).to be_true
      expect(catalog.warnings).to be_empty
    end

    it "does not load flat .md files: a skill is always a folder with SKILL.md" do
      with_temp_dir do |dir|
        File.write(File.join(dir, "deploy.md"), <<-MD)
        ---
        name: deploy
        description: Deploy the application safely
        ---
        # Deploy
        MD
        write_skill(File.join(dir, "deploy"), nil, "Deploy the application safely")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["deploy"])
        expect(catalog.warnings).to be_empty
      end
    end

    it "loads skills from SKILL.md folders and names them by directory basename" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "deploy"), "deploy", "Deploy the application safely")
        write_skill(File.join(dir, "review"), nil, "Review code changes")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.empty?).to be_false
        expect(catalog.warnings).to be_empty

        deploy = catalog["deploy"]?.not_nil!
        expect(deploy.name).to eq("deploy")
        expect(deploy.description).to eq("Deploy the application safely")
        expect(deploy.instructions.strip).to eq("Do the thing.")
        expect(deploy.root_dir).to eq(File.join(dir, "deploy"))
        expect(deploy.source_path).to eq(File.join(dir, "deploy", "SKILL.md"))

        expect(catalog["review"]?.not_nil!.name).to eq("review")
        expect(catalog["missing"]?).to be_nil
      end
    end

    it "loads nested skills under grouping directories" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "crystal", "crystal-testing"), nil, "Test Crystal code")
        write_skill(File.join(dir, "a", "b", "group", "deeply-nested"), nil, "Deep skill")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["deeply-nested", "crystal-testing"])
      end
    end

    it "does not descend into a skill directory looking for nested skills" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "outer"), nil, "Outer skill")
        write_skill(File.join(dir, "outer", "sub"), nil, "Not a skill")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["outer"])
      end
    end

    it "respects the maximum scan depth" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "a", "b", "c", "d", "e"), nil, "At the depth bound")
        write_skill(File.join(dir, "a", "b", "c", "d", "e", "f", "too-deep"), nil, "Beyond the bound")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["e"])
      end
    end

    it "skips .git, node_modules, and dot-directories" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, ".git", "sneaky"), nil, "Git internals")
        write_skill(File.join(dir, "node_modules", "pkg"), nil, "Node package")
        write_skill(File.join(dir, ".hidden", "sneaky"), nil, "Dot directory")
        write_skill(File.join(dir, "real"), nil, "A real skill")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["real"])
      end
    end

    it "warns but still loads when the front-matter name does not match the directory" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "deploy"), "not-deploy", "Deploy the application safely")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["deploy"])
        expect(catalog["deploy"]?.not_nil!.front_matter_name).to eq("not-deploy")
        expect(catalog.warnings.size).to eq(1)
        expect(catalog.warnings.first).to contain("does not match directory name")
      end
    end

    it "warns but still loads when the name violates the spec charset" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "Bad_Name"), nil, "Deploy the application safely")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["Bad_Name"])
        expect(catalog.warnings.any? { |w| w.includes?("name pattern") }).to be_true
      end
    end

    it "does not warn when the front-matter name is absent" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "review"), nil, "Review code changes")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.warnings).to be_empty
      end
    end

    it "warns but still loads for an empty or oversized description" do
      with_temp_dir do |dir|
        FileUtils.mkdir_p(File.join(dir, "empty-desc"))
        File.write(File.join(dir, "empty-desc", "SKILL.md"), "---\ndescription: \"   \"\n---\nDo the thing.\n")
        write_skill(File.join(dir, "long-desc"), nil, "x" * (Enkaidu::Env::SkillCatalog::MAX_DESCRIPTION_CHARS + 1))

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["empty-desc", "long-desc"])
        expect(catalog.warnings.any? { |w| w.includes?("description is empty") }).to be_true
        expect(catalog.warnings.any? { |w| w.includes?("max is #{Enkaidu::Env::SkillCatalog::MAX_DESCRIPTION_CHARS}") }).to be_true
      end
    end

    it "skips skills with an absent, empty, or malformed envelope only when warranted" do
      with_temp_dir do |dir|
        File.write(File.join(dir, "plain.md"), "Just plain markdown\n")
        write_skill(File.join(dir, "no-desc"), nil, "Present but not a string")
        File.write(File.join(dir, "no-desc", "SKILL.md"), "---\ndescription:\n  nested: true\n---\nBody.\n")
        write_skill(File.join(dir, "valid"), nil, "Valid skill")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.map(&.name)).to eq(["valid"])
        expect(catalog.warnings).to be_empty
      end
    end

    it "records a malformed SKILL.md in warnings without crashing" do
      with_temp_dir do |dir|
        FileUtils.mkdir_p(File.join(dir, "broken"))
        File.write(File.join(dir, "broken", "SKILL.md"), "Just plain markdown\n")
        write_skill(File.join(dir, "valid"), nil, "Valid skill")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.warnings.size).to eq(1)
        expect(catalog.warnings.first.includes?("broken")).to be_true
        expect(catalog.map(&.name)).to eq(["valid"])
      end
    end

    it "records unreadable directories as scan_failures" do
      with_temp_dir do |dir|
        unreadable = File.join(dir, "unreadable")
        Dir.mkdir_p(unreadable)
        write_skill(File.join(unreadable, "skill"), nil, "Never read")
        File.chmod(unreadable, File::Permissions.new(0o000))
        begin
          catalog = Enkaidu::Env::SkillCatalog.load([unreadable])
        ensure
          File.chmod(unreadable, File::Permissions.new(0o755))
        end

        expect(catalog.empty?).to be_true
        expect(catalog.warnings).to be_empty
        expect(catalog.scan_failures.size).to eq(1)
        expect(catalog.scan_failures.first.starts_with?("Failed to scan skills directory '#{unreadable}':")).to be_true
      end
    end

    it "reports a shadowed duplicate and keeps the first root's skill" do
      with_temp_dir do |dir_a|
        with_temp_dir do |dir_b|
          write_skill(File.join(dir_a, "shared"), nil, "From directory A")
          write_skill(File.join(dir_b, "shared"), nil, "From directory B")

          catalog = Enkaidu::Env::SkillCatalog.load([
            Enkaidu::Env::SkillCatalog::SourceRoot.new(dir_a, :profile),
            Enkaidu::Env::SkillCatalog::SourceRoot.new(dir_b, :home),
          ])
          expect(catalog["shared"]?.not_nil!.description).to eq("From directory A")
          expect(catalog["shared"]?.not_nil!.source).to eq(:profile)
          expect(catalog.warnings.size).to eq(1)
          expect(catalog.warnings.first).to contain("shadowed")
        end
      end
    end

    it "records each definition's source" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "sourced"), nil, "A sourced skill")

        catalog = Enkaidu::Env::SkillCatalog.load([
          Enkaidu::Env::SkillCatalog::SourceRoot.new(dir, :home),
        ])
        expect(catalog["sourced"]?.not_nil!.source).to eq(:home)
      end
    end
  end

  describe "#resources" do
    it "lists resource files by relative path, including .md references" do
      with_temp_dir do |dir|
        root = File.join(dir, "builder")
        write_skill(root, nil, "Build things")
        FileUtils.mkdir_p(File.join(root, "scripts"))
        FileUtils.mkdir_p(File.join(root, "references"))
        File.write(File.join(root, "run.sh"), "#!/bin/sh\necho secret-contents")
        File.write(File.join(root, "scripts", "helper.py"), "print('data')")
        File.write(File.join(root, "references", "guide.md"), "Reference docs are resources")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        resources = catalog["builder"]?.not_nil!.resources
        expect(resources).to eq(["references/guide.md", "run.sh", "scripts/helper.py"])
        expect(resources.any? { |r| r.includes?("secret-contents") }).to be_false
        # SKILL.md itself is never listed.
        expect(resources).not_to contain("SKILL.md")
      end
    end

    it "returns an empty manifest for a skill with no extra files" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "lonely"), nil, "No resources")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog["lonely"]?.not_nil!.resources).to be_empty
      end
    end
  end

  describe "#front_matter" do
    it "reads optional keys without interpreting them" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "licensed"), "licensed", "A skill", "license: MIT\nallowed-tools: shell read")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        skill = catalog["licensed"]?.not_nil!
        expect(skill.front_matter("license", String)).to eq("MIT")
        expect(skill.front_matter("allowed-tools", String)).to eq("shell read")
        expect(skill.front_matter("absent", String)).to be_nil
        expect(skill.front_matter("license", Int64)).to be_nil
      end
    end
  end

  describe "#to_prompt_table" do
    it "returns an empty string for an empty catalog" do
      catalog = Enkaidu::Env::SkillCatalog.new
      expect(catalog.to_prompt_table).to eq("")
    end

    it "formats a markdown table with escaped pipes and collapsed newlines" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "alpha"), nil, "First skill | does things")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        table = catalog.to_prompt_table
        expect(table).to eq("| Skill | Description |\n|---|---|\n| alpha | First skill \\| does things |\n")
      end
    end

    it "collapses newlines inside descriptions" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "multi"), nil, "Line one\n          Line two")

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        table = catalog.to_prompt_table
        expect(table).to eq("| Skill | Description |\n|---|---|\n| multi | Line one Line two |\n")
      end
    end

    it "adds a source column only when more than one source is populated" do
      with_temp_dir do |dir_a|
        with_temp_dir do |dir_b|
          write_skill(File.join(dir_a, "alpha"), nil, "First")
          write_skill(File.join(dir_b, "beta"), nil, "Second")

          catalog = Enkaidu::Env::SkillCatalog.load([
            Enkaidu::Env::SkillCatalog::SourceRoot.new(dir_a, :profile),
            Enkaidu::Env::SkillCatalog::SourceRoot.new(dir_b, :external),
          ])
          expect(catalog.to_prompt_table).to eq(
            "| Skill | Source | Description |\n|---|---|---|\n" \
            "| alpha | profile | First |\n| beta | external | Second |\n"
          )
        end
      end
    end

    it "truncates over-long descriptions" do
      with_temp_dir do |dir|
        write_skill(File.join(dir, "verbose"), nil, "y" * (Enkaidu::Env::SkillCatalog::MAX_PROMPT_DESCRIPTION_CHARS + 50))

        catalog = Enkaidu::Env::SkillCatalog.load([dir])
        expect(catalog.to_prompt_table).to contain("...")
      end
    end
  end
end
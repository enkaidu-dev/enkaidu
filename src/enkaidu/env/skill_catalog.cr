require "../../sucre/markdown/markdown"

module Enkaidu
  module Env
    # A skill: a directory containing a `SKILL.md` document (YAML
    # front-matter + Markdown body) with reusable instructions, plus any
    # resource files shipped alongside it (`scripts/`, `references/`,
    # `assets/`, ...).
    #
    # A skill is *always* a folder with a `SKILL.md`; flat `.md` files are
    # never skills, in any source.
    #
    # Front-matter contract (see https://agentskills.io/specification.md):
    # - `name` is the skill root directory's basename (authoritative). A
    #   mismatching or spec-violating `name` in the front-matter produces a
    #   warning but never skips the skill;
    # - `description` is required: the skill is skipped when the key is
    #   absent or is not a string, but an empty or oversized one is only a
    #   warning;
    # - other keys (`license`, `compatibility`, `metadata`, `allowed-tools`)
    #   are preserved but not interpreted; read them via `#front_matter`.
    struct SkillDefinition
      getter name : String
      getter description : String
      getter document : Markdown::Document

      # The directory containing the skill's `SKILL.md`.
      getter root_dir : String

      # Absolute-ish path of the skill's `SKILL.md` (as scanned).
      getter source_path : String

      # Where the skill was loaded from: `:profile`, `:home`, or `:external`.
      getter source : Symbol

      def initialize(
        @name : String,
        @description : String,
        @root_dir : String,
        @source_path : String,
        @source : Symbol,
        @document : Markdown::Document,
      )
      end

      # The skill's name as written in the front-matter, when present, so
      # callers can detect a mismatch with the directory name.
      def front_matter_name : String?
        @document["name"].try(&.as_s?)
      end

      # Reads an optional front-matter key without interpreting it: nil when
      # the key is absent or is not of the requested type. `String`, `Bool`,
      # `Int64`, `Float64`, `Time`, `Array(YAML::Any)`, and
      # `Hash(YAML::Any, YAML::Any)` are supported.
      def front_matter(key : String, type : String.class) : String?
        @document[key].try(&.as_s?)
      end

      def front_matter(key : String, type : Bool.class) : Bool?
        @document[key].try(&.as_bool?)
      end

      def front_matter(key : String, type : Int64.class) : Int64?
        @document.get(Int64, key)
      end

      def front_matter(key : String, type : Float64.class) : Float64?
        @document.get(Float64, key)
      end

      def front_matter(key : String, type : Time.class) : Time?
        @document.get(Time, key)
      end

      def front_matter(key : String, type : Array(YAML::Any).class) : Array(YAML::Any)?
        @document.get(Array(YAML::Any), key)
      end

      def front_matter(key : String, type : Hash(YAML::Any, YAML::Any).class) : Hash(YAML::Any, YAML::Any)?
        @document.get(Hash(YAML::Any, YAML::Any), key)
      end

      # The lazy-loaded Markdown body holding the skill's instructions.
      def instructions : String
        @document.body
      end

      # Manifest of resource files shipped with the skill: everything under
      # `root_dir` except the `SKILL.md` itself, scanned to a bounded depth
      # and file count. `.md` files are first-class resources (reference
      # docs) and are included. Returns paths relative to `root_dir`, sorted
      # for stable output — file contents are never read.
      def resources : Array(String)
        paths = [] of String
        queue = Deque({String, Int32}).new
        queue << {@root_dir, 0}

        until queue.empty?
          path, depth = queue.shift
          children = begin
            Dir.children(path)
          rescue IO::Error | File::Error
            # An unreadable resource directory truncates the manifest rather
            # than failing the whole load.
            break
          end

          children.each do |child_name|
            next if SkillCatalog.skip_dir?(child_name)
            child = File.join(path, child_name)
            if Dir.exists?(child)
              queue << {child, depth + 1} if depth < MAX_RESOURCE_DEPTH
            elsif File.file?(child)
              # The skill's own instructions are not a resource.
              next if child == @source_path
              next if paths.size >= MAX_RESOURCE_FILES
              paths << child[@root_dir.bytesize + 1..]
            end
          end
        end

        paths.sort
      end

      # Maximum depth of the resource directory scan, mirroring
      # Profile::MAX_DIR_DEPTH.
      MAX_RESOURCE_DEPTH = 8

      # Maximum number of resource files listed in the manifest.
      MAX_RESOURCE_FILES = 500
    end

    # A collection of skills discovered from one or more skills roots.
    #
    # A skill is a directory containing `SKILL.md`; each root is scanned with
    # a bounded breadth-first search for such directories, never descending
    # into a directory that already contains a `SKILL.md` (its children are
    # resources, not nested skills).
    #
    # File-level problems become entries in `warnings`; directory-level scan
    # failures (unreadable directories, broken symlinks) become entries in
    # `scan_failures` — never exceptions.
    class SkillCatalog
      include Enumerable(SkillDefinition)

      # The file that makes a directory a skill.
      SKILL_FILE = "SKILL.md"

      # Maximum nesting level of grouping directories searched for skills;
      # the implementation guide suggests 4-6.
      MAX_SCAN_DEPTH = 5

      # Runaway guard on the number of directories examined in one scan.
      MAX_SCAN_DIRS = 2000

      # Directory names never descended into during a scan nor listed as
      # resources; dot-directories are skipped on top of this set.
      SKIP_DIRS = {".git", "node_modules", ".enkaidu", ".agents", "dist", "build", "target"}

      # The spec's charset for a skill name; violating names are warned about
      # and loaded anyway, per the guide's compatibility posture.
      NAME_PATTERN = /^[a-z0-9]+(-[a-z0-9]+)*$/

      # Longest description length the spec allows.
      MAX_DESCRIPTION_CHARS = 1024

      # Longest description rendered in the system prompt table.
      MAX_PROMPT_DESCRIPTION_CHARS = 200

      # A skills root directory together with the source it came from. Roots
      # are scanned in the order given: on a duplicate skill name the first
      # root wins and the later one is reported as shadowed.
      record SourceRoot, dir : String | Path, source : Symbol

      # File-level warnings: malformed skill documents, suspicious
      # front-matter, and shadowed duplicates.
      getter warnings : Array(String)

      # Directory-level failures: skills directories that existed but
      # could not be scanned (permissions, broken symlinks).
      getter scan_failures : Array(String)

      def initialize(
        @definitions : Hash(String, SkillDefinition) = {} of String => SkillDefinition,
        @warnings : Array(String) = [] of String,
        @scan_failures : Array(String) = [] of String,
      )
      end

      # Convenience for scanning roots of unknown provenance.
      def self.load(dirs : Array(String | Path)) : SkillCatalog
        load(dirs.map { |dir| SourceRoot.new(dir, :external) })
      end

      # Scans each root, in order. When the same skill name appears in more
      # than one root, the first occurrence wins and each shadowed skill is
      # reported as a warning rather than dropped silently. Callers own
      # precedence: pass roots highest-priority first.
      def self.load(roots : Array(SourceRoot)) : SkillCatalog
        definitions = {} of String => SkillDefinition
        warnings = [] of String
        scan_failures = [] of String

        roots.each do |root|
          dirs, failures = scan(root.dir.to_s)
          scan_failures.concat(failures)

          dirs.each do |dir|
            load_skill_root(dir, root.source, definitions, warnings)
          end
        end

        new(definitions, warnings, scan_failures)
      end

      # Directory names ignored by both the scan and the resource manifest:
      # vendored/build output and dot-directories.
      def self.skip_dir?(name : String) : Bool
        name.starts_with?('.') || SKIP_DIRS.includes?(name)
      end

      # Breadth-first search of `dir` for directories containing `SKILL.md`.
      # Returns the skill roots found (sorted) plus scan diagnostics. A
      # directory holding `SKILL.md` is a skill and is never descended into.
      private def self.scan(dir : String) : {Array(String), Array(String)}
        roots = [] of String
        failures = [] of String
        return {roots, failures} unless Dir.exists?(dir)

        queue = Deque({String, Int32}).new
        queue << {dir, 0}
        scanned = 0

        until queue.empty? || scanned >= MAX_SCAN_DIRS
          path, depth = queue.shift
          scanned += 1

          children = begin
            Dir.children(path)
          rescue ex : IO::Error | File::Error
            # Unreadable directories (permissions, broken symlinks) degrade
            # to a scan failure instead of aborting skill discovery.
            failures << "Failed to scan skills directory '#{path}': #{ex.message}"
            next
          end

          # A directory holding SKILL.md *is* a skill; never descend into it.
          # (Listing above succeeded, so stat cannot fail here.)
          if File.file?(File.join(path, SKILL_FILE))
            roots << path
            next
          end
          next if depth >= MAX_SCAN_DEPTH

          children.each do |child_name|
            next if skip_dir?(child_name)
            child = File.join(path, child_name)
            queue << {child, depth + 1} if Dir.exists?(child)
          end
        end

        {roots.sort, failures}
      end

      # Loads one skill root (a directory known to contain `SKILL.md`),
      # appending diagnostics to `warnings`.
      private def self.load_skill_root(
        root : String,
        source : Symbol,
        definitions : Hash(String, SkillDefinition),
        warnings : Array(String),
      ) : Nil
        skill_path = File.join(root, SKILL_FILE)
        name = File.basename(root)

        document = begin
          Markdown::Document.new(skill_path)
        rescue ex : Markdown::Error
          warnings << "Failed to load '#{skill_path}': #{ex.message}"
          return
        end

        warn_about_name(name, document, warnings)

        description = begin
          document.get(String, "description")
        rescue Markdown::Error
          # An absent or non-string description is not a skill; skip it.
          return
        end

        warn_about_description(name, description, warnings)

        if shadowed = definitions[name]?
          warnings << "Skill '#{name}' from '#{root}' shadowed by '#{shadowed.root_dir}'"
          return
        end

        definitions[name] = SkillDefinition.new(
          name: name,
          description: description,
          root_dir: root,
          source_path: skill_path,
          source: source,
          document: document,
        )
      rescue ex : IO::Error | File::Error
        warnings << "Failed to load '#{skill_path}': #{ex.message}"
      end

      # The directory basename is authoritative: a front-matter `name` that
      # disagrees with it (or violates the spec's charset) is a warning, and
      # the skill is loaded anyway. An absent front-matter `name` needs no
      # warning at all.
      private def self.warn_about_name(name : String, document : Markdown::Document, warnings : Array(String))
        if front_matter_name = document["name"].try(&.as_s?)
          unless front_matter_name == name
            warnings << "Skill '#{name}': front-matter name '#{front_matter_name}' does not match directory name"
          end
        end

        unless NAME_PATTERN.matches?(name)
          warnings << "Skill '#{name}': name does not match the skill name pattern " \
                      "(1-64 lowercase letters, digits, and single hyphens); loading anyway"
        end
      end

      # The spec requires a 1-1024 character description; an empty or
      # oversized one is a warning, not a reason to skip the skill.
      private def self.warn_about_description(name : String, description : String, warnings : Array(String))
        if description.strip.empty?
          warnings << "Skill '#{name}': description is empty"
        elsif description.size > MAX_DESCRIPTION_CHARS
          warnings << "Skill '#{name}': description is #{description.size} characters; max is #{MAX_DESCRIPTION_CHARS}"
        end
      end

      def []?(name : String) : SkillDefinition?
        @definitions[name]?
      end

      def empty? : Bool
        @definitions.empty?
      end

      def each(& : SkillDefinition ->) : Nil
        @definitions.each_value do |definition|
          yield definition
        end
      end

      # Compact markdown table for the system prompt. Pipes inside
      # descriptions are escaped and newlines collapsed so cells stay
      # intact, and descriptions longer than
      # `MAX_PROMPT_DESCRIPTION_CHARS` are truncated. A `Source` column is
      # added only when more than one source is populated, keeping the prompt
      # small.
      def to_prompt_table : String
        return "" if empty?

        sources = Set(Symbol).new
        @definitions.each_value { |definition| sources << definition.source }
        multi_source = sources.size > 1
        String.build do |io|
          if multi_source
            io << "| Skill | Source | Description |\n"
            io << "|---|---|---|\n"
          else
            io << "| Skill | Description |\n"
            io << "|---|---|\n"
          end
          @definitions.each_value do |definition|
            io << "| " << escape_cell(definition.name) << " | "
            io << escape_cell(definition.source.to_s) << " | " if multi_source
            io << escape_cell(truncate_description(definition.description)) << " |\n"
          end
        end
      end

      private def truncate_description(description : String) : String
        return description if description.size <= MAX_PROMPT_DESCRIPTION_CHARS
        "#{description[0...MAX_PROMPT_DESCRIPTION_CHARS].rstrip}..."
      end

      private def escape_cell(text : String) : String
        text.gsub("|") { "\\|" }.gsub(/\r?\n/, " ").strip
      end
    end
  end
end

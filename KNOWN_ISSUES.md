# Known Issues

The purpose of this document is to disclose known issues, usually only vulnerabilities, and their status. if any are fixed then we'll just cross-reference to the release version to keep this compact and readable. More likely this will have known vulnerabilities with risk acceptance. Since Enkaidu is a local agent with a lot of control by the user, issues that might be severe in server-side or cloud-based SaaS systems have lower risk. Nonetheless it makes sense to be aware of them.

## Vulnerabilities

### Symlink bypass in path containment checks

- **Severity:** Low
- **Status:** Accepted / Deferred
- **Affected:**
  - `src/tools/file_helper.cr` (`resolve_path`, `within_current_directory?`)
  - `src/enkaidu/tools/load_skill_function.cr` (`read_resource`)
- **Summary:** Path containment checks use `File.expand_path` (lexical resolution only) rather than `File.realpath`, so a symlink inside the workspace or a skill's resource directory pointing outside the allowed root will pass the check.
- **Risk context:** Enkaidu is a local, user-controlled agent harness with shell commands sandboxed via Cordon. Exploiting this requires a symlink to already exist inside the workspace or skill directory. Resolving symlinks strictly would break workflows where users intentionally symlink external files into a project or skill.
- **Potential fix:** Optionally resolve paths with `File.realpath` behind a config flag if stricter containment is needed later.

### Missing path separator in `within_current_directory?` prefix check

- **Severity:** Low
- **Status:** Open
- **Affected:**
  - `src/tools/file_helper.cr` (`within_current_directory?`)
- **Summary:** `within_current_directory?` checks `requested_path.starts_with?(Dir.current)` without a trailing `File::SEPARATOR`, allowing sibling paths that share the current directory's name prefix (e.g. `../repo-other` when `Dir.current` is `/path/to/repo`).
- **Risk context:** Local agent harness; an agent could access or write to a sibling directory with a matching name prefix via file tools.
- **Potential fix:** Check `requested_path == current || requested_path.starts_with?(current + File::SEPARATOR)` (safe, non-breaking).

### Missing path containment check on target path in `mv` (rename)

- **Severity:** Low
- **Status:** Open
- **Affected:**
  - `src/tools/toolsets/file_management/rename_file_tool.cr`
- **Summary:** The `mv` tool validates that the source path is within the current directory but does not validate the target path, allowing a file or directory to be renamed/moved to any arbitrary path (e.g. `../../etc/cron.d/evil`).
- **Risk context:** Same as above: local, user-controlled agent harness. However, unlike the prefix bug, no precondition (e.g. a sibling directory with a matching name) is required — only a valid source file within the workspace.
- **Potential fix:** Add `unless within_current_directory?(resolved_new_path)` alongside the existing source path check.

# Guard

<img src="assets/diagrams/guard.svg" width="100%" alt="The guard blocks a destructive command before it runs, and the agent takes a safe way">

One hook (`hooks/guard_discipline.py`) for every repository that has `.retainer/config.toml`. It checks
each `Bash` command before it runs and blocks five things:

| Rule | Blocks | Switch in `.retainer/config.toml` |
|---|---|---|
| Destructive acts | `rm -rf`, `find -delete`, `find -exec rm`, `dd`, `git reset --hard`, force push (`--force`, `-f`, `+ref`), a push that deletes remote branches (`:ref`, `--delete`, `--mirror`), `chmod -R`, shutdown; the same inside a heredoc piped into a shell | `guard_destructive` |
| Secret egress | a secret file sent to an outside host; remote code piped into a shell | `guard_egress` |
| Its own wiring and keys | writes to `~/.claude/settings.json`, `~/.claude/hooks` (and the same two under `CLAUDE_CONFIG_DIR` when it is set), the managed-projects list, the owner keys | always on |
| New dependency | `pip install X`, `poetry add`, `uv add`, `npm i X`, also inside a heredoc piped into a shell | `guard_dependency` (on by default) |
| A config it cannot read | every command in a repository whose `.retainer/config.toml` leaves an array or a multiline value unclosed, or is not UTF-8 | always on |

Not blocked: a single `rm file`, a normal `push`, installing what is already declared (`npm ci`,
`pip install -r`, `uv sync`, `pip install -e .`, also with its output redirected), system managers
like `brew`. `rm -rf` of a temp directory or a run cache passes, and so does a `find` that wipes only
`__pycache__` or `.pytest_cache` with `-exec rm -rf {} +`.

The guard judges only `Bash`. File edits (`Edit`, `Write`) are closed by the harness `deny` rules, not by the
guard.

<details><summary>How to write a <code>deny</code> rule, and paths after a <code>cd</code></summary>

A rule in `~/.claude/settings.json` must use `Edit(//full/path)` or `Edit(~/path)`: a single leading
slash points inside `~/.claude/` and closes nothing, and `Write(...)` rules are ignored.

The harness judges a relative path in a Bash command from the session's directory, not from a `cd`
earlier in the same command. `hooks/cd_paths.py` spells such paths from the `cd` target before that
judgment, so a rule over `app/pyproject.toml` also holds for `cd app && sed -i … pyproject.toml`, and
a write to a stand is no longer refused as a write to the session's tree. It goes by the directory
the text names: a command it cannot read whole (a comment, a backslash, command substitution, a
subshell, a background `&`, a shell keyword, `eval` and the like) keeps the old judgment, and a `cd`
it cannot follow or a command it does not know (a brace group, an alias that may `cd`) ends the
rewriting at that step.
</details>

## Where protection ends

Four known gaps: another working tree, git itself, how `deny_sync` counts a rule, and spellings outside the list.

<details><summary>Each gap and its workaround</summary>

- **A rule names a path, not a repository.** A second working tree (`git worktree add`) or a clone
  in another directory holds the same tracked files under another path, and no rule written for
  the main tree covers it. Such a tree is open to edit tools until a rule names its path.
  `bash ~/retainer/bin/retainer-deny-sync.sh <that tree>` shows it red and prints the rule to paste.
  One set of rules can cover every tree under one parent: `Edit(//<parent>/*/<path>)`, with `*` in
  place of the tree's name, closes `<path>` in every directory directly under `<parent>` — trees
  created later included, and any other directory there too.
- **Git changes protected files without a write.** `checkout`, `pull`, `merge` and `revert` replace
  the content of a protected file, and a commit carries whatever edit lies in the tree, the owner's
  included. The `deny` rules close edit tools, and git is not one. The guard stops `git checkout .`
  and `git restore .` only as destructive acts, not for what they put into a protected file.
- **`deny_sync` counts a path as covered by any rule over it.** One rule on the tree root or on a
  directory above it (`Edit(//<root>/**)`) covers every `protected` entry, and
  `Edit(//<root>/hooks/*.py)` covers `hooks/guard_discipline.py` but not `hooks/hooks.json`. Not
  counted: a rule that starts with a pattern, holds a bracket class, or names the root with a
  trailing slash (these are listed to check by eye); a bare pattern matching a directory (`h*`,
  write `h*/**`); a pattern above the root other than that whole-segment star
  (`//x/repo-*/.retainer/**` is not counted, `//x/*/.retainer/**` is).
- **Destructive acts are found by a coarse match on the command text.** Spellings outside the list
  pass: combined or abbreviated flags (`git push -df`, `--dele`), `git push --prune`,
  `find … | xargs rm`, `find -exec sh -c 'rm …'`, a verb called by full path (`/usr/bin/find`). A
  `#` inside a word ends the command for the guard but not for the shell, so whatever follows it
  (`echo a#; rm -rf app`) goes unjudged.
</details>

## Turning it on

The plugin wires the guard itself; a project needs `.retainer/config.toml` with `protected`. No config, no guard.

<details><summary>What a project needs, and the old manual wiring</summary>

The plugin wires the guard itself (`hooks/hooks.json`). Nothing goes into `~/.claude/settings.json`; remove
any old manual wiring, or the guard runs twice.

A project needs:

- `.retainer/config.toml` with `protected` (template: `presets/retainer.config.toml.template`);
- the lines from `presets/gitignore.workstate` in `.gitignore`.

No config, no guard: an unmanaged repository is skipped.
</details>

## Unlocking

Only the owner creates the key, in their own terminal: `touch <repo>/.retainer/unlock`; it is an empty file
and expires after 30 minutes. The guard's own wiring is unlocked by the global key `~/.retainer/unlock`.

<details><summary>What the agent cannot do, and the edge cases</summary>

The agent cannot issue either key: the guard refuses the write (touching a key that is still valid passes).
The check is a coarse match on the command text, so a write after `cd` into the key's directory, or through
a writer outside its verb list, still passes. The same match also refuses a command that only names
another tree's `.retainer/unlock` next to a write verb, a search or a message text included.
The project key also lifts the refusal on a config the guard cannot read. When the broken file lost or
broke its own `unlock_file`, the default `.retainer/unlock` is the key.
</details>

## Checking it works

```bash
bash ~/retainer/bin/guard-wiring-check.sh --project <path>
```

<details><summary>Exit codes, and migrating an older project</summary>

`0` the gate calls the engine check · `1` the gate checks wiring on its own · `2` no gate found ·
`4` no check step · `5` the wiring points to a missing file (the agent runs unguarded).

An older project whose `gate.sh` reads `~/.claude/settings.json` directly migrates once:
`bash ~/retainer/bin/adopt-managed-plugin.sh <path> --dry-run`, then without `--dry-run`.
</details>

## Updating

Installed from GitHub: turn on auto-update once (`/plugin` → Marketplaces → retainer → Turn on
auto-update), and Claude Code updates the plugin at startup. `/retainer:install` reports the switch.

<details><summary>Updating from a folder</summary>

With the marketplace added as a folder, refresh the catalog first, or the update silently does nothing:

```bash
claude plugin marketplace update retainer
claude plugin update retainer@retainer
```

Then restart the session. `claude plugin list` shows the installed version.
</details>

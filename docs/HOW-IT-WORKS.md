# How Retainer works

> A Russian version lives in the engine repository as `docs/HOW-IT-WORKS.ru.md`; it does not ship
> with the plugin.

An AI agent under pressure writes code with no task, weakens the check in its way and says "done"
without running anything. A rule in the prompt does not stop it. Retainer moves the rules into hooks,
a gate and the tracker, which the agent does not control, and keeps them in one plugin for every project.

<p align="center">
  <img src="assets/diagrams/layout.svg" width="960" alt="The engine is one plugin for all projects: agents, skills, hooks and presets; each project adds its own .retainer/config.toml and .retainer/PROJECT.md">
</p>

## The task cycle

<p align="center">
  <img src="assets/diagrams/cycle.svg" width="960" alt="The task cycle: issue, plan, plan check, code with tests, gate, review, PR, merge check, merge; a contradiction returns to the plan, a red gate or a review finding returns to the code">
</p>

A commit without `#N` is rejected. Role agents check the plan, the diff and the result: five of them in
[agent-roles.md](agent-roles.md), 17 skills in [SKILLS.md](SKILLS.md).

## The guard

A `PreToolUse` hook (`hooks/guard_discipline.py`) that judges **only `Bash`** and blocks destructive
acts, secret egress, new dependencies and writes to its own wiring. File edits are held by the harness
`deny` rules. Details: [guard.md](guard.md).

## Hooks that feed the agent

| Hook | Does |
|---|---|
| `hooks/write_advice.py` | names the skill for the kind of file being written (kinds in `hooks/write_advice.rules`); on a grep for a function name, names the code-graph command (`hooks/search_advice.py`) |
| `hooks/cd_paths.py` | after a `cd` in a Bash command, spells each relative path the command writes to from the `cd` target (lexer in `hooks/cd_paths_lex.py`), so the harness judges the file that will change instead of refusing a write to the session's own tree; a command whose directory it cannot tell is left as it was |
| `hooks/session_context.py` | injects the hot part of `.retainer/PROJECT.md` at session start, and the code prose rule while the project's `[rigor] prose_lang` is on; shows the session mode line and the tracker line (the task list, and the task in work) |
| `hooks/project_context.py`, `hooks/project_doc.py` | pick which part of the project document to feed; table `hooks/context.rules` |
| `hooks/memory_recall.py` | on each owner message, finds the project's memory notes that share its rare words and injects the best one's body, then one line for each other match and each note it links to (the note's hint, else its description); the index line alone is never fed. Words only, no model: a message in one language meets a note in another only through what both carry as written — paths, identifiers; a link's scheme, a local host and bare numbers are not read |
| `hooks/price_advice.py` | names the price of a heavy step at the call: a new task, a pull request, a push, a cycle role (CI runs, agent runs). When the owner's last message is a question with no answer yet, refuses the step once with "answer first"; the next attempt passes. Carries the hints of `hooks/memory_hint.py` in the same answer |
| `hooks/memory_hint.py` | hints at the moment of a call: a memory note with `hint:` and `when:` in its frontmatter, or a row of `hooks/hint.rules`, says one line when a Bash command, a written file path or a subagent type matches its trigger — once per turn. A note marked `stop: true` refuses the first matching call of a turn on the main thread with the hint as the reason; the next attempt passes |
| `hooks/hint.rules` | the engine's own hints, for recipes that hold in every project: `<tool> \| <hint\|stop> \| <text> \| <regex>` |
| `hooks/stop_gate.py` | the "done" gate: on a turn whose final message claims done, runs the tests for the files this session changed and the project's `lint_command`; red refuses the turn. Files another session or the owner left in the tree are not judged, and a turn with none of its own changes runs nothing. When another run holds the machine's lock for heavy runs, the tests are skipped at once with a visible note naming the holder (what, project, branch, pid, how long), and the turn is not refused, so a red goes unseen that turn. A project's own `test_command` runs under the same lock |

The Stop hook also prints the next step of the task (`bin/retainer-route.sh`, steps in `hooks/route.rules`).
With questions off, a turn may stop only on a named ground, `handoff: <code> — <what is blocked>`:
`destructive`, `owner-key`, `native-deny`, `self-approval`, `boundary` (or `pointless`).
With questions on, a turn that hands a decision to the owner in prose, without the `AskUserQuestion` tool, is stopped once with a reminder to ask through the tool.
A turn that ends on a wait for CI, a merge or a subagent, with nothing live in the session to wake it, is stopped once and pointed to `bin/retainer-wait.sh`.

## The gate

`bash scripts/gate.sh` runs every check: a fast subset on commit, all of it on push and in CI. With `[ci] same_host = true` a branch push leaves the test steps to CI on the pull request.
On a diff with no logic (`bin/retainer-cycle-path.sh` answers `light`) the test steps do not run;
the rest of the gate does.
Steps: guard probe · `ruff` · `flake8` · `mypy --strict` · `codespell` · `import-linter` · `pytest` with
coverage. The engine's own steps come from `bin/retainer-gate-steps.sh`.

The code graph is not part of the gate. `bin/retainer-graph.sh explain "<name>"` (or `path "<A>" "<B>"`) answers from a graph kept in the engine's state home, outside the project tree, one per working tree so a stand and the live checkout never rebuild each other's, and rebuilds it first when the code changed; closing a task refreshes it.

## Task commands

| Command | Does |
|---|---|
| `bin/retainer-ready-check.sh` | the task has a plan, criteria, boundaries and files, and an impact label names who suffers |
| `bin/retainer-task-start.sh` | label, branch, task marker |
| `bin/retainer-cycle-path.sh` | the cycle's path: `light` for a change without logic, `full` otherwise |
| `bin/retainer-usecase-registry.sh` | the project's scenario list |
| `bin/retainer-merge-ready.sh` | merge lock: checks green, review on this head; published as status `retainer/merge-lock` |
| `bin/retainer-task-close.sh` | result comment, labels cleared |
| `bin/retainer-wait.sh` | waits on CI for a commit or on a pull request and always ends: done, red or deadline |

Needs Gitea or GitLab. Without a tracker the rest works and issues and merges are done by hand.

## Autonomy

`bin/retainer-flow-policy.sh` gives each step `auto`, `ask` or `off`; `bin/retainer-tool-policy.sh` does the
same for heavy tools. Set on `/retainer:settings`. `bin/retainer-role-model.sh` names the model each role agent
runs on (unset: the session's), passed by the task-cycle skill at the role call, not by a hook.

| Step | manual | assisted | auto | marathon |
|---|---|---|---|---|
| `issue` | ask | ask | auto | auto |
| `branch` | ask | auto | auto | auto |
| `commit` | ask | auto | auto | auto |
| `pr` | ask | ask | auto | auto |
| `merge` | off | off | off | **auto** |
| `cleanup` | auto | auto | auto | auto |
| `ask_owner` | auto | auto | auto | **off** |
| `confirm_intake` | auto | auto | auto | auto |

Autonomy removes questions, not checks.

## Rigor regulators

Optional checks per project, in `[rigor]`:

- `doc_links` — paths in agent docs exist
- `doc_claims` — a marked claim is confirmed by running it
- `agent_canon` — a cycle role is not duplicated in the project
- `protected_copy` — no copy of a protected file
- `bypass_alert` — the same guard hit does not repeat
- `hot_context` — the always-read context stays small
- `remote_creds` — no credentials in the remote URL
- `skills_catalog` — the skills catalogue matches the skills
- `dependency_check` — every dependency is locked
- `deny_sync` — guard paths and harness `deny` agree
- `runner_labels` — one CI runner label per project
- `complexity_trace` — a new code file justifies its complexity
- `prose_lang` — code prose is in English
- `prototype_debt` — a prototype marker has a task number
- `glossary_terms` — terms are in the glossary
- `practices_form` — a practice rule has a sample address
- `mutation_probe` — the project's tests catch a broken edit under `mutate_paths`
- `secret_scan` — no hardcoded secret
- `req_trace` — code traces to requirements
- `guard_registration` — the guard is registered as a hook
- `hooks_check` — git hooks are in place
- `django_extras` — extra Django checks
- `js_gate` — the frontend gate

Turning one off needs a line with a reason in `docs/tooling.md`.

## The engine itself

| Tool | Does |
|---|---|
| `bin/retainer-suite.sh` | all tests; the full run once per pull request in CI |
| `bin/retainer-mutate.sh` | breaks one construct at a time; a test nothing reddens is deleted |
| `bin/guard-wiring-check.sh` | the guard is attached where the harness reads it |
| `bin/retainer-stage.sh` | a scratch copy of the engine for edits to protected files |
| `bin/retainer-register.sh` | the list of managed projects |
| `bin/retainer-release.sh` | builds a release from changelog fragments; version in `.claude-plugin/plugin.json` |
| `bin/retainer-publish.sh` | publishes the public copy after a leak scan (`bin/retainer_export_scan.py`) |

Optional `launchd` services (keeper, digest, conveyor) have templates in `presets/launchd/`.

## Boundaries

The guard closes the easy path, not a determined attacker: a name assembled from pieces or a write behind
a variable shows up in the diff and in review.

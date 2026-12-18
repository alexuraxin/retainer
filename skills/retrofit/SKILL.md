---
name: retrofit
description: "Bring an existing project up to the retainer kit with a phased ratchet (WPS/mypy on Python, tsc/biome on TypeScript, staticcheck groups and go vet on Go) when a strict gate yields a flood of violations. Deferred items go into the RATCHET journal. Trigger words (RU+EN): ретрофит, вал нарушений, ратчет, подключить к коробке / retrofit, flood of violations, ratchet, adopt into the kit."
disable-model-invocation: true
---

# Retrofitting an existing project

A new project gets full strictness out of the box for free (`retainer new`, ADR-0002). But EXISTING
code, written without WPS/mypy strict, yields **hundreds** of violations — "fix it all at once" is
unrealistic and unnecessary. This is the case ADR-0002 keeps a fallback for: **a ratchet for a large
retrofit**. retainer runs INSIDE the project (its agents/gate/guard work with the project context
natively), not from the engine's own repository.

## Step 0 — measure the blast radius (read-only)

```bash
bin/blast-radius.sh [code-directories]        # RETAINER_LINT_VENV=path, if strict tools are absent
```
Gives numbers by the strict box (ruff / format / WPS / mypy) and a WPS breakdown by category.
- **Few (≤ ~40)** → fix at once, turn the full box on immediately. Beyond that not by this skill.
- **A flood** → ratchet by phases (below). `ruff` is usually **0** and format is pennies: adopt
  immediately.

## Step 1 — adopt the cheap NOW (full strictness where there is no debt)

`ruff` (a wide select) · `ruff format` · `codespell` · `import-linter` (a contract skeleton) ·
`pytest`+coverage · the `[rigor]` regulators · git hooks · CI · the `scripts/gate.sh` structure.
Usually passes on the first format fix. ⛔ `gate.sh`/`pyproject.toml`/`.retainer/**` are under the
guard — the owner applies them by a key in the terminal.

## Step 2 — WPS by phases, by category

`setup.cfg` enables WPS not wholesale but by an explicit list of the current phase's codes. The
order is **bugs/complexity first, style later**:

| Phase | WPS categories | Why in this order |
|---|---|---|
| 1 | **WPS4xx practices** (bug smells: a mutable constant, a `for` leak, an implicit `.get`…) + **WPS2xx complexity** (Jones/cognitive/a long try) | they catch real defects and over-complexity |
| 2 | **WPS3xx consistency** | dangerous inconsistencies |
| 3 | **WPS1xx names** + the remaining style | cosmetics last |

Each phase: add its codes to `extend-select`, fix the violations, **a green gate**, a commit, the
next phase. Do not open a new phase until the current one is closed.

**Some codes are a PERMANENT ratchet, not a "fix".** Example: `WPS421` (print) in a CLI collector —
print is appropriate; keep it in `extend-ignore` forever with a rationale, not rewrite it to
logging. The decision "fix vs ignore forever" is by the code, with the owner.

## Step 3 — mypy gradually

mypy strict is monolithic and falls on annotations (`no-untyped-def`, `type-arg`). Phases:
1. First the **real type bugs** without the strict annotation flags: `[assignment]`/`[arg-type]`/
   `[no-any-return]` (turn on the base checks, not `disallow_untyped_defs`).
2. Then the annotations — per module (per-module `disallow_untyped_defs`) or by directories.

## Step 3.5 — distill practices FROM the code

The distill procedure — how `<project>/.retainer/practices.md` is filled from the code, and in what
form — lives in [[task-cycle]] (the practices paragraph of the plan step), where practices are read on
every code task and the skill is not held behind `disable-model-invocation`. Retrofit only names the
trigger: a flood on legacy is the moment to distill the whole layer at once. The record form itself is
held by the `practices_form` gate step, not by this prose.

## Step 4 — the RATCHET journal (in `tooling.md`)

Each deferred phase/code is a LINE in the debt journal: what is deferred, why, the lift condition.
The journal **shrinks** as phases close. The gate is green at every stage, but new debt does not
pass: the active phase's WPS codes are already strict, and a new file must be clean by the enabled
categories.

## A TypeScript project

The same moves on a project with `package.json` and `tsconfig.json`. The target is the Node box that
`retainer new --node` lays down: `presets/node/biome.json.template`, `presets/node/tsconfig.json.template`,
`presets/node/gate.sh.template`, `presets/node/package.json.template`,
`presets/node/renovate.json.template` and the CI job `presets/ci/gitea-actions.gate-node.yml.template`.

### Step 0 — measure

```bash
bin/blast-radius.sh        # from the project root; code-directory arguments are not used on TS
```
The stack is picked by `package.json` + `tsconfig.json`; the counters run the project's own
`node_modules/.bin`: `tsc strict` (located errors of `tsc --noEmit --strict`), `biome lint` (errors +
warnings), `biome format` (files to reformat). Biome reads the project's `biome.json`, or its defaults
when there is none: to measure against the box, put `presets/node/biome.json.template` in place as an
uncommitted `biome.json` first, with the test runner's globals (`describe`, `it`, `expect` of vitest or
jest) listed in `javascript.globals`: otherwise `noUndeclaredVariables` counts every test call and
swamps the total. A counter that reads `not installed, not counted` or `no result, not counted` leaves
the verdict `none`: install the locked tree (`npm ci`) or fix the tsconfig, then measure again. A
project on prettier or eslint has no biome in its lock at all: adding the box's pinned
`@biomejs/biome` to its dev dependencies is an install the owner runs, since the guard refuses it. The
thresholds are the Python ones: few (≤ ~40) → fix at once, a flood → the phases below.

### Step 1 — adopt the cheap NOW

`biome format --write` (mechanical: one commit takes the whole format count) · the node gate
(`presets/node/gate.sh.template` → `scripts/gate.sh`) · the pinned dev tools and `renovate.json` from the
box · the gate-node CI job · git hooks · the `[rigor]` regulators. Five places where the box does not
fit legacy as is:
- **The `runtime` step wants Node 22.18 or later**, the floor for running `.ts` directly. A project with
  its own build sets that floor to its `engines.node`.
- **TypeScript 7 defaults `types` to empty**: a project that uses `process` or other Node globals needs
  `"types": ["node"]`, as the box's tsconfig has, or every such use is an error.
- **The `tests` step runs `node --test` over `test/**/*.test.ts`.** A project on vitest or jest keeps its
  own runner and globs in that step; a step that finds no test file is not a green suite.
- **The `tests` step counts coverage under `src/` only** (`--test-coverage-include='src/**'`, `find
  src`). A project whose code lives in `lib/` or `packages/*` gets a green step over nothing until both
  name its own root.
- **The `tests` step demands 100 % coverage and fails on any module no test loads.** On legacy it starts
  at the measured floor, with a RATCHET line raised as tests land.

The box's runtime flags (`module`/`moduleResolution: nodenext`, `verbatimModuleSyntax`,
`erasableSyntaxOnly`, `allowImportingTsExtensions`) describe running `.ts` directly on Node. A project
with its own build keeps its module settings: moving to them is a migration, not a ratchet phase.
Biome takes over from prettier and eslint. Prettier leaves in the same commit as `biome format
--write`, or two formatters rewrite each other's output; eslint stays, called from the gate's `lint`
step next to `biome ci`, until phase 1 closes, so the project is never without a linter. ⛔ On the node
box the guard holds `package.json`, `package-lock.json`, `tsconfig.json`, `biome.json` and `scripts/gate.sh` — the
very files each phase edits: the owner applies those edits by a key in the terminal.

### Step 2 — tsc flags and biome rules by phases

`tsconfig.json` and `biome.json` carry only what the current phase has turned on:

| Phase | `tsconfig.json` | `biome.json` | Why in this order |
|---|---|---|---|
| 1 | `strict: true`, `noFallthroughCasesInSwitch` | the box's `correctness` and `suspicious` rules, `security` | defects: null and undefined, implicit `any`, `==`, unused and undeclared names, duplicate keys, a fallthrough |
| 2 | `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`, `noImplicitOverride` | — | correct but loud on legacy: every index read becomes `T \| undefined` |
| 3 | — | the box's `complexity` rules, then any style group the project keeps | cleanups last |

Each phase: turn it on, fix, **a green gate**, a commit, the next phase — the Python rhythm. Step 0
counts only `--strict`: before phase 2, measure it with the phase's flags set and
`node_modules/.bin/tsc --noEmit -p .`. A tsc flag covers the whole project at once, so a phase 1 that
is itself a flood is taken by `strict`'s member flags: `strictNullChecks` first (real bugs),
`noImplicitAny` last (annotations) — the mypy order of step 3. A biome rule that is a PERMANENT
exception for some files goes into `overrides` with a rationale, as `WPS421` does on Python. Every
deferred flag or rule is a line in the RATCHET journal (step 4).

## A Go project

The same moves on a project with `go.mod`. The target is the Go box that `retainer new --go` lays down:
`presets/go/gate.sh.template`, `presets/go/go.mod.template` (its `tool` line for staticcheck and the
`require` that pins its version), `presets/go/renovate.json.template` and the CI job
`presets/ci/gitea-actions.gate-go.yml.template`. One module per project: the gate's `./...` skips a
nested module (a subdirectory with its own `go.mod`), while `gofmt -l .` still lists its files.

### Step 0 — measure

```bash
git clone <project> <throwaway dir> && cd <throwaway dir>   # the pin edits go.mod: the project stays untouched
go get -tool honnef.co/go/tools/cmd/staticcheck@<the version presets/go/go.mod.template requires>
go mod vendor              # only when the project keeps vendor/: the pin makes it inconsistent
bin/blast-radius.sh        # from the clone's root; code-directory arguments are not used on Go
```
The stack is picked by `go.mod` when there is no `package.json` + `tsconfig.json`. The counters: `gofmt`
(files `gofmt -l` lists, minus what the go tool skips), `go vet` (located findings), `staticcheck`
(located findings, run only as `go tool staticcheck`). An existing project does not pin staticcheck, and
without the pin its row reads `not installed, not counted` and the verdict is `none`: hence the pin
first, in a clone of the committed tree, which is deleted after. The guard judges `go get` as a new
dependency: the owner runs the pin. The pin raises the `go` line to the one staticcheck needs and lifts
the shared dependencies; adoption makes the same raise, so the count is the one the gate will give, and a
deprecation that exists only in a raised dependency is counted on purpose. A module that does not build,
in its own code or in a package it imports, gets the verdict `none — does not build`: fix the build
first, there is nothing to ratchet. The thresholds are the Python ones: few (≤ ~40) → fix at once, a
flood → the phases below.

### Step 1 — adopt the cheap NOW

`gofmt -l . | grep -vE '(^|/)(vendor|testdata)/' | xargs -r gofmt -w` (mechanical: one commit takes the
whole format count; `go fmt ./...` would miss a package built only on another platform) · `go mod tidy` ·
the staticcheck pin of step 0 made again in the project (the owner runs it), with `go mod vendor` after
it when the project vendors · the Go gate (`presets/go/gate.sh.template` → `scripts/gate.sh`) ·
`renovate.json` from the box · the gate-go CI job · git hooks · the `[rigor]` regulators. Places where
the box does not fit legacy as is:
- **The pin can raise the `go` line past the project's.** Below Go 1.22 that changes loop variables to one
  per iteration: a language migration, not a ratchet phase — take it as its own commit with the tests green.
- **The `extras` step runs `go mod verify` and `go mod tidy -diff`.** An untidy `go.mod` is red until the
  `go mod tidy` above lands.
- **The `lint` step's `gofmt -l .` lists `vendor/` and `testdata/` files too**, which the go tool and
  blast-radius skip and the format command above leaves alone. A project that keeps unformatted Go there
  (vendored code, malformed parser inputs) narrows that line in its gate to leave those two out.
- **The `tests` step demands 100 % statement coverage** (`COVERAGE_FLOOR=100` in `scripts/gate.sh`), and a
  package with no `_test.go` file counts at 0 %. On legacy it starts at the measured total, with a RATCHET
  line raised as tests land.

⛔ On the Go box the guard holds `go.mod`, `go.sum` and `scripts/gate.sh` — the files the steps above and
the phases below edit: the owner applies those edits by a key in the terminal.

### Step 2 — staticcheck groups and vet analyzers by phases

The box ships no `staticcheck.conf`: staticcheck runs its defaults (the `SA`, `S`, `ST` and `U` groups,
minus the checks staticcheck marks non-default: a few `ST` ones and `SA9003`, an empty branch). A
retrofit adds `staticcheck.conf` at the module root with only the current phase's groups, and adds that
file to the project's `protected` list in the same key edit — it is the ratchet's lever. A pattern stays
in its group: `S*` selects `S1…` checks, not `SA` or `ST`.

| Phase | `staticcheck.conf` `checks` | `go vet` | Why in this order |
|---|---|---|---|
| 1 | `["SA*", "-SA9003"]` | every analyzer | defects: misused APIs, deprecated calls, values never used, a wrong format verb |
| 2 | `["SA*", "-SA9003", "S*", "U*"]` | — | simplifications and unused code: correct but loud on legacy |
| 3 | `["inherit"]` plus the permanent exceptions, or the file deleted when there are none: the box's defaults add `ST` | — | style last; an explicit `ST*`, like a bare `SA*`, would also turn on checks the defaults leave off |

Each phase: turn it on, fix, **a green gate**, a commit, the next phase — the Python rhythm. A vet analyzer
that is itself a flood in phase 1 is deferred as `-<name>=false` on the gate's `go vet ./...` line (for
example `go vet -composites=false ./...`), with a RATCHET line, and comes back before phase 2 opens. A
staticcheck check that is a PERMANENT exception for some code takes a `//lint:ignore <check> <reason>`
line there, as `WPS421` does on Python; a check off for the whole project is a `-<check>` entry in
`checks` with its RATCHET line, kept after phase 3 as `["inherit", "-<check>"]`. The coverage floor rises
alongside the phases, by steps, and reaches 100 after phase 3. Every deferred group, analyzer or coverage
step is a line in the RATCHET journal (step 4).

## The invariant

Retrofit is the only place where a project is temporarily BELOW the new-project baseline (a
deliberate debt recorded in RATCHET). New projects are still full-strict from scratch. The ratchet is
up only: a phase's code, once enabled, is not turned back off without a line in the journal and the
owner's key.

## When NOT to apply

A new project — NOT here: it is full-strict out of the box (`retainer new`, ADR-0002), a ratchet is
unneeded and harmful. An existing one with FEW violations (≤~40) — fix at once, also not a phased
ratchet. retrofit is only "a flood on legacy".

Related: [[gate]], [[task-cycle]] (RATCHET/DoD), ADR-0002 (the large-retrofit fallback).

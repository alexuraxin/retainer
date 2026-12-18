<p align="center">
  <img src="docs/assets/showcase/banner.svg" width="100%" alt="Retainer — the whole grown-up dev process, in one box. A sunset over the ocean; a shortcut from task to done is refused, then the steps task, plan, code, review and done light up one by one.">
</p>

<p align="center">
  <a href=".claude-plugin/marketplace.json"><img alt="version" src="https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fraw.githubusercontent.com%2Falexuraxin%2FRetainer%2Fmain%2F.claude-plugin%2Fmarketplace.json&query=%24.plugins%5B0%5D.version&label=version&color=2f6fd0"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-2f6fd0"></a>
  <img alt="Claude Code plugin" src="https://img.shields.io/badge/Claude%20Code-plugin-16181d">
</p>

Claude Code with a senior team’s process built in: a tracker, plan review, real tests, a separate
reviewer, a merge gate and living docs. It all switches on by itself.

**Not promised — enforced.** Everything below is held by a hook, a gate or a script.

<p align="center">
  <img src="docs/assets/showcase/before-after.svg" width="100%" alt="Plain vibe coding versus Retainer: checking every step yourself becomes steps that run by themselves; broken done becomes tests that catch the bug; a deleted folder becomes a stopped command; code nobody can pick up becomes a project with a task, plan and docs behind every change; repeated mistakes become lessons that come back; wasted tokens go into the work.">
</p>

Skills and agents usually run when the model remembers them. Here the cycle calls them.

<p align="center">
  <img src="docs/assets/showcase/mechanized.svg" width="100%" alt="Every step is wired in and runs by itself: task, plan, code, review, merge and docs each have their role; a tracker lane keeps the trail, a hints lane points to the next move, a discipline lane holds the checks.">
</p>

<sub>**Enforced by:** hooks, a route that names the next step, gates.</sub>

Green has to mean something.

<p align="center">
  <img src="docs/assets/showcase/tests.svg" width="100%" alt="Tests that catch bugs: the code is changed on purpose, one operator; if a test turns red the test is real, if everything stays green a case is missing and the agent writes it.">
</p>

<sub>**Enforced by:** the “done” gate and a mutation probe.</sub>

AI code usually reads like nobody owns it. Not here.

<p align="center">
  <img src="docs/assets/showcase/readable.svg" width="100%" alt="A project a person can pick up: an architecture document kept current, an issue with a plan for every change, commits tied to tasks, linters and strict types preset, clean comments, and a complexity budget that keeps the code simple.">
</p>

<sub>**Enforced by:** task-numbered commits, a comment checker, preset linters.</sub>

<p align="center">
  <img src="docs/assets/showcase/tokens.svg" width="100%" alt="Tokens go into the work: without Retainer the agent reads file after file; with it the code graph answers, light changes take the light path, tests run only for what changed, and role agents can run on a cheaper model.">
</p>

<sub>**Enforced by:** the light path, targeted tests, a model per role.</sub>

<p align="center">
  <img src="docs/assets/showcase/autonomy.svg" width="100%" alt="Four autonomy levels from manual to marathon: fewer questions at each level, while review, tests and the guard stay on at every level.">
</p>

Marathon mode: walk away, and it merges only green work.

<p align="center">
  <img src="docs/assets/showcase/also-inside.svg" width="100%" alt="Also inside: a guard against the irreversible, hints at the right moment, a tracker included (Gitea or GitLab), a second opinion from another model, existing projects brought in step by step, and a settings page in the browser.">
</p>

Details: **[How it works](docs/HOW-IT-WORKS.md)**.

## Install

In the Claude Code chat:

```
/plugin marketplace add alexuraxin/Retainer
/plugin install retainer
```

In the Claude desktop app's **Add marketplace** window, enter `alexuraxin/Retainer` in the URL field, not the whole command.

Restart Claude Code, then:

```
/retainer:install
```

It sets up the rest with your OK. Then [connect a project](ONBOARDING.md) — about 15 minutes.

## Docs

[How it works](docs/HOW-IT-WORKS.md) · [Onboarding](ONBOARDING.md) · [Agent roles](docs/agent-roles.md) ·
[Skills](docs/SKILLS.md) · [Guard](docs/guard.md)

## License

[MIT](LICENSE)

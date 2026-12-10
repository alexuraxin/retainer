# Task cycle — when to stop and ask

Read before ending a turn on a question, a wait or a handoff. The core is `../SKILL.md`; this file holds the
rest of the rules the core names here.

## When to stop and ask — the rest

- **`auto`** — the list below is in force: ask, do not guess.
  How to ask: **one question at a time**, with a recommended answer for each. Facts
  (filesystem, code, configs, tool output) get yourself — leave the owner only what they
  decide. A batch of questions and a question whose answer is in the tree equally steal time.
- **`off`** — blocking questions are forbidden (a long autonomous run, no one to wait for).
  **Enforced, not advisory:** the Stop gate refuses a turn that ends in a question or in a wait form
  addressed to the owner while code edits lie in the working tree or the session has a task of its
  own — planning and grooming leave the tree clean, and a stop there is still a stop. A session
  that took its task with `retainer-task-start.sh` is judged in that task's tree, wherever its shell
  stands, unless the shell's own tree holds the session's edits. A handoff that IS legitimate
  declares its ground in the same message, on its own line:

      handoff: <code> — <what exactly is blocked>

  Codes — the machine form of the exception list below: `destructive` · `owner-key` · `native-deny` ·
  `self-approval` (merging your own PR) · `boundary` (the question is about the task boundary, not a
  fork; spent once the task's plan is checked — the boundary was confirmed at intake) · `pointless` (work under any assumption is knowingly useless). A code outside the registry is
  not a ground. A form that FAILED does not free the turn either: a misspelled code or a missing dash
  still refuses. What is checked is the presence, the form and the code — not the truth of the ground.
  A fresh turn is always judged; the refusal budget of three is spent only while the harness keeps
  re-entering the same turn, so one false positive does not jam the run and three refusals earlier in
  the session do not switch the judge off. The counter is not reset, so a later chain yields on its
  first repeat — the guarantee is about the fresh turn, not about every chain getting three.
  The only legitimate exit from a fork: an issue with the `open-question` label — fork, options, chosen
  default — and work continues by the default. Name the default in the PR and in the task comment.
  A cycle agent's verdict reads the same way: a "product choice" from plan-checker is not an owner's
  prohibition but a note that the choice is yours. A subagent can neither permit nor forbid.

**The decision itself goes through the question tool.** A handoff on a legitimate ground other than
`pointless` puts the owner's decision to them in the same turn with `AskUserQuestion` — the options,
the recommended one first — under either value of the gate. A fork inside the task is not such a
ground: under `off` it still goes to an `open-question` issue, and under `auto` it is asked the same
way, through the tool. The `handoff:` line stays in the text
for the gate, and it ends the text when the tool is unavailable (a headless run) or the question is
dismissed: the gate reads only the last message. A question left as a paragraph inside a status
report is not seen as a question. While it is open, each turn boundary repeats only the `handoff:`
line, with one more line when something changed — no "waiting" message. An empty turn is no answer:
without the line the standstill judge asks again on the third unchanged boundary. Under `auto` the
Stop gate checks it: a turn that ends by handing a decision over (a question on the last line, or a
wait form addressed to the owner near the end; the closing settings line does not count) is blocked
once with a reminder to ask through the tool, unless `AskUserQuestion` was the last tool the turn
called: the tool waits for its answer, so a question followed by more work asked something else. It needs no edits in the tree and no task. Under `off` the refusal texts carry the
rule. Under either value a turn with a correct `handoff:` line passes.

A wait on a MACHINE event — CI, a merge, a subagent — needs something that will wake the session,
under either value. On Gitea: `retainer-wait.sh ci <owner/repo> <sha>` or `pr <owner/repo> <N>`,
launched in the background; it always ends, on done, red or its deadline. Or wait inside the turn by
running it in the foreground with `--deadline 9`, under the 600 s cap of a foreground call. A
background agent, a monitor, a scheduled wakeup and a message sent with `notify_when_idle` wake the
session too; a hand-written background poll does not count. A turn that ends on such a wait with
nothing live to wake it is refused once per turn; an agent or a peer that has sent no notice for
an hour no longer counts. A wait on a person or a peer session whose message will
wake this one is said in one line, and the turn ends.

The cost of waiting is greater than the cost of a wrong default: a default is fixed by the next task,
idling is fixed by nothing. What `off` does NOT cancel: the irreversible and destructive (deleting
data, force-push, someone else's work), a resource the agent does not grant itself (the owner's key
to a protected file), the case where work under any assumption is knowingly pointless — and **the
confirmation of understanding of the task itself**: it is held by the separate `confirm_intake`
gate, and `ask_owner = off` does not quench it. Everything else is no reason to stop.

Cleaning your own trail (closing YOUR task, deleting YOUR merged branch) does not fall under
"destructive" — it is a flow step. Destructive here is someone else's and unrecoverable.

- An ambiguous requirement, a product choice not made → ask, do not guess.
- A task blocked (awaiting a decision/dependency) → label `in-progress`→`blocked` (and back on
  unblock); the `active-label` preflight accepts `blocked` on par with `in-progress` — a halt does
  not break enforcement.
- Data entered as input but output nowhere → issue + input→output map.
- A new runtime/dependency needed → the owner's decision, do not install it yourself.
- A decision looks like a forgotten loose end rather than a fact → ask, do not "fix" it in passing.
- Tests red / a migration landed / the server fell → rollback protocol, show the root cause, do not
  mask with edits on top (see [[guardrails]] and systematic-debugging).
- A guard refusal / a deferred edit of a protected file → a line in the error journal AT ONCE, in
  the moment.

## Handing a task to a peer session

A task handed to another session on this machine (a message to an idle session) opens with one
line, and nothing comes before it:

    #123 · a hand-off names its task on the first line

The task number, ` · `, a short title; the rest of the hand-off goes below it. This is the line the
owner sees first in that tab, and the one a later search of the transcripts finds by number.

The line does not name the tab. An agent cannot rename another session: `/rename` is typed by a
person in that tab, and `--name` is set only at launch. Nor does the harness take the tab's title from
a peer's message: sessions opened by a hand-off whose first line already carried the number got no
title from it, and when the harness writes a title, it is its own summary of the conversation. So the
sender's report to the owner lists every session it keeps busy, with its task and a command ready to
type in that tab:

| Session | Task | In that tab |
|---|---|---|
| worker-1 | #123 · a hand-off names its task on the first line | `/rename #123 hand-off names its task` |

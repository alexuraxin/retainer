#!/usr/bin/env python3
"""The price of a heavy step, named at the call -- and "answer first" when a question is open.

The failure it exists for
─────────────────────────
The owner asked a question whose answer was one command. The agent proposed a task, then "the next
release", then opened a side task with two plan checks and three review rounds; the release pull
request paid three extra full gate runs. Nothing on the way said what each step cost, so the
heaviest path was taken as readily as the lightest.

What is a heavy step
────────────────────
Recognised from the call, the heaviest kind first:

- a new issue -- `gh|tea|glab issue create`, or a POST whose `/issues` path ends there (a comment
  under `/issues/<n>/comments` is not a new issue);
- a pull request -- `gh pr create`, `tea pulls create`, `glab mr create`, or a POST whose `/pulls`
  or `/merge_requests` path ends there;
- a push -- `git push`. Whether the branch has an open pull request is not asked: that would be a
  network call on every push, so the price is worded for that case;
- a cycle role -- an `Agent`/`Task` call whose `subagent_type` is one of the five roles. A call
  with no `subagent_type` is not a role.

What is NOT recognised, named: a POST made by a script that builds the URL itself, an issue created
through an MCP tool, `gh api`, and `-XPOST` written without a space. A `git push --delete` is not
a step: it removes a branch and starts no run. Recognition reads the command's text, so a command
that merely carries the words is priced although it does nothing heavy -- a heredoc that writes
`git push` into a test file, a `curl -G --data-urlencode` search of `/issues`. A false price costs
one line; a refusal on it needs an open question as well.

Outside a tree the engine manages (no `.retainer/config.toml` up from `cwd`) the hook is silent, as
its sample is: the prices are the engine's cycle.

Two answers
───────────
1. The price: one line per kind, once per kind per turn. It goes to the owner (`systemMessage`,
   seen at the call) and to the agent (`additionalContext`). The agent reads a PreToolUse context
   together with the tool result, so the first step of a kind is priced after it is taken and
   every later one before.
2. Answer first: on the main thread, when the owner's last message is a question and no assistant
   text has followed it, the call is refused once with the price in the reason. The next attempt
   passes. This is the one place the hook departs from its sample (`write_advice.py`, which never
   cancels a call): the channel is a PreToolUse `permissionDecision: deny` with exit 0, not exit 2,
   which is the guard's fail-closed channel.

The refusal is decided only after its mark is written. A mark that cannot be written leaves the
price alone, so a broken state directory can never refuse twice.

Hints
─────
The same call also carries the one-line hints of `memory_hint.py`: memory notes and engine recipes
whose trigger the call fires, Write and Edit calls included. They are folded into this hook's
answer -- one call, one answer -- through the same once-mark and the same deny channel; that module
names their rules. A missing module means no hints, never a refusal.

What the transcript says
────────────────────────
Only its tail is read (the last 2 MB), and only after a call is recognised as heavy or fires a
hint. Every other call pays the interpreter start and a read of the memory notes' heads. The
owner's message is a `user` entry that is not meta, not a sidechain and not a compaction summary,
with text that does not start with `<`:
tool results, command echoes, cross-session messages and task notifications are not the owner. A
message typed while a turn runs is stored as a `queued_command` attachment, and it is the owner's
too unless it is marked meta. It is a question when it carries a `?` followed by a space or the
end. It is answered when an `assistant` entry after it carries text -- the hook cannot judge what
the text says. Other entries carry text as well (a copy of the request, a hook's context): they are
nobody's answer.

An owner message further back than the tail, or none at all, gives no refusal, and the price is
then said once per session instead of once per turn.

Fail-open: any other failure is silence and exit zero.
"""

# complexity: keep, step 3 — nothing in the tree prices a step before it is taken; stdlib does

from __future__ import annotations

import contextlib
import importlib
import json
import os
import re
import sys
from collections.abc import Iterator
from pathlib import Path
from types import MappingProxyType, ModuleType

# Harness event: values are heterogeneous (string / dict) -- the honest type is `object`.
Event = dict[str, object]

_HERE = Path(__file__).resolve().parent
# The hook is called by absolute path, so its directory is `sys.path[0]` already; loading the
# module by path (the corpus does) or a launch with `-P` drops it; the insertion keeps the hints.
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))
# Loaded by call, fail-open: without the module the price still works, with no hints.
_HINTS: ModuleType | None = None
with contextlib.suppress(ImportError):
    _HINTS = importlib.import_module("memory_hint")

_UTF8 = "utf-8"
# State lives where the write advisor keeps its turn marks: one home per engine.
STATE = Path.home() / ".cache" / "retainer" / "guard_state"
_TAIL = 2 * 1024 * 1024
_UNSAFE = re.compile(r"[^\w.-]+")
_QUESTION = re.compile(r"\?(?:\s|$)")
# Text the owner typed: anything that does not open with a tag.
_PLAIN = re.compile(r"\s*[^<\s]")
_AGENT_TOOLS = frozenset(("Agent", "Task"))
_OWNER = frozenset(("user", "attachment"))
# Entries that are nobody's word in this conversation: meta, a sidechain, a compaction summary.
_ASIDE = ("isMeta", "isSidechain", "isCompactSummary")
# Marker of a tree the engine is responsible for; outside one the hook is silent.
MARKER = Path(".retainer", "config.toml")
_ROLE = re.compile(r"retainer:(?:plan-checker|code-reviewer|merge-checker|tester|doc-updater)")
# A POST somewhere in the command, then the path. Anchored, so the lookahead is tried once.
_POSTED = r"\A(?=[\s\S]*(?:\bPOST\b|--data|\s-d\s))[\s\S]*"
_ENDS = r"(?![\w/?-])"
_BASH = (
    (
        "issue",
        re.compile(rf"\b(?:gh|tea|glab)\s+issues?\s+create\b|{_POSTED}/issues{_ENDS}"),
    ),
    (
        "pull",
        re.compile(
            rf"\b(?:gh\s+pr|tea\s+(?:pulls?|pr)|glab\s+mr)\s+create\b"
            rf"|{_POSTED}/(?:pulls|merge_requests){_ENDS}",
        ),
    ),
    ("push", re.compile(r"\bgit\s+(?:-[Cc]\s+\S+\s+)*push\b(?![^;&|\n]*--delete)")),
)
_PRICE = MappingProxyType(
    {
        "issue": (
            "Price of a new task: a plan check, review rounds, a merge check, and a full CI run"
            " (11-37 min on the one runner) for every head pushed."
        ),
        "pull": (
            "Price of a pull request: a full CI run (11-37 min on the one runner)"
            " and a merge check."
        ),
        "push": (
            "Price of a push: into a branch with an open pull request it starts a new full CI run"
            " (11-37 min) and the lock judges the new head from scratch."
        ),
        "role": "Price of a cycle role: one agent run from scratch, of the order of 100k tokens.",
    }
)
_ANSWER = (
    "Answer first: the owner's last message is a question, and this turn has no answer to it"
    " yet. Answer it, or give the command that settles it, before this step; if the step is"
    " still needed then, the next attempt passes. "
)


def _kind(event: Event) -> str:
    """Which heavy step the call is, in a tree the engine manages; empty -- none."""
    args = event.get("tool_input")
    if not isinstance(args, dict) or not _managed(event):
        return ""
    if event.get("tool_name") in _AGENT_TOOLS:
        role = str(args.get("subagent_type") or "")
        return "role" if _ROLE.fullmatch(role) else ""
    if event.get("tool_name") != "Bash":
        return ""
    command = str(args.get("command") or "")
    return next((kind for kind, pattern in _BASH if pattern.search(command)), "")


class _Transcript:
    """The tail of a session transcript, read newest first."""

    def __init__(self, path: str) -> None:
        with Path(path).open("rb") as stream:
            stream.seek(max(0, os.path.getsize(path) - _TAIL))
            self._lines = stream.read().splitlines()

    @classmethod
    def owner(cls, path: str) -> str:
        """The uuid of the owner's last message in the transcript at `path`; the hints' turn."""
        return cls(path).turn()[0]

    def turn(self) -> tuple[str, bool]:
        """The uuid of the owner's last message, and whether it is a question still unanswered."""
        answered = False
        for entry in self._entries():
            said = _said(entry)
            if not said:
                continue
            if entry.get("type") in _OWNER:
                question = bool(_QUESTION.search(said))
                return str(entry.get("uuid") or ""), question and not answered
            answered = answered or entry.get("type") == "assistant"
        return "", False

    def _entries(self) -> Iterator[Event]:
        """Main-thread entries, newest first; a line cut by the tail or not JSON is skipped."""
        for line in reversed(self._lines):
            with contextlib.suppress(ValueError):
                entry = json.loads(line)
                if isinstance(entry, dict) and not any(map(entry.get, _ASIDE)):
                    yield entry


def _said(entry: Event) -> str:
    """The plain text of an entry: text blocks that do not open with a tag."""
    queued = entry.get("attachment")
    message = entry.get("message")
    blocks = message.get("content") if isinstance(message, dict) else None
    if isinstance(queued, dict):
        blocks = None if queued.get("isMeta") else queued.get("prompt")
    if isinstance(blocks, str):
        blocks = [{"text": blocks}]
    if not isinstance(blocks, list):
        return ""
    texts = [str(block.get("text") or "") for block in blocks]
    return " ".join(filter(_PLAIN.match, texts)).strip()


def _managed(event: Event) -> bool:
    """Is the call made inside a tree the engine manages?"""
    cwd = Path(str(event.get("cwd") or "."))
    tree = (cwd, *cwd.parents)
    return any((up / MARKER).is_file() for up in tree)


def _once(slot: str, key: str) -> bool | None:
    """Mark `key` under `slot`: True -- first and marked, False -- seen, None -- unwritable."""
    path = STATE / _UNSAFE.sub("_", slot)
    with contextlib.suppress(OSError):
        if path.read_text(encoding=_UTF8) == key:
            return False
    with contextlib.suppress(OSError):
        STATE.mkdir(parents=True, exist_ok=True)
    try:
        path.write_text(key, encoding=_UTF8)
    except OSError:
        return None
    return True


def _decide(event: Event) -> Event:
    """The protocol answer for this call; empty -- nothing to say."""
    kind = _kind(event)
    if not kind:
        return {}
    owner, open_question = "", False
    transcript = str(event.get("transcript_path") or "")
    with contextlib.suppress(OSError):
        owner, open_question = _Transcript(transcript).turn()
    who = f"{event.get('session_id')}-{event.get('agent_id')}"
    if open_question and not event.get("agent_id") and _once(f"answer-{who}", owner):
        return {
            "systemMessage": _PRICE[kind],
            "hookSpecificOutput": {
                "permissionDecision": "deny",
                "permissionDecisionReason": _ANSWER + _PRICE[kind],
            },
        }
    if _once(f"price-{who}-{kind}", owner or who) is False:
        return {}
    return {
        "systemMessage": _PRICE[kind],
        "hookSpecificOutput": {"additionalContext": _PRICE[kind]},
    }


def main() -> None:
    """Entry point: exit 0 always; a refusal travels in the answer, not in the code."""
    said: Event = {}
    with contextlib.suppress(Exception):
        event = json.loads(sys.stdin.read() or "{}")
        said = _decide(event)
        if _HINTS is not None and _managed(event):
            said = _HINTS.fold(said, event, _once, _Transcript.owner)
    with contextlib.suppress(Exception):
        if said:
            inner = said["hookSpecificOutput"]
            if isinstance(inner, dict):
                inner["hookEventName"] = "PreToolUse"
            # Bytes, not text: an eight-bit locale would fail a text write of the dash.
            text = json.dumps(said, ensure_ascii=False)
            sys.stdout.buffer.write(text.encode(_UTF8))
        sys.stdout.close()
    sys.exit(0)


if __name__ == "__main__":
    main()

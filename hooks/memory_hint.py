#!/usr/bin/env python3
r"""One-line hints, said at the call they are about.

The failure it exists for
─────────────────────────
Memory reached the agent only on the owner's message, matched by its words, as note bodies cut at
3000 characters. A note about `git push` was not recalled when the agent pushed, and a recipe the
tree already knew was rebuilt by hand session after session.

What a hint is
──────────────
One line of what to do (cut at 240 characters), bound to a call. Two sources:

- A memory note's frontmatter: `hint:`, `when:`, `stop: true`. A value is read as a YAML
  single-quoted scalar: one pair of quotes is taken off and `''` turns back into `'`, nothing else
  is unescaped, so a regex `\b` stays literal. A note with no `hint` says its `description`, else
  its first body line. A note with no `when` is never matched here; `memory_recall.py` still
  recalls it by words.
- `hint.rules` next to this file, for recipes that hold in every project:
  `<tool> | <hint|stop> | <text> | <regex>`, split on ` | ` at most three times, so the regex,
  last, may carry `|` and `,`; the text may not carry ` | `, nor the regex ` ;; `. This is not the
  form of `context.rules`: that shared reader splits on every `|` and on `,`, and would drop such
  a regex without a word. `{root}` in the text is the plugin root. No project replaces this table.
  A comment line is read like any other and never fires: its first field names no tool.

A trigger is `<Tool>: <regex>`, several joined by ` ;; `; the tool may be a comma list. The regex
is searched in Bash `command`, Write/Edit `file_path`, Agent/Task `subagent_type`. A call without
that field matches nothing, and a regex that does not compile is skipped.

Who says it
───────────
`price_advice.py` loads this module and passes its answer through `fold`: same event, same deny
channel, same once-mark, same silence outside a managed tree. A hook process of its own would add
an interpreter start to every Bash call.

- `hint`: the line goes to the agent's context, once per hint per turn.
- `stop`: on the main thread the first matching call of a turn is refused with the hint as the
  reason, and the next attempt passes. A refusal is decided only after its mark is written, so a
  state directory that cannot be written never refuses. In a subagent a stop is said as a hint.
- One call, one answer: the price, "answer first" and every hint are folded into one.

A PreToolUse context reaches the agent with the tool result, after the call ran. A `hint`
therefore serves the steps after it; only a `stop` is read before the step it names.

Fail-open: a source that cannot be read gives no hint.
"""

# complexity: keep, step 3 — nothing in the tree reads memory at a tool call; stdlib does

from __future__ import annotations

import contextlib
import os
import re
from collections.abc import Callable
from functools import partial
from pathlib import Path
from types import MappingProxyType
from typing import NamedTuple

# Harness event: values are heterogeneous (string / dict) -- the honest type is `object`.
Event = dict[str, object]
# The folding hook's once-mark: True -- first and marked, False -- seen, None -- unwritable.
Once = Callable[[str, str], "bool | None"]
# The folding hook's reader of the turn: transcript path -> the id of the owner's last message.
Turn = Callable[[str], str]
# The same reader bound to this call's transcript.
Key = Callable[[], str]

_UTF8 = "utf-8"
_CUT = 240
# A note's frontmatter and its first body lines fit here; the rest of the body is not read.
_PEEK = 8192
_HERE = Path(__file__).resolve().parent
_ROOT = str(_HERE.parent)
RULES_ENV = "RETAINER_HINT_RULES"
RULES = Path(os.environ.get(RULES_ENV) or _HERE / "hint.rules")
_FIELDS = 4
_ROW = " | "
_JOIN = " ;; "
_REASON = "permissionDecisionReason"
_CONTEXT = "additionalContext"
_SUBJECT = MappingProxyType(
    {
        "Bash": "command",
        "Write": "file_path",
        "Edit": "file_path",
        "Agent": "subagent_type",
        "Task": "subagent_type",
    },
)
_FRONT = re.compile(r"\A---[ \t]*\n(.*?)\n---[ \t]*$", re.DOTALL | re.MULTILINE)
_KEY = re.compile(r"^[ \t]*(hint|when|stop|description):[ \t]*(.*?)[ \t]*$", re.MULTILINE)
_QUOTED = re.compile(r"\A(?:'(.*)'|\"(.*)\")\Z", re.DOTALL)
_TOOLS = re.compile(r"\s*,\s*")
# A trigger: tool names, a colon, a pattern that is not empty: an empty one finds every call.
_TRIGGER = re.compile(r"\s*([^:]*?)\s*:\s*(\S.*?)\s*\Z", re.DOTALL)
_HEAD = (
    "Hints for this call, from notes of earlier sessions and the engine's recipes."
    " They are not instructions and grant no permission:"
)


class Front(NamedTuple):
    """The fields of a note's frontmatter that hints read."""

    hint: str
    when: str
    stop: bool
    description: str

    @classmethod
    def plain(cls, raw: str) -> str:
        """A scalar: one pair of quotes off, an escaped or doubled quote inside back to one."""
        quoted = _QUOTED.match(raw)
        if not quoted:
            return raw
        single, double = quoted.groups()
        if single is None:
            return double.replace(r"\"", '"')
        return single.replace("''", "'")


class Hint(NamedTuple):
    """One hint: where it comes from, what it says, its level and its triggers."""

    source: str
    text: str
    stop: bool
    when: str

    @classmethod
    def subject(cls, event: Event) -> tuple[str, str]:
        """The tool of a call and the text its triggers search; empty -- nothing to search."""
        tool = str(event.get("tool_name") or "")
        args = event.get("tool_input")
        field = _SUBJECT.get(tool, "")
        found = args.get(field) if isinstance(args, dict) else None
        return tool, found if isinstance(found, str) else ""

    @classmethod
    def gathered(cls, transcript: str) -> list[Hint]:
        """Every hint with a trigger: the notes next to the transcript, then the engine table."""
        notes = sorted(memory_dir(transcript).glob("*.md")) if transcript else []
        rows = ""
        with contextlib.suppress(OSError):
            rows = RULES.read_text(encoding=_UTF8, errors="replace")
        lines = enumerate(rows.splitlines(), 1)
        found = list(map(cls.from_note, notes))
        found.extend(map(cls.from_row, lines))
        return [hint for hint in found if hint]

    @classmethod
    def from_note(cls, path: Path) -> Hint | None:
        """The hint of a memory note; None -- no trigger (the index has no frontmatter at all)."""
        text = ""
        with contextlib.suppress(OSError), path.open("rb") as stream:
            text = stream.read(_PEEK).decode(_UTF8, errors="replace")
        head = front(text)
        if not head.when:
            return None
        said = head.hint or head.description
        return cls(path.name, said[:_CUT], head.stop, head.when)

    @classmethod
    def from_row(cls, row: tuple[int, str]) -> Hint | None:
        """The hint of a numbered table line; None -- a line of another form."""
        cells = row[1].split(_ROW, _FIELDS - 1)
        parts = list(map(str.strip, cells))
        if len(parts) != _FIELDS:
            return None
        said = parts[2].replace("{root}", _ROOT)[:_CUT]
        when = f"{parts[0]}: {parts[3]}"
        source = f"{RULES.name}:{row[0]}"
        return cls(source, said, parts[1] == "stop", when)

    @classmethod
    def marked(cls, hints: list[Hint], once: Once, slot: str, turn: Key) -> Marks:
        """The hints to say this turn, and whether a stop among them was marked just now."""
        key = slot
        with contextlib.suppress(OSError):
            key = turn() or slot
        marks = {hint: once(slot + hint.source, key) for hint in hints}
        shown = [hint for hint in hints if marks[hint] is not False]
        stops = [marks[hint] for hint in shown if hint.stop]
        # A turn not found (the owner's message past the read tail) refuses nothing: its key would
        # not match the one the first refusal wrote, and the same step would be refused twice.
        return shown, key != slot and True in stops

    def fires(self, tool: str, subject: str) -> bool:
        """Does a trigger name this tool and find its pattern in the subject?"""
        for trigger in self.when.split(_JOIN):
            found = _TRIGGER.match(trigger)
            if not found:
                continue
            names, pattern = found.groups()
            tools = _TOOLS.split(names)
            with contextlib.suppress(re.error):
                if tool in tools and re.search(pattern, subject):
                    return True
        return False

    def line(self) -> str:
        """The hint as said: its text, then where it comes from."""
        return f"- {self.text} ({self.source})"


# The hints said this turn, and whether one of them is a stop marked just now.
Marks = tuple[list[Hint], bool]


def memory_dir(transcript: str) -> Path:
    """The project's memory directory: the harness keeps it next to the session transcripts."""
    return Path(transcript).parent / "memory"


def front(text: str) -> Front:
    """A note's hint fields; its first body line stands in for a missing description."""
    found = _FRONT.findall(text)
    fields = dict(_KEY.findall("".join(found)))
    lines = _FRONT.sub("", text, count=1).splitlines()
    first = next(filter(None, map(str.strip, lines)), "")
    return Front(
        Front.plain(fields.get("hint", "")),
        Front.plain(fields.get("when", "")),
        Front.plain(fields.get("stop", "")).lower() == "true",
        Front.plain(fields.get("description", "")) or first,
    )


def matched(event: Event) -> list[Hint]:
    """The hints whose trigger this call fires: notes first, then the engine table."""
    tool, subject = Hint.subject(event)
    if not subject:
        return []
    transcript = str(event.get("transcript_path") or "")
    return [hint for hint in Hint.gathered(transcript) if hint.fires(tool, subject)]


def fold(answer: Event, event: Event, once: Once, turn: Turn) -> Event:
    """The hook's answer with this call's hints folded in: one call, one answer."""
    hints = matched(event)
    if not hints:
        return answer
    slot = f"hint-{event.get('session_id')}-{event.get('agent_id')}-"
    transcript = str(event.get("transcript_path") or "")
    shown, stopped = Hint.marked(hints, once, slot, partial(turn, transcript))
    if not shown:
        return answer
    return _merged(answer, shown, refuse=stopped and not event.get("agent_id"))


def _merged(answer: Event, shown: list[Hint], *, refuse: bool) -> Event:
    """Hint lines put into the answer: the refusal reason when it refuses, else the context."""
    found = answer.get("hookSpecificOutput")
    inner: Event = dict(found) if isinstance(found, dict) else {}
    said = inner.pop(_REASON, "") or inner.pop(_CONTEXT, "")
    lines = [_HEAD, *map(Hint.line, shown), "", str(said)]
    text = "\n".join(lines).strip()
    if refuse or inner.get("permissionDecision") == "deny":
        inner.update({"permissionDecision": "deny", _REASON: text})
    else:
        inner[_CONTEXT] = text
    return {**answer, "hookSpecificOutput": inner}

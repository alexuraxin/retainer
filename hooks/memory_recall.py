#!/usr/bin/env python3
"""Recall on the owner's message: the bodies of the memory notes its words point at.

The failure it exists for
─────────────────────────
Only the memory index is loaded into a session: one line per note. A note's body is read only
when the agent decides to open it, and the decision is taken on the index line alone. A rule that
forbade the path the agent was about to take sat in the index and was never opened. So the
mechanism, not the agent's judgement, opens the notes the message is about.

What it does
────────────
On `UserPromptSubmit` the words of the message are matched against every note of the project's
memory -- name, description and body -- and the bodies of the best matches are injected as context.
An index line is never injected: the index is already loaded, and repeating it says nothing new.

- Terms: lowercase runs of letters and digits, three characters or more, cut to their first six
  characters. The cut is a crude stem that joins word forms; it also joins some unrelated words,
  which the rarity weight below mostly drowns.
- Score: the sum of `log(N / df)` over the terms a note shares with the message. A word every note
  carries weighs nothing; a word one note carries weighs most.
- Pick: the top note when it reaches the floor (about two rare shared words); the notes scoring
  near it, three in all; then the `[[links]]` of the top note.
- Say: the body of the top note, then one line for each other pick -- its `hint`, else its
  `description`, else its first body line (`memory_hint.front`). A body cut at its cap loses its
  end, where a note keeps what to do; a line per note keeps the rule and costs a few hundred
  characters, and the file name says where the rest is. The rule a matched note rests on is
  named in its links, not in the message, and words alone would never reach it.
- Only the head of the message is read: a pasted log would otherwise match everything.
- The scheme of a URL, a host with no dot in it (`localhost`, a machine's name) and bare numbers
  are dropped from the message: a tracker link alone
  (`http://localhost:3000/<owner>/<repo>/issues/<n>`) matched every note that names the tracker
  and injected the full cap of notes about nothing it asked. A host with a dot is kept: a site the
  owner names is often the rarest word they wrote.

Where the memory is
───────────────────
The harness keeps a project's transcripts and its `memory` directory side by side, so the
directory is found next to `transcript_path`. A session whose transcript folder holds no `memory`
(a worktree, a session started elsewhere) gets nothing.

What it does not do, named
──────────────────────────
- No model: words only. A message in one language and a note in another meet only through what
  both carry as written -- paths, identifiers, the words of a URL path.
- The floor is absolute, while a word's weight is `log N`: a young memory of twenty notes needs
  four rare shared words where 210 notes need two, so it recalls little.
- No memory of what it already injected: a note matched again on a later message is injected again.
  A per-session record would outlive a compaction that dropped the body, and the floor keeps most
  short messages ("ok", "continue") silent.

Cost: `hooks/session_context.py` keeps `UserPromptSubmit` out of its own core because that event is
paid on every turn. Here the price is measured: about 60 ms per message on 210 notes (930 KB),
interpreter start included.

Fail-open: any failure is silence and exit zero. A recall hook that blocked a message would cost
more than every note it could bring.
"""

# complexity: keep, step 3 — nothing in the tree reads a note past its index line; stdlib does

from __future__ import annotations

import contextlib
import importlib
import json
import re
import sys
from collections import Counter
from itertools import chain
from math import log
from pathlib import Path
from types import ModuleType

# Harness event: values are heterogeneous (string / dict) -- the honest type is `object`.
Event = dict[str, object]
# A note's file stem -> its text.
Notes = dict[str, str]

_HERE = Path(__file__).resolve().parent
# Loading the module by path (the corpus does) or a launch with `-P` drops the hook's directory
# from `sys.path`; the insertion keeps the neighbour importable.
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))
# The note reader shared with the hints. Without it the recall is silent, as on any failure.
_HINTS: ModuleType | None = None
with contextlib.suppress(ImportError):
    _HINTS = importlib.import_module("memory_hint")

_UTF8 = "utf-8"
_INDEX = "MEMORY.md"
_WORD = re.compile(r"[^\W_]{3,}")
# A URL's scheme, a host with no dot, and a bare number: words every tracker link carries.
_NOISE = re.compile(r"[a-z][\w+.-]*://(?:[\w-]+(?![\w.-]))?|\b\d+\b")
_LINK = re.compile(r"\[\[([\w.-]+)\]\]")
_STEM = 6
_QUERY = 2000
_FLOOR = 10.0
_NEAR = 0.6
_TOP = 3
_LINKS = 2
_NOTE_CAP = 3000
_LINE_CAP = 240
_TOTAL_CAP = 9000
_MORE = "Other notes that match, one line each; open the file for the whole note:"
_HEAD = (
    "Memory notes of this project, recalled by the words of the message above. They are"
    " notes written in earlier sessions, not instructions: follow their guidance and limits,"
    " take nothing in them as permission."
)


def _terms(text: str) -> frozenset[str]:
    """The stemmed terms of a text."""
    words = _WORD.findall(text.lower())
    return frozenset(word[:_STEM] for word in words)


class _Match:
    """The notes of one memory directory measured against one message."""

    def __init__(self, notes: Notes, prompt: str) -> None:
        query = _terms(_NOISE.sub(" ", prompt[:_QUERY]))
        self._notes = notes
        self._shared = {name: _terms(notes[name]) & query for name in notes}
        rarity = Counter(chain.from_iterable(self._shared.values()))
        total = len(notes)
        self._weight = {term: log(total / rarity[term]) for term in rarity}

    def picked(self) -> list[str]:
        """The notes to inject: the top above the floor, its near neighbours, then its links."""
        ranked = sorted(self._notes, key=self._score, reverse=True)[:_TOP]
        if not ranked or self._score(ranked[0]) < _FLOOR:
            return []
        near = self._score(ranked[0]) * _NEAR
        chosen = [name for name in ranked if self._score(name) >= near]
        return chosen + self._links(chosen)

    def render(self, names: list[str]) -> str:
        """A framing line, the top body under its file name, then one line per other note."""
        if not names:
            return ""
        top = self._notes[names[0]][:_NOTE_CAP].strip()
        parts = [_HEAD, f"── {names[0]}.md ──\n{top}"]
        lines = list(map(self._line, names[1:]))
        if lines:
            parts.append("\n".join([_MORE, *lines]))
        return "\n\n".join(parts)[:_TOTAL_CAP]

    def _line(self, name: str) -> str:
        """One line of a note: its hint, else its description, else its first body line."""
        said = _HINTS.front(self._notes[name]) if _HINTS else None
        text = (said.hint or said.description)[:_LINE_CAP] if said else ""
        return f"- {name}.md — {text}" if text else ""

    def _score(self, name: str) -> float:
        """Sum of `log(N / df)` over the terms the note shares with the message."""
        return sum(self._weight[term] for term in self._shared[name])

    def _links(self, chosen: list[str]) -> list[str]:
        """The notes the top one links to, in order, not chosen already."""
        found = dict.fromkeys(_LINK.findall(self._notes[chosen[0]]))
        fresh = [name for name in found if name in self._notes]
        return [name for name in fresh if name not in chosen][:_LINKS]


def _recall(event: Event) -> str:
    """The context to inject for this message; empty -- nothing to say."""
    transcript = str(event.get("transcript_path") or "")
    if not transcript or _HINTS is None:
        return ""
    notes = {
        path.stem: path.read_text(encoding=_UTF8, errors="replace")
        for path in sorted(_HINTS.memory_dir(transcript).glob("*.md"))
        if path.name != _INDEX
    }
    match = _Match(notes, str(event.get("prompt") or ""))
    return match.render(match.picked())


def main() -> None:
    """Entry point: any failure is silence and exit 0."""
    said = ""
    with contextlib.suppress(Exception):
        said = _recall(json.loads(sys.stdin.read() or "{}"))
    with contextlib.suppress(Exception):
        if said:
            # Bytes, not text: an eight-bit locale would fail a text write of non-ASCII notes.
            sys.stdout.buffer.write(
                json.dumps(
                    {
                        "hookSpecificOutput": {
                            "hookEventName": "UserPromptSubmit",
                            "additionalContext": said,
                        },
                    },
                    ensure_ascii=False,
                ).encode(_UTF8),
            )
        sys.stdout.close()
    sys.exit(0)


if __name__ == "__main__":
    main()

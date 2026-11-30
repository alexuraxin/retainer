#!/usr/bin/env python3
"""Relative paths after a `cd`: spelled from the `cd` target, so the harness judges the real file.

The harness resolves a relative path in a Bash command from the SESSION cwd, not from a `cd` inside
the same command. `cd ../other && sed -i ... docs/x.md` is judged as a write to `<cwd>/docs/x.md`;
when the session sits in a tree under a native deny, the call is refused for a file it never
touches, and the agent loses a turn guessing why.

The hook runs before that judgment, and the harness judges the command the hook hands back, deny
rules included. So the hook decides nothing: it returns the same command with each relative operand
prefixed by the directory the shell will be in. No `permissionDecision` is returned -- an `allow`
would skip the permission flow the harness still owes the call. The sibling hooks on the same event
(the guard, the advisor) run in parallel on the ORIGINAL command; a refusal of theirs still wins.

What gets a prefix: the operands of the verbs the harness judges as file writes, and redirect
targets, in the steps after a `cd <existing directory>` that left the session cwd. The prefix is
inserted, not re-spelled, so the operand keeps its own quotes and globs.

The directory is the one the TEXT names, so the hook rewrites only text it can read whole:
- a command holding an unquoted `#`, backslash, backtick or `(`, ANSI-C quoting `$'...'`, a
  background `&`, a shell keyword, a `builtin`/`command`/`eval`/`exec`/`time`/`source` prefix, a
  `cd` that is not the first word of its step, a `<<` inside quotes or one the heredoc pattern does
  not read, or under an exported `CDPATH` is left as it was;
- a `cd` it cannot follow (a variable, `cd -`, one with a leading assignment, one behind `&&`/`||`
  or in a pipeline) and a command it does not know -- `pushd`, a brace group `{`, an alias or a
  function that may change the directory -- stop the prefixing at that step: it and the later
  ones keep their spelling, the earlier ones keep their prefixes;
- a step with an option its table does not hold keeps its spelling: the option may take an
  argument.
`cd` itself is taken to be the shell builtin, and a known command to be the program of that name,
not an alias.

Fail-open: any failure is silence and exit 0. The hook cancels nothing.
"""

# complexity: keep, step 1 -- without it a `cd` to a stand makes each relative write a refusal

from __future__ import annotations

import contextlib
import importlib
import json
import os
import re
import shlex
import sys
from pathlib import Path
from types import ModuleType

# (kind, offset, raw text) and (words, redirect targets, [separator before, after]), as the lexer.
Token = tuple[str, int, str]
Step = tuple[list[Token], list[Token], list[str]]
# Harness event: values are heterogeneous -- the honest type is `object`.
Event = dict[str, object]

# A `cd` is followed only when it surely runs and the next step runs after it, in the same shell.
_CD_BEFORE = frozenset(("", ";", "\n"))
_CD_AFTER = frozenset(("", ";", "\n", "&&"))
_PLAIN_DIR = re.compile(r"^~?[\w./@+,:=%-]+$")
# A word that starts as a relative path: not absolute, not home, not a variable, not an option.
_RELATIVE = re.compile(r"^['\"]?[^\s/~$'\"-]")
# Quoted spans, by the same alternatives the lexer reads words with.
_QUOTED = re.compile(r"'[^']*'|\"(?:\\.|[^\"\\])*\"")
# A comment ends the command for the shell but not for the lexer; a backslash may join two lines
# into one step; a backtick or `$(` splices a command's output into a word, and a prefix in front
# of it would join two paths. Any of them keeps the whole command as it was.
_UNMODELED = re.compile(r"[`(#\\]")
# Words that bring control flow or run their arguments as a command: the directory after them
# cannot be told.
_OPAQUE = frozenset(
    (
        "if",
        "then",
        "elif",
        "else",
        "fi",
        "while",
        "until",
        "for",
        "do",
        "done",
        "case",
        "esac",
        "select",
        "function",
        "builtin",
        "command",
        "eval",
        "exec",
        "time",
        "source",
        ".",
    ),
)
# Commands after which the directory is still the one the text names. Anything else may be an alias
# or a function -- the shell snapshot carries aliases that `cd` -- and stops the prefixing. A path
# (`./run.sh`, `/bin/rm`) is a file to execute, never an alias.
_KNOWN = frozenset(
    (
        "sed",
        "cp",
        "mv",
        "rm",
        "rmdir",
        "mkdir",
        "touch",
        "tee",
        "ln",
        "chmod",
        "cat",
        "echo",
        "printf",
        "grep",
        "head",
        "tail",
        "wc",
        "ls",
        "git",
        "python3",
        "bash",
        "sh",
        "diff",
        "cmp",
        "sort",
        "find",
        "awk",
        "true",
        "false",
        "test",
        "[",
        "make",
        "ruff",
        "shellcheck",
    ),
)

# The neighbor is loaded by CALL after a path edit, as in `write_advice.py`: the hook may be
# loaded by path, where its directory is not on the path by itself.
_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))
_LEX: ModuleType | None = None
with contextlib.suppress(ImportError):
    _LEX = importlib.import_module("cd_paths_lex")


def _modeled(lex: ModuleType, masked: str, found: list[Step]) -> bool:
    """Can the directory of every step be told from the text?"""
    bare = _QUOTED.sub("", masked)
    if os.environ.get("CDPATH") or _UNMODELED.search(bare):
        return False
    # ANSI-C quoting `$'...\'...'` reads `\'` as a quote, which the quote pattern does not.
    hidden = bare.count("<<") != masked.count("<<")
    if "$'" in masked or hidden:
        return False
    heads = [lex.command_words(step[0])[:1] for step in found]
    inner = [lex.command_words(step[0])[1:] for step in found]
    if {word[2] for words in heads for word in words} & _OPAQUE:
        return False
    if "cd" in {word[2] for words in inner for word in words}:
        return False
    return "&" not in {sep for step in found for sep in step[2]}


def _followed(step: Step, names: list[str]) -> bool:
    """Is this `cd` one the shell surely runs, into a directory the text names?"""
    # A leading assignment (`CDPATH=x cd sub`) may steer the `cd`.
    first = step[0][0][2]
    if first != "cd" or len(names) != 2:
        return False
    before, after = step[2]
    plain = _PLAIN_DIR.match(names[1]) is not None
    return plain and before in _CD_BEFORE and after in _CD_AFTER


def _cd(lex: ModuleType, step: Step, here: str) -> str | None:
    """The directory after this step: `here` when it keeps it, None when it cannot be told."""
    names = [word[2] for word in lex.command_words(step[0])]
    if not names:
        return here
    if names[0] != "cd":
        known = names[0] in _KNOWN or "/" in names[0]
        return here if known else None
    if not _followed(step, names):
        return None
    target = os.path.join(here, os.path.expanduser(names[1]))
    return os.path.normpath(target) if os.path.isdir(target) else None


def _prefixes(lex: ModuleType, found: list[Step], cwd: str) -> dict[int, str]:
    """Offset of each relative operand -> the directory prefix it gets."""
    here: str | None = cwd
    edits: dict[int, str] = {}
    for step in found:
        # A step whose directory after it cannot be told gets no prefix either: an alias expands
        # in place, so its own redirect applies after the alias's `cd`.
        after = _cd(lex, step, str(here))
        if after is None:
            return edits
        if os.path.realpath(str(here)) != os.path.realpath(cwd):
            prefix = shlex.quote(os.path.join(str(here), ""))
            edits.update(
                (word[1], prefix)
                for word in lex.operands(step[0]) + step[1]
                if _RELATIVE.match(word[2])
            )
        here = after
    return edits


def _rewrite(command: str, cwd: str) -> str:
    """The command with relative operands prefixed; the input itself when nothing applies."""
    if _LEX is None:
        return command
    masked = _LEX.mask(command)
    found = [] if masked is None else _LEX.steps(masked)
    if masked is None or not _modeled(_LEX, masked, found):
        return command
    edits = _prefixes(_LEX, found, cwd)
    spelled = command
    for start in sorted(edits, reverse=True):
        spelled = "".join(
            (spelled[:start], edits[start], spelled[start:]),
        )
    return spelled


def _answer(event: Event) -> dict[str, object]:
    """The hook output for this call; empty -- nothing to change.

    The output keeps every other field of the tool input: `updatedInput` replaces the whole input,
    and a lost `timeout` or `run_in_background` would change the call. No cwd in the event, no
    directory to start from: nothing is rewritten.
    """
    args = event.get("tool_input")
    cwd = event.get("cwd")
    if event.get("tool_name") != "Bash":
        return {}
    if not isinstance(args, dict) or not cwd:
        return {}
    before = str(args.get("command", ""))
    after = _rewrite(before, str(cwd))
    if after == before:
        return {}
    updated = dict(args, command=after)
    return {"hookSpecificOutput": {"hookEventName": "PreToolUse", "updatedInput": updated}}


def main() -> None:
    """Entry point: fail-open, so any failure is silence and exit 0."""
    out: dict[str, object] = {}
    with contextlib.suppress(Exception):
        raw = sys.stdin.read() or "{}"
        out = _answer(json.loads(raw))
    # Write BYTES and close inside the suppression, as the advisor does: a text write fails on an
    # eight-bit locale, and a broken pipe surfaces at finalization, outside any suppression.
    with contextlib.suppress(Exception):
        if out:
            blob = json.dumps(out, ensure_ascii=False)
            sys.stdout.buffer.write(blob.encode("utf-8"))
        sys.stdout.close()
    sys.exit(0)


if __name__ == "__main__":
    main()

"""export_baseline: which files of the export the model has not judged under the current rules.

The semantic pass asks a paid model, and a publish used to ask about the whole showcase every
time, almost all of it unchanged since the last publish. Here the pass learns what it may skip.

The STAMP lives in the mirror's `.git` (never published) and holds APPROVALS, one per line:
`ok <tree> <fingerprint>` — "the model judged every file of this git tree clean under these
rules". The rules are the fingerprint: the pass's own modules (the question, the piece size, the
answer and allow-list handling, this file) and the known-public list. A pass is CHANGED only when
the published head's tree carries an approval under the current fingerprint; then only the files
that differ from it are asked. Everything else is a FULL pass, and says why.

Approvals are a SET, not one baseline: a clean scan that is never published (a dry-run, a refused
version, a red check after the scan, a refused push) adds its tree and keeps the published one,
so the publish that follows still finds its baseline. Old fingerprints are dropped: they can never
match again. Every failure here — git, an unreadable, garbled or torn stamp — reads as "no
approval": a full pass, never a skipped file.
"""

from __future__ import annotations

import hashlib
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import TYPE_CHECKING

_HERE = Path(__file__).resolve().parent
# The files whose edit changes what the model is asked or how its answer is read.
_RULES = (
    "retainer_export_scan.py",
    "export_pieces.py",
    "export_answer.py",
    "export_allow.py",
    "export_baseline.py",
)
_KEPT = 20  # approvals kept: a dry-run per publish leaves two, the rest is history
_ROW = re.compile("ok ([0-9a-f]+) ([0-9a-f]+)")
_RECORD = "ok {0} {1}"
_HEAD = ("rev-parse", "-q", "--verify", "HEAD^{tree}")
# Added and modified files between two trees, NUL-separated. A rename names its new path: the
# plumbing does not pair renames unless asked, so a moved file is a new file to ask about.
_DIFF = ("diff-tree", "-r", "-z", "--name-only", "--diff-filter=d")
# The tree the publish commits: its `git add -A` runs on an index holding the published head, which
# keeps a tracked file even when an ignore rule now covers it. An index built from nothing would
# drop that file, and its new content would be published unasked.
_BUILD = (("read-tree", "HEAD"), ("add", "-A"), ("write-tree",))
_NO_STAMP = "full (not a publication: no baseline asked for)"
_NO_HEAD = "full (no published head: not a git tree, or nothing published yet)"
_NO_RECORD = "full (no record of a judged showcase in this mirror yet)"
_UNJUDGED = "full (the published head was never judged under the current rules)"
_NO_DIFF = "full (git could not say what changed)"
_ASTRAY = "full (a changed path git names is not on disk)"
_CHANGED = "changed since the published tree {0} ({1} files)"
# An alias with `| None` exists for the type checker only: evaluated at runtime it fails on 3.9.
if TYPE_CHECKING:
    Scope = tuple[frozenset[str] | None, str]  # the paths to ask about (None: all), the mode line


def fingerprint(allow: list[str]) -> str:
    """The current rules: the pass's modules byte for byte plus the parsed known-public list."""
    digest = hashlib.sha256()
    for name in _RULES:
        digest.update((_HERE / name).read_bytes())
    digest.update("\n".join(allow).encode())
    return digest.hexdigest()


def _git(root: Path, args: tuple[str, ...], index: str = "") -> str | None:
    """Git output in `root`, decoded; None on any failure. `index` — a temporary index file."""
    env = dict(os.environ, GIT_INDEX_FILE=index) if index else None
    command = ("git", "-C", str(root), *args)
    try:
        done = subprocess.run(command, capture_output=True, env=env, check=True)
    except (OSError, subprocess.CalledProcessError):
        return None
    return done.stdout.decode("utf-8", "surrogateescape")


def _tree(root: Path) -> str | None:
    """The git tree the publish would commit, built in a temporary index (see `_BUILD`).

    Not the mirror's own index: its flags (skip-worktree, assume-unchanged) can hide a change.
    """
    with tempfile.TemporaryDirectory() as spare:
        index = str(Path(spare) / "index")
        done = [_git(root, step, index) for step in _BUILD]
    built = done[-1]
    return None if None in done or not built else built.strip()


def _approved(stamp: Path, mark: str) -> list[str]:
    """Trees approved under `mark`, oldest first. An unreadable or garbled stamp approves none."""
    try:
        text = stamp.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return []
    found = [_ROW.fullmatch(row) for row in text.splitlines()]
    return [hit[1] for hit in found if hit and hit[2] == mark]


def _refusal(allow: list[str], stamp: Path | None, head: str) -> str:
    """Why the published head cannot serve as the baseline: the full-pass reason, or empty."""
    if stamp is None:
        return _NO_STAMP
    if not head:
        return _NO_HEAD
    if not stamp.is_file():
        return _NO_RECORD
    if head not in _approved(stamp, fingerprint(allow)):
        return _UNJUDGED
    return ""


def scope(root: Path, allow: list[str], stamp: Path | None) -> Scope:
    """Which files to ask about → (relative paths, None for all; the mode line).

    The changed ones when the published head is approved under the current rules, else all.
    """
    head = (_git(root, _HEAD) or "").strip() if stamp else ""
    refused = _refusal(allow, stamp, head)
    if refused:
        return None, refused
    built = _tree(root)
    names = _git(root, (*_DIFF, head, built)) if built else None
    if names is None:
        return None, _NO_DIFF
    only = frozenset(filter(None, names.split("\0")))
    # The names are git's, and the files are opened by them: a lookup on a disk that ignores case
    # and normalization finds them under any spelling, and one that finds nothing is not "clean".
    if not all(os.path.lexists(root / name) for name in only):
        return None, _ASTRAY
    return only, _CHANGED.format(head[:7], len(only))


def approve(root: Path, allow: list[str], stamp: Path | None, summary: str) -> None:
    """Record that the export as it stands was judged clean. A failed write costs a full pass."""
    built = _tree(root) if stamp else None
    if stamp is None or built is None:
        return
    mark = fingerprint(allow)
    trees = [tree for tree in _approved(stamp, mark) if tree != built]
    trees.append(built)
    rows = [_RECORD.format(tree, mark) for tree in trees[-_KEPT:]]
    text = "\n".join([*rows, f"summary {summary}", ""])
    try:
        stamp.write_text(text, encoding="utf-8")
    except OSError as failed:
        sys.stderr.write(f"⚠ baseline not recorded ({failed}): the next publish asks in full\n")

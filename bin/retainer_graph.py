"""The line of each edge in a `graphify explain` answer.

Input: the answer on stdin, the path of the graph it was read from as the first argument. Output:
the same answer, each neighbour line followed by the place its edge was extracted at, `file:line`:
the call site of a `calls` edge, the definition line of a `contains` one. graphify keeps the place
in the graph and prints none.

Two neighbours with one label (`__init__()`) are one key here, so each of their lines carries the
places of both: every place printed is still a real edge of the node.

The output is written once, at the end. Any failure -- a graph that cannot be read or has another
shape, an answer that does not decode -- exits non-zero with nothing on stdout, and the wrapper
prints graphify's answer as it came.
"""

# complexity: keep, step 3 — stdlib json and re; graphify prints no place, and the wrapper is shell

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

_ID = re.compile(r"^\s+ID:\s+(?P<id>\S+)\s*$")
_NEIGHBOUR = re.compile(
    r"^\s+(?P<arrow>-->|<--) (?P<label>.+) \[(?P<relation>[^\]]*)\] \[[^\]]*\]$",
)
_LINE = re.compile(r"L(?P<number>\d+)")

Key = tuple[str, ...]
Places = dict[Key, list[str]]


def _labelled(entry: dict[str, Any]) -> tuple[str, str]:
    """(id, label) of a graph node; a node without a label is named by its id, as graphify does."""
    name = str(entry["id"])
    return name, str(entry.get("label", name))


class _Graph:
    """The links of a graph, keyed the way `graphify explain` prints a node's neighbours."""

    def __init__(self, graph: dict[str, Any]) -> None:
        """Index the labels; keep the links."""
        self._labels = dict(map(_labelled, graph["nodes"]))
        self._links: list[dict[str, Any]] = graph["links"]

    def places(self, node: str) -> Places:
        """The places of the links touching the node, by (arrow, neighbour label, relation)."""
        found: Places = {}
        for link in self._links:
            key = self._key(link, node)
            place = self._place(link)
            if key and place:
                found.setdefault(key, []).append(place)
        return found

    def _key(self, link: dict[str, Any], node: str) -> Key | None:
        relation = str(link["relation"])
        if link.get("source") == node:
            return ("-->", self._label(link.get("target")), relation)
        if link.get("target") == node:
            return ("<--", self._label(link.get("source")), relation)
        return None

    def _label(self, other: object) -> str:
        return self._labels.get(str(other), str(other))

    def _place(self, link: dict[str, Any]) -> str:
        """`file:line` of a link, or empty when it carries no place."""
        found = _LINE.fullmatch(str(link.get("source_location") or ""))
        source = link.get("source_file") or ""
        if found is None or not source:
            return ""
        number = found.group("number")
        return f"{source}:{number}"


def _node(lines: list[str]) -> str:
    """The node id from the `ID:` line; empty when there is none: it matches no link."""
    for line in lines:
        found = _ID.match(line)
        if found:
            return found.group("id")
    return ""


def _with_place(line: str, places: Places) -> str:
    """A neighbour line with the places of its edge appended; any other line as it is."""
    text = line.rstrip("\n")
    found = _NEIGHBOUR.match(text)
    if found is None:
        return line
    where = places.get(found.group("arrow", "label", "relation"))
    if not where:
        return line
    joined = ", ".join(where)
    tail = line.removeprefix(text)
    return f"{text}  {joined}{tail}"


def annotate(answer: str, graph: dict[str, Any]) -> str:
    """The answer with the places appended to its neighbour lines."""
    lines = answer.splitlines(keepends=True)
    places = _Graph(graph).places(_node(lines))
    return "".join(_with_place(line, places) for line in lines)


def main() -> None:
    """Print the annotated answer in one write, or fail with nothing printed."""
    source = Path(sys.argv[1]).read_text(encoding="utf-8")
    graph = json.loads(source)
    answer = sys.stdin.read()
    sys.stdout.write(annotate(answer, graph))


if __name__ == "__main__":
    main()

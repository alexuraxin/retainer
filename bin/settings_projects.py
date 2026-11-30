"""The settings server's managed projects: the allowlist, a project's config, its tracker links.

The allowlist is the managed-repos registry, read on every request. A project's tracker links
come from `retainer-state.sh links --taken`, so the remote parse and the state key stay in one
place: `tasks` is the tracker's task list, `taken` the tasks some session of the project holds,
each dated by its marker. No network is touched; a failure is a project with no links.
"""

# complexity: keep, step 2 — the settings server is at its size limits; the projects live beside it

from __future__ import annotations

import os
import re
import subprocess
from collections.abc import Callable
from pathlib import Path
from urllib.parse import unquote

UTF8 = "utf-8"
_repos_env = os.environ.get("RETAINER_MANAGED_REPOS")
_default_repos = Path.home() / ".config" / "retainer" / "managed-repos"
MANAGED_REPOS = Path(_repos_env) if _repos_env else _default_repos
STATE_SCRIPT = Path(__file__).resolve().parent / "retainer-state.sh"
# A handful of git reads and a directory listing per project; a slow one costs only its links.
LINKS_TIMEOUT = 5
_TASKS_RE = re.compile(r"^tasks (\S+)$", re.MULTILINE)
_TAKEN_RE = re.compile(r"^taken (\d+) (\S+) (\S+)$", re.MULTILINE)
# A line break left after the file's own line end is taken out: the ends are mixed.
_BREAK = re.compile(r"[\r\n]")
_MISSING = "no .retainer/config.toml"


def managed_repos() -> list[Path]:
    """Allowlist projects from the managed-repos registry (# — comment, blanks skipped).

    Absolute paths.
    """
    if not MANAGED_REPOS.is_file():
        return []
    picked: list[Path] = []
    for line in MANAGED_REPOS.read_text(encoding=UTF8).splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            picked.append(Path(stripped).expanduser())
    return picked


def rigor_file(project: str) -> Path | None:
    """The project's config path; None when the project is outside the allowlist.

    One call for the read and for the write, so the two cannot drift on the form of a path.
    """
    if project not in {str(repo) for repo in managed_repos()}:
        return None
    return Path(project) / ".retainer" / "config.toml"


def rewrite(repo: Path, edit: Callable[..., str], *args: object) -> str | None:
    """Pass one project's config through `edit(text, *args)` and write it back; None, or why not.

    A missing config is refused, never created. The text is edited with LF ends and written back
    with the file's own end; a file whose breaks are not all one end is refused. A ValueError from
    `edit` is a refusal, its text the reason.
    """
    config = repo / ".retainer" / "config.toml"
    try:
        text = config.read_bytes().decode(UTF8)
    except (OSError, UnicodeDecodeError) as err:
        return _MISSING if isinstance(err, FileNotFoundError) else "config unreadable"
    newline = "\r\n" if "\r\n" in text else "\n"
    if _BREAK.search(text.replace(newline, "")):
        return "mixed line ends"
    try:
        edited = edit(text.replace(newline, "\n"), *args)
    except ValueError as err:
        return str(err)
    try:
        config.write_bytes(edited.replace("\n", newline).encode(UTF8))
    except OSError:
        return "config unwritable"
    return None


def rigor_query(path: str) -> Path | None:
    """`rigor_file` for a `/rigor?project=` request path.

    One parameter by contract, so the route is read without a full query parser. The page sends
    encodeURIComponent, which writes a space as %20 — unquote, never unquote_plus.
    """
    return rigor_file(unquote(path.partition("project=")[2]))


def _parse(said: str) -> dict[str, object]:
    """The links answer as JSON fields; empty when it names no task list."""
    tasks = _TASKS_RE.search(said)
    if not tasks:
        return {}
    taken = [
        {"number": number, "since": since, "url": url}
        for number, since, url in _TAKEN_RE.findall(said)
    ]
    return {"tasks": tasks.group(1), "taken": taken}


def _links(repo: Path, env: dict[str, str]) -> dict[str, object]:
    """One project's tracker links; empty on any failure."""
    try:
        done = subprocess.run(
            ["bash", str(STATE_SCRIPT), "links", str(repo), "--taken"],
            capture_output=True,
            text=True,
            timeout=LINKS_TIMEOUT,
            check=False,
            env=env,
        )
    except (OSError, subprocess.SubprocessError):
        return {}
    return _parse(done.stdout)


def projects(config: Path) -> list[dict[str, object]]:
    """The `/projects` answer: every allowlisted project that exists, with its tracker links.

    The links script reads `config`, the file the server writes, so the links follow the tracker
    address saved on the page; a `GITEA_URL` in the server's environment still overrides it.
    """
    env = {**os.environ, "RETAINER_CONFIG": str(config)}
    return [
        {"path": str(repo), "name": repo.name, **_links(repo, env)}
        for repo in filter(Path.is_dir, managed_repos())
    ]

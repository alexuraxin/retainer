"""The settings server's keys and its origin check.

Four keys go in through the settings page, each into its own fixed file under
`~/.config/retainer/` with mode 600; nothing here returns a value. A POST is accepted from no
Origin (a local client) or from the server's own loopback origin, compared by scheme, host and
port: a prefix match let `http://localhost.evil.com` write.
"""

# complexity: keep, step 2 — the settings server is at its size limits; the keys live beside it

from __future__ import annotations

import json
import os
import re
import tempfile
from http import HTTPStatus
from pathlib import Path
from types import MappingProxyType
from urllib.parse import urlsplit

_UTF8 = "utf-8"
LOOPBACK_HOSTS = frozenset(("127.0.0.1", "localhost"))
_KEYS_DIR = Path.home() / ".config" / "retainer"
_DEEPSEEK_FILE = os.environ.get("RETAINER_DEEPSEEK_KEY_PATH") or _KEYS_DIR / "deepseek_key"
# Each key: its fixed file and the environment variable its readers take first, the same ones
# retainer_token, gitlab-flow, retainer-publish, check-donors and second_opinion use. GitLab has no
# variable of its own: a project names its own token.
KEYS = MappingProxyType(
    {
        "gitea": (_KEYS_DIR / "gitea_token", "GITEA_TOKEN"),
        "gitlab": (_KEYS_DIR / "gitlab_token", ""),
        "github": (_KEYS_DIR / "github_token", "GITHUB_TOKEN"),
        "deepseek": (Path(_DEEPSEEK_FILE), "DEEPSEEK_API_KEY"),
    },
)
# A key is one run of visible ASCII: no spaces, no line breaks, at most 512 characters.
_KEY_FORM = re.compile(r"\A[\x21-\x7e]{1,512}\Z")
_ERROR = "error"
_REFUSED = "the key is empty, too long or holds spaces"
_UNKNOWN = 'expected {"name": ...} naming gitea, gitlab, github or deepseek'
_UNWRITABLE = "the key file could not be written"
_ROOT_PATHS = frozenset(("", "/"))
# The answer in the order the server replies with it: the JSON body, then the status.
Answer = tuple[dict[str, object], HTTPStatus]


def origin_allowed(origin: str, port: int) -> bool:
    """No Origin, or exactly http://<loopback host>:<this server's port>."""
    if not origin:
        return True
    parts = urlsplit(origin)
    try:
        origin_port = parts.port
    except ValueError:
        return False
    same_host = parts.scheme == "http" and parts.hostname in LOOPBACK_HOSTS
    return same_host and origin_port == port and not parts.username and parts.path in _ROOT_PATHS


def key_status(path: Path, env: str) -> str:
    """Where one key comes from; the environment wins, as in its readers."""
    if os.environ.get(env, "").strip():
        return "environment"
    try:
        stored = path.read_text(encoding=_UTF8).strip()
    except OSError:
        return "missing"
    return "set" if stored else "missing"


def status() -> dict[str, object]:
    """GET /key-status: where each key comes from, never a key."""
    return {name: key_status(*key) for name, key in KEYS.items()}


def save(body: bytes) -> Answer:
    """POST /save-key: write the key through a temp file and a rename, so it ends at mode 600."""
    request = _request(body)
    key = KEYS.get(str(request.get("name")))
    if key is None:
        return {_ERROR: _UNKNOWN}, HTTPStatus.BAD_REQUEST
    secret = request.get("key")
    secret = secret.strip() if isinstance(secret, str) else ""
    if not _KEY_FORM.match(secret):
        return {_ERROR: _REFUSED}, HTTPStatus.BAD_REQUEST
    try:
        _store(key[0], secret)
    except OSError:
        return {_ERROR: _UNWRITABLE}, HTTPStatus.INTERNAL_SERVER_ERROR
    return {"ok": True, **status()}, HTTPStatus.OK


def delete(body: bytes) -> Answer:
    """POST /delete-key: remove one key's file."""
    key = KEYS.get(str(_request(body).get("name")))
    if key is None:
        return {_ERROR: _UNKNOWN}, HTTPStatus.BAD_REQUEST
    key[0].unlink(missing_ok=True)
    return {"ok": True, **status()}, HTTPStatus.OK


def _request(body: bytes) -> dict[str, object]:
    """The JSON object of a POST body; anything else reads as an empty one, which names no key."""
    try:
        parsed = json.loads(body or b"{}")
    except ValueError:
        return {}
    return parsed if isinstance(parsed, dict) else {}


def _store(path: Path, secret: str) -> None:
    """Write through a temp file and a rename; a failed write leaves no copy of the key behind."""
    path.parent.mkdir(parents=True, exist_ok=True)
    prefix = f".{path.name}."
    descriptor, staged = tempfile.mkstemp(dir=path.parent, prefix=prefix)
    try:
        # The rename lands on the same inode the stream writes to, after the flush.
        with os.fdopen(descriptor, "w", encoding=_UTF8) as stream:
            stream.write(f"{secret}\n")
            stream.flush()
            os.replace(staged, path)
    except OSError:
        # The temp file holds the key: a failed write or rename must not leave that copy behind.
        Path(staged).unlink(missing_ok=True)
        raise

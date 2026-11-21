#!/usr/bin/env bash
# retainer: raise exact lint pins to the newest settled release, and propose it as a pull request.
# complexity: keep, step 7 — without it a pin moves only by hand, and a looser pin lets a release move the verdict
#
#   retainer-lint-bump.sh <requirements file>...        rewrite the `name==version` lines in place
#   retainer-lint-bump.sh --pr <requirements file>...   also commit on lint-bump-<date>, push, open a PR
#   --names-from <file>   move only the tools pinned in <file> (the ones a gate there actually runs)
# exit 0 — done: one `name old -> new` line per change on stdout, nothing when every pin is current
#      · 1 — the index, git or the tracker failed: a failed lookup rewrites no file; with --pr a failure
#      after the push leaves the pushed branch, and the message names the step · 2 — usage
#
# A release is taken once it is RETAINER_BUMP_MIN_AGE_DAYS old (default 7): the same buffer the
# python preset sets for uv, because a one-day-old release is the window a poisoned package lives in.
# Pre-releases, post/dev/local versions and yanked releases are never taken, and a pin is never
# lowered. Only the version is rewritten: the comment keeps its column.
#
# The index is RETAINER_PYPI_URL (default https://pypi.org/pypi), read as <base>/<name>/json.
# Every name is resolved before any file is written, so a failed lookup leaves every file as it was.
#
# --pr talks to a Gitea repository API: BUMP_API (…/api/v1/repos/<owner>/<repo>) and BUMP_TOKEN. The
# token must belong to a user: Gitea starts no workflow for an event made with a job's own token, so a
# pull request opened with it gets no gate. One bump pull request stays open at a time: one with the
# same title already proposes this bump, and the older ones are closed with a pointer to the new one.
# An open bump that carries commits beyond the bump's own is someone's fixes: it is neither closed nor
# overwritten, and the new bump waits for it. BUMP_NOTE, when set, is appended to the body: what the
# repository's lock asks of such a pull request beyond the pins.
# The pull request is never merged here; it goes through the lock like any other.
set -uo pipefail

PR=0
ONLY=""
usage(){ echo "usage: retainer-lint-bump.sh [--pr] [--names-from <file>] <requirements file>..." >&2; exit 2; }
while [ "$#" -gt 0 ]; do
  case "$1" in
    --pr) PR=1; shift ;;
    --names-from) [ -f "${2:-}" ] || usage; ONLY="$2"; shift 2 ;;
    *) break ;;
  esac
done
[ "$#" -gt 0 ] || usage
for f in "$@"; do
  [ -f "$f" ] || { echo "✗ no such requirements file: $f" >&2; exit 2; }
done
if [ "$PR" = 1 ]; then
  [ -n "${BUMP_API:-}" ] && [ -n "${BUMP_TOKEN:-}" ] \
    || { echo "✗ --pr needs BUMP_API and BUMP_TOKEN in the environment" >&2; exit 2; }
fi

changes="$(BUMP_ONLY="$ONLY" python3 - "$@" <<'PY'
import datetime
import json
import os
import re
import sys
import urllib.request

PIN = re.compile(r"^(?P<name>[A-Za-z0-9][A-Za-z0-9._-]*)==(?P<ver>[^\s#;]+)(?P<rest>.*)$")
FINAL = re.compile(r"^\d+(\.\d+)*$")
BASE = os.environ.get("RETAINER_PYPI_URL", "https://pypi.org/pypi").rstrip("/")
AGE = datetime.timedelta(days=int(os.environ.get("RETAINER_BUMP_MIN_AGE_DAYS", "7")))
NOW = datetime.datetime.now(datetime.timezone.utc)


def key(version):
    # 2.4 and 2.4.0 are one release: trailing zeros do not order.
    parts = [int(part) for part in version.split(".")]
    while len(parts) > 1 and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


def stamp(row):
    text = str(row.get("upload_time_iso_8601") or row.get("upload_time") or "")
    when = datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))
    return when if when.tzinfo else when.replace(tzinfo=datetime.timezone.utc)


def settled(name):
    with urllib.request.urlopen("{0}/{1}/json".format(BASE, name), timeout=30) as resp:
        meta = json.load(resp)
    best = None
    for version, rows in (meta.get("releases") or {}).items():
        live = [row for row in rows if not row.get("yanked")]
        if not FINAL.match(version) or not live:
            continue
        if NOW - min(stamp(row) for row in live) < AGE:
            continue
        if best is None or key(version) > key(best):
            best = version
    return best


def realign(rest, old, new):
    # The comment keeps its column; at least one space stays before it.
    spaces = len(rest) - len(rest.lstrip(" "))
    if not spaces or not rest.lstrip(" ").startswith("#"):
        return rest
    return " " * max(1, spaces + len(old) - len(new)) + rest.lstrip(" ")


def pinned(text):
    return {m.group("name") for m in map(PIN.match, text.splitlines()) if m}


texts = {path: open(path, encoding="utf-8").read() for path in sys.argv[1:]}
for path, text in texts.items():
    if not pinned(text):
        sys.stderr.write("! {0}: no exact pins (name==version) -- nothing here moves\n".format(path))
names = sorted(set().union(*map(pinned, texts.values())))
if os.environ.get("BUMP_ONLY"):
    names = sorted(set(names) & pinned(open(os.environ["BUMP_ONLY"], encoding="utf-8").read()))
newest = {}
for name in names:
    try:
        newest[name] = settled(name)
    except Exception as err:  # any failure of one lookup stops the whole bump
        sys.stderr.write("✗ {0}: the index did not answer ({1})\n".format(name, err))
        sys.exit(1)

changed, rewritten = set(), {}
for path, text in texts.items():
    lines = text.split("\n")
    for index, line in enumerate(lines):
        m = PIN.match(line)
        if not m:
            continue
        old, new = m.group("ver"), newest.get(m.group("name"))
        if new is None or not FINAL.match(old) or key(new) <= key(old):
            continue
        rest = realign(m.group("rest"), old, new)
        lines[index] = "{0}=={1}{2}".format(m.group("name"), new, rest)
        changed.add("{0} {1} -> {2}".format(m.group("name"), old, new))
    if "\n".join(lines) != text:
        rewritten[path] = "\n".join(lines)
for path, text in rewritten.items():
    with open(path, "w", encoding="utf-8") as out:
        out.write(text)
for row in sorted(changed):
    print(row)
PY
)" || exit 1

[ -n "$changes" ] || exit 0
printf '%s\n' "$changes"
[ "$PR" = 1 ] || exit 0

# ── --pr: one bump pull request ─────────────────────────────────────────────────────────────────
api(){ # api <method> <path> [json body] — the tracker answer on stdout; fails on an HTTP error
  if [ -n "${3:-}" ]; then
    curl -q -fsS --max-time 30 -X "$1" -H "Authorization: token $BUMP_TOKEN" \
      -H 'Content-Type: application/json' --data "$3" "$BUMP_API$2"
  else
    curl -q -fsS --max-time 30 -X "$1" -H "Authorization: token $BUMP_TOKEN" "$BUMP_API$2"
  fi
}
field(){ python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }
jsonify(){ python3 -c 'import json,sys; print(json.dumps(dict(zip(sys.argv[1::2], sys.argv[2::2])), ensure_ascii=False))' "$@"; }
restore(){ git checkout -q -- "$@" 2>/dev/null || true; }

title="lint bump: $(printf '%s\n' "$changes" | sed 's/ -> / → /' | paste -sd ',' - | sed 's/,/, /g')"
branch="lint-bump-$(date -u +%Y-%m-%d)"
base="$(api GET "" | field default_branch)" || { echo "✗ the tracker did not name the default branch" >&2; restore "$@"; exit 1; }
bumps(){ # bumps — open bump pull requests, one `number<TAB>branch<TAB>title` line each, every page
  local page=1 rows
  while [ "$page" -le 20 ]; do
    rows="$(api GET "/pulls?state=open&limit=50&page=$page" | python3 -c '
import json, sys
found = json.load(sys.stdin)
if not found:
    sys.exit(3)
for pr in found:
    ref = (pr.get("head") or {}).get("ref") or ""
    if ref.startswith("lint-bump-"):
        print("{0}\t{1}\t{2}".format(pr["number"], ref, pr.get("title") or ""))
')"
    case $? in 0) [ -n "$rows" ] && printf '%s\n' "$rows" ;; 3) return 0 ;; *) return 1 ;; esac
    page=$((page + 1))
  done
}
open="$(bumps)" || { echo "✗ the tracker did not list open pull requests" >&2; restore "$@"; exit 1; }

same="$(printf '%s\n' "$open" | awk -F'\t' -v t="$title" '$3 == t { print $1; exit }')"
if [ -n "$same" ]; then
  echo "▶ #$same already proposes this bump — nothing opened"
  restore "$@"
  exit 0
fi
for held in $(printf '%s\n' "$open" | cut -f1); do
  foreign="$(api GET "/pulls/$held/commits" | python3 -c '
import json, sys
print(sum(1 for c in json.load(sys.stdin) if ((c.get("commit") or {}).get("author") or {}).get("name") != "lint-bump"))
')" || { echo "✗ the tracker did not list the commits of #$held" >&2; restore "$@"; exit 1; }
  if [ "$foreign" != 0 ]; then
    echo "▶ #$held carries fixes beyond the bump — this bump waits until it is merged or closed"
    restore "$@"
    exit 0
  fi
done

git checkout -q -B "$branch" || { echo "✗ could not create branch $branch" >&2; exit 1; }
git add -- "$@"
git -c user.name="lint-bump" -c user.email="lint-bump@retainer" commit -q -m "$title" -m "$changes" \
  || { echo "✗ commit failed" >&2; exit 1; }
git -c http.extraHeader="Authorization: token $BUMP_TOKEN" push -q -f origin "HEAD:refs/heads/$branch" \
  || { echo "✗ push of $branch failed" >&2; exit 1; }

body="The weekly lint bump raises the exact pins to the newest releases at least ${RETAINER_BUMP_MIN_AGE_DAYS:-7} days old:

$(printf '%s\n' "$changes" | sed 's/^/- /')

The gate on this pull request runs the suite with the new versions. Green: take it through the ordinary cycle. Red: the gate log shows what the new version marks; fix it on this branch. Main is untouched until this is merged through the lock.${BUMP_NOTE:+

$BUMP_NOTE}"

reused="$(printf '%s\n' "$open" | awk -F'\t' -v b="$branch" '$2 == b { print $1; exit }')"
if [ -n "$reused" ]; then
  api PATCH "/pulls/$reused" "$(jsonify title "$title" body "$body")" >/dev/null \
    || { echo "✗ could not retitle #$reused" >&2; exit 1; }
  number="$reused"
else
  number="$(api POST "/pulls" "$(jsonify head "$branch" base "$base" title "$title" body "$body")" | field number)" \
    || { echo "✗ the tracker refused the pull request" >&2; exit 1; }
fi
echo "▶ #$number proposes: $title"

printf '%s\n' "$open" | while IFS="$(printf '\t')" read -r older _ref _title; do
  [ -n "$older" ] && [ "$older" != "$number" ] || continue
  api POST "/issues/$older/comments" "$(jsonify body "Replaced by #$number.")" >/dev/null \
    && api PATCH "/pulls/$older" '{"state":"closed"}' >/dev/null \
    && echo "▶ #$older closed, replaced by #$number" \
    || echo "✗ could not close the older bump #$older" >&2
done
exit 0

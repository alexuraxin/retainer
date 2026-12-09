#!/usr/bin/env bash
# retainer: one waiter that always ends — done, red or deadline — for a session that waits on CI or
# on a merge.
# complexity: keep, step 7 — without it each session hand-writes a poll, and a hand-written end test never ended
#
#   retainer-wait.sh [--deadline <minutes>] ci <owner/repo> <sha>   — the commit's checks
#   retainer-wait.sh [--deadline <minutes>] pr <owner/repo> <N>     — the pull request
# `--deadline` may stand anywhere among the arguments.
# exit 0 — done · 1 — red · 3 — deadline · 2 — usage, no token, or an answer that is not JSON
#
# Each ending is ONE line starting with `retainer-wait:`, the line the woken session reads. While it
# waits it prints a heartbeat every RETAINER_WAIT_BEAT seconds (default 300), so whether it is alive
# is read from its output, not guessed. It polls every RETAINER_WAIT_INTERVAL seconds (default 30).
#
# `ci` ends when no check is pending — the end test is the ABSENCE of `pending`, never a list of
# final states: a list missed `skipped` and polled for an hour. An empty list keeps it waiting, since
# CI that has not registered yet is not CI that passed. The merge lock's own context is left out: it
# is the lock's verdict on the pull request, and its `failure` means "not yet", not red CI.
# A tracker that does not answer, answers an error, or fills the whole status page keeps it waiting
# with `unreadable` in the heartbeat; the deadline bounds that. A full page counts as cut because the
# tracker's `total_count` follows the page, not the commit. An answer that is not JSON at all — a
# redirect page, a wrong address — on the FIRST poll ends it at once with exit 2: waiting would not
# change it; on a later poll it is a passing fault and reads as unreadable. The token is read from a
# file and never printed.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=bin/retainer-config.sh
. "$ROOT/bin/retainer-config.sh"

usage(){
  echo "usage: retainer-wait.sh [--deadline <minutes>] ci <owner/repo> <sha> | pr <owner/repo> <N>" >&2
  exit 2
}
# The classes are spelled out: a range such as `[a-f]` follows the locale's collation and lets
# capitals through under some of them.
digits(){ case "$1" in ''|*[!0123456789]*) return 1 ;; esac; }

DEADLINE=45
ARGS=()
while [ "$#" -gt 0 ]; do
  if [ "$1" = "--deadline" ]; then
    digits "${2:-}" || usage
    DEADLINE="$2"; shift 2
  else
    ARGS+=("$1"); shift
  fi
done
[ "${#ARGS[@]}" -eq 3 ] || usage
KIND="${ARGS[0]}"; REPO="${ARGS[1]}"; SUBJECT="${ARGS[2]}"
case "$REPO" in */*) ;; *) usage ;; esac
case "$KIND" in
  ci) case "$SUBJECT" in ''|*[!0123456789abcdef]*) usage ;; esac ;;
  pr) digits "$SUBJECT" || usage ;;
  *) usage ;;
esac
INTERVAL="${RETAINER_WAIT_INTERVAL:-30}"
BEAT="${RETAINER_WAIT_BEAT:-300}"
digits "$INTERVAL" && digits "$BEAT" || usage

API="$(retainer_cfg tracker_url http://localhost:3000)/api/v1"
TOKEN="$(retainer_token)"
[ -n "$TOKEN" ] || { echo "retainer-wait: no tracker token — nothing to wait on"; exit 2; }
API_TIMEOUT="${RETAINER_API_TIMEOUT:-15}"
STATUS_PAGE=50
api(){ curl -s --max-time "$API_TIMEOUT" -H "Authorization: token $TOKEN" "$API/$1" 2>/dev/null; }

# One reading of the subject as `<state> <detail>`: state is done, red, wait or `?` (unreadable).
read_ci(){
  api "repos/$REPO/commits/$SUBJECT/status?limit=$STATUS_PAGE" \
    | SKIP="$RETAINER_LOCK_CONTEXT" PAGE="$STATUS_PAGE" python3 -c '
import json, os, sys
raw = sys.stdin.read()
try:
    answer = json.loads(raw)
except ValueError:
    print("bad" if raw.strip() else "? unreadable"); sys.exit()
rows = answer.get("statuses") if isinstance(answer, dict) else None
if not isinstance(rows, list) or len(rows) >= int(os.environ["PAGE"]):
    print("? unreadable"); sys.exit()
rows = [row for row in rows if row.get("context") != os.environ["SKIP"]]
seen = " ".join("%s=%s" % (row.get("context"), row.get("status")) for row in rows)
red = [row for row in rows if row.get("status") in ("failure", "error")]
if not rows or any(row.get("status") == "pending" for row in rows):
    print("wait", seen or "no checks yet")
elif red:
    print("red", " ".join("%s=%s" % (row.get("context"), row.get("status")) for row in red))
else:
    print("done", seen)
'
}
read_pr(){
  api "repos/$REPO/pulls/$SUBJECT" | python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    pr = json.loads(raw)
except ValueError:
    print("bad" if raw.strip() else "? unreadable"); sys.exit()
state = pr.get("state") if isinstance(pr, dict) else None
if not state:
    print("? unreadable"); sys.exit()
if pr.get("merged"):
    print("done merged", pr.get("merge_commit_sha") or "")
elif state == "closed":
    print("red closed unmerged")
else:
    print("wait", state)
'
}

NAME="$KIND $SUBJECT"
start="$(date +%s)"; last_beat="$start"; polled=0
end=$((start + DEADLINE * 60))
while :; do
  seen="$("read_$KIND")"
  [ -n "$seen" ] || seen="? unreadable"
  state="${seen%% *}"; detail="${seen#* }"
  case "$state" in
    done) echo "retainer-wait: done — $NAME: $detail"; exit 0 ;;
    red) echo "retainer-wait: red — $NAME: $detail"; exit 1 ;;
    bad)
      # Only the first answer tells a wrong address; later, a proxy's error page is a passing fault.
      if [ "$polled" -eq 0 ]; then
        echo "retainer-wait: the tracker answered $NAME with something that is not JSON — a redirect or a wrong address; check <owner/repo>"
        exit 2
      fi
      detail="unreadable" ;;
  esac
  polled=$((polled + 1))
  now="$(date +%s)"
  if [ "$now" -ge "$end" ]; then
    echo "retainer-wait: deadline — $NAME after $DEADLINE min, last seen: $detail"
    exit 3
  fi
  if [ $((now - last_beat)) -ge "$BEAT" ]; then
    echo "retainer-wait: alive $(date +%H:%M) — $NAME, last seen: $detail"
    last_beat="$now"
  fi
  sleep "$INTERVAL"
done

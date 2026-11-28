#!/usr/bin/env bash
# retainer: where the cycle's own state is written — the path an agent or a role writes with Write.
#
#   retainer-state.sh path active-issue|plan-checked|tree|handoff.md|graph [project dir]
#   retainer-state.sh get active-issue|plan-checked [project dir]   — the session's own marker digits, or nothing
#   retainer-state.sh tree                                          — the tree of this session's task still in work
#   retainer-state.sh links [project dir]                           — the owner's line: `Tasks: <url>`, plus
#                                                                     ` · in work: #N <url>` for the task in the
#                                                                     caller's own slot — with no session, the shared
#                                                                     one, which `get` deliberately does not read
#   retainer-state.sh links [project dir] --taken                   — `tasks <url>`, then `taken <N> <date> <url>`
#   retainer-state.sh clear <N> [project dir]                       — a closed task: its marker leaves every slot
# exit 0 — the path is printed and its directory exists (`get` and `tree`: printed or nothing; `clear`: the
# count removed) · 1 — the directory could not be made · 2 — usage.
#
# The markers are per session; the handoff is one per project (it is written for the NEXT session, which
# has another id); the code graph is one per working tree. `graph` names a directory, not a file: its basename is
# `graphify-out` because graphify leaves out every source directory named like its output. The home is outside every working tree, so the agent writes it itself; the
# readers find it through `retainer_marker` in bin/retainer-config.sh.
# complexity: keep, step 7 — without it the agent and plan-checker compute the state path by hand from a formula, and the copies drift
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=bin/retainer-config.sh
. "$ROOT/bin/retainer-config.sh"

usage(){
  echo "usage: retainer-state.sh path active-issue|plan-checked|tree|handoff.md|graph [project dir]" >&2
  echo "       retainer-state.sh get active-issue|plan-checked [project dir] | tree" >&2
  echo "       retainer-state.sh links [project dir] [--taken]" >&2
  echo "       retainer-state.sh clear <task number> [project dir]" >&2
  exit 2
}
# The tree is looked up across projects: its reader stands outside any repository, where the project key
# is unknown. A session id is unique, so only one session's slots match; the newest record wins.
# A record is two lines, the task number and the absolute path, and it counts only while its slot still
# holds that task: a closed task, a number written by hand for another task, the old one-line form or a
# relative path print nothing. A tree that is GONE is printed: its reader says so, where silence would
# read as "no task tree".
if [ "${1:-}" = tree ]; then
  [ "$(retainer_session)" = shared ] && exit 0
  newest=""; pick=""
  for place in "${RETAINER_STATE_HOME:-$HOME/.config/retainer/state}"/*/"$(retainer_session)"/tree; do
    task="$(sed -n 1p "$place" 2>/dev/null)"; held="$(sed -n 2p "$place" 2>/dev/null)"
    case "$task" in ''|*[!0-9]*) continue ;; esac
    case "$held" in /*) ;; *) continue ;; esac
    [ "$({ tr -dc '0-9' < "${place%/tree}/active-issue"; } 2>/dev/null)" = "$task" ] || continue
    if [ -z "$newest" ] || [ "$place" -nt "$newest" ]; then newest="$place"; pick="$held"; fi
  done
  [ -z "$pick" ] || printf '%s\n' "$pick"
  exit 0
fi
# The owner's links, with no network: the addresses come from the remote. Without --taken, the line the
# session start shows, with the task in the caller's OWN slot; a run with no session owns the shared one,
# as retainer_marker_set writes it. With --taken, every task some slot of the project holds, the shared
# one included, newest marker first and dated by the marker.
if [ "${1:-}" = links ]; then
  DIR=.; TAKEN=0
  for arg in "${@:2}"; do
    if [ "$arg" = --taken ]; then TAKEN=1; else DIR="$arg"; fi
  done
  list="$(retainer_issues_url "$DIR")"
  [ -n "$list" ] || exit 0
  if [ "$TAKEN" = 0 ]; then
    num="$({ tr -dc '0-9' < "$(retainer_state_dir "$DIR")/$(retainer_session)/active-issue"; } 2>/dev/null)"
    if [ -n "$num" ]; then printf 'Tasks: %s · in work: #%s %s/%s\n' "$list" "$num" "$list" "$num"
    else printf 'Tasks: %s\n' "$list"; fi
    exit 0
  fi
  printf 'tasks %s\n' "$list"
  seen=" "
  # Slot names are [A-Za-z0-9-] (retainer_session), so one path per line of `ls -t` is safe to read.
  # shellcheck disable=SC2012
  ls -1t "$(retainer_state_dir "$DIR")"/*/active-issue 2>/dev/null | while IFS= read -r place; do
    num="$({ tr -dc '0-9' < "$place"; } 2>/dev/null)"
    [ -n "$num" ] || continue
    case "$seen" in *" $num "*) continue ;; esac
    seen="$seen$num "
    printf 'taken %s %s %s/%s\n' "$num" "$(date -r "$place" +%Y-%m-%d)" "$list" "$num"
  done
  exit 0
fi
# A closed task leaves every slot of the project: the close of a tracker the engine does not drive (GitLab)
# has no retainer-task-close.sh, and a dead session's slot would show the task as taken for good.
if [ "${1:-}" = clear ]; then
  case "${2:-}" in ""|*[!0-9]*) usage ;; esac
  retainer_marker_clear "${3:-.}" active-issue "$2" --everywhere
  exit 0
fi
case "${1:-}" in
  # The session's OWN slot only: the shared one is written by a run with no session, and reading it
  # would make that run's task every session's.
  get) case "${2:-}" in
         active-issue|plan-checked)
           [ "$(retainer_session)" = shared ] && { echo; exit 0; }
           { tr -dc '0-9' < "$(retainer_state_dir "${3:-.}")/$(retainer_session)/$2"; } 2>/dev/null; echo; exit 0 ;;
         *) usage ;;
       esac ;;
  path) ;;
  *) usage ;;
esac
NAME="${2:-}"; DIR="${3:-.}"
home="$(retainer_state_dir "$DIR")"
case "$NAME" in
  active-issue|plan-checked|tree) place="$home/$(retainer_session)/$NAME" ;;
  handoff.md) place="$home/handoff.md" ;;
  # One graph per working tree: a stand and the live checkout of one repository each keep their own, so
  # neither rebuilds the other's. The key hashes the top path, since a `/`→`_` swap would make `/a_b` and
  # `/a/b` one; the hash comes first, so a tree named `.x` gets no dot key the cleanup's glob would miss.
  graph)
    top="$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)" || top="$(cd "$DIR" && pwd -P)"
    place="$home/graphs/$(printf '%s' "$top" | cksum | cut -d ' ' -f 1)-${top##*/}/graphify-out" ;;
  *) usage ;;
esac
mkdir -p "${place%/*}" 2>/dev/null || { echo "✗ cannot create ${place%/*}" >&2; exit 1; }
printf '%s\n' "$place"

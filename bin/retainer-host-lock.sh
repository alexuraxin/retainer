#!/usr/bin/env bash
# retainer: the host-wide lock for heavy runs -- one home for who runs heavy work on this machine.
# complexity: keep, step 2 -- reuses the suite's slot mechanism; without it the gate frame, the stop hook
# and the mutation probe would each carry a copy of it or run past the lock.
#
#   . retainer-host-lock.sh                            -- sourced: host_lock_take <what>, host_lock_release
#   retainer-host-lock.sh run <what> -- <command...>   -- run a command under the lock
# run: exit = the command's code · 3 -- SUITE_SLOT_GIVEUP passed with every slot busy, the command did
#      not run · 127 -- the command cannot be started (not found, not executable) · 2 -- usage.
#
# Heavy runs -- the engine suite, a gate's test steps, the stop hook's tests, a mutation probe, CI
# on this host -- went side by side: two project gates on one shared test database, a suite beside
# a browser test that then timed out. Each of them now takes one of SUITE_SLOTS slots in one directory
# shared by CI and every local session, and a run that finds them full waits aloud, naming the holder.
#
# A slot is an exclusive flock on a slot file, held by the CALLER's descriptor 9. The lock belongs to
# the open file description, so it outlives the short python child that takes it and is dropped by the
# kernel when the holder dies by any signal: a crash leaves nothing to reclaim. The holder's children
# must get fd 9 closed (`cmd 9>&-`), otherwise an orphaned child would keep a dead run's slot.
#
# Who holds a slot is written beside it, in `slot-<k>.who`, by the run that took it: what (suite,
# gate:<step>, stop, mutate), the project, the branch, the pid and the start. A waiter prints the
# record of every slot -- they are all busy, or it would not wait -- and prints again when a holder
# changes. The next holder overwrites the record, so a dead run's line lasts at most one poll.
#
#   SUITE_SLOTS=<N>              slots on the machine (default 1: heavy runs go one at a time).
#                                Garbage equals the default.
#   RETAINER_SUITE_SLOTS_DIR     where the slot files live. A fixed path, not $TMPDIR or $HOME: a CI job
#                                under the host executor and a local session must meet in one place.
#   SUITE_SLOT_GIVEUP=<s>        give up waiting after s seconds and run NOTHING: code 3, aloud. Zero
#                                gives up at once. Outranks SUITE_SLOT_WAIT; garbage is ignored.
#   SUITE_SLOT_WAIT=<s>          give up waiting after s seconds and run without a slot, aloud. Unset --
#                                wait as long as the holders live.
#   SUITE_SLOT_HELD              exported by every run past the lock step, with a slot or without one. A
#                                nested run under the same directory takes none: it would otherwise
#                                queue behind its own parent.
#   RETAINER_LOCK_BUSY_FILE      where `run` says what its code alone cannot: the holders' records on
#                                a give-up, or `cannot start` when the command is not there to run. A
#                                caller running a foreign command reads it, since that command's own
#                                3 or 127 means something else.
#
# Fail-open, aloud: without a working python3 or a writable directory the run goes without a slot. A
# gate hung on its own lock is worse than one run over the limit.

# After a take: the slot number this shell holds (empty -- none), and how many slots there are.
HOST_LOCK_SLOT=""
HOST_LOCK_SLOTS=1
HOST_LOCK_DIR=""

host_lock_conf() {
  HOST_LOCK_SLOTS="${SUITE_SLOTS:-1}"
  case "$HOST_LOCK_SLOTS" in ''|*[!0-9]*|0) HOST_LOCK_SLOTS=1 ;; esac
  HOST_LOCK_DIR="${RETAINER_SUITE_SLOTS_DIR:-/tmp/retainer-suite-slots}"
}

# Lock the file open on fd 9 without blocking. 0 -- the slot is ours, 3 -- another run holds it,
# anything else -- python3 cannot lock at all, which must not read as "busy" and queue forever.
host_lock_fd9() {
  python3 -c 'import fcntl, sys
try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(3)' 2>/dev/null
}

# The holder record: what, project, branch, pid, start, tab-separated. CI names itself: its checkout
# directory says nothing to a reader, its repository and branch do.
host_lock_record() {
  local what="$1" project branch
  if [ -n "${GITHUB_REPOSITORY:-}" ]; then
    project="CI ${GITHUB_REPOSITORY}"
    branch="${GITHUB_HEAD_REF:-${GITHUB_REF_NAME:-?}}"
  else
    project="$( (unset GIT_DIR GIT_WORK_TREE; git rev-parse --show-toplevel) 2>/dev/null)"
    project="${project:-$PWD}"
    project="${project##*/}"
    project="${project:-?}"
    branch="$( (unset GIT_DIR GIT_WORK_TREE; git rev-parse --abbrev-ref HEAD) 2>/dev/null)"
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$what" "$project" "${branch:-?}" "$$" "$(date +%s)"
}

# One line per slot: who holds it and for how long.
host_lock_holders() {
  local k=1 line what project branch pid since now
  now="$(date +%s)"
  while [ "$k" -le "$HOST_LOCK_SLOTS" ]; do
    line="$(head -1 "$HOST_LOCK_DIR/slot-$k.who" 2>/dev/null)" || line=""
    if [ -n "$line" ]; then
      IFS="$(printf '\t')" read -r what project branch pid since <<EOF
$line
EOF
      case "$since" in ''|*[!0-9]*) since="$now" ;; esac
      printf '  held by %s · %s · %s · pid %s · for %s s\n' "${what:-?}" "${project:-?}" "${branch:-?}" \
        "${pid:-?}" "$(( now - since ))"
    else
      printf '  held by a run that left no record (slot %s)\n' "$k"
    fi
    k=$(( k + 1 ))
  done
}

host_lock_none() {
  printf '⚠ no suite slot (%s) -- running without one\n' "$1"
  export SUITE_SLOT_HELD="$HOST_LOCK_DIR"
}

# host_lock_take <what>: 0 -- a slot is held (HOST_LOCK_SLOT), or the run goes without one, aloud ·
# 3 -- SUITE_SLOT_GIVEUP passed, nothing is held.
host_lock_take() {
  local what="${1:-run}" k rc t0 waited giveup wait holders shown="" announced=0
  host_lock_conf
  HOST_LOCK_SLOT=""
  if [ "${SUITE_SLOT_HELD:-}" = "$HOST_LOCK_DIR" ]; then
    printf '▶ suite slot: the enclosing run went through the slot step, not taken again\n'
    return 0
  fi
  giveup="${SUITE_SLOT_GIVEUP:-}"
  case "$giveup" in *[!0-9]*) giveup='' ;; esac
  wait="${SUITE_SLOT_WAIT:-}"
  case "$wait" in *[!0-9]*) wait='' ;; esac
  command -v python3 >/dev/null 2>&1 || { host_lock_none "no python3"; return 0; }
  mkdir -p "$HOST_LOCK_DIR" 2>/dev/null || { host_lock_none "cannot create $HOST_LOCK_DIR"; return 0; }
  t0="$(date +%s)"
  while :; do
    k=1
    while [ "$k" -le "$HOST_LOCK_SLOTS" ]; do
      { exec 9>>"$HOST_LOCK_DIR/slot-$k"; } 2>/dev/null \
        || { host_lock_none "cannot open $HOST_LOCK_DIR/slot-$k"; return 0; }
      rc=0
      host_lock_fd9 || rc=$?
      if [ "$rc" = 0 ]; then
        waited=$(( $(date +%s) - t0 ))
        HOST_LOCK_SLOT="$k"
        host_lock_record "$what" >"$HOST_LOCK_DIR/slot-$k.who" 2>/dev/null || true
        printf '▶ suite slot %s of %s (waited %s s)\n' "$k" "$HOST_LOCK_SLOTS" "$waited"
        export SUITE_SLOT_HELD="$HOST_LOCK_DIR"
        return 0
      fi
      exec 9>&-
      [ "$rc" = 3 ] || { host_lock_none "python3 cannot lock"; return 0; }
      k=$(( k + 1 ))
    done
    if [ "$announced" = 0 ]; then
      printf '⏳ all %s suite slots are busy -- waiting for one\n' "$HOST_LOCK_SLOTS"
      announced=1
    fi
    holders="$(host_lock_holders | sed 's/ · for [0-9]* s$//')"
    if [ "$holders" != "$shown" ]; then
      host_lock_holders
      shown="$holders"
    fi
    waited=$(( $(date +%s) - t0 ))
    if [ -n "$giveup" ] && [ "$waited" -ge "$giveup" ]; then
      printf '⏳ no suite slot free after %s s (all %s busy) -- tests not run\n' "$waited" "$HOST_LOCK_SLOTS"
      [ -n "${RETAINER_LOCK_BUSY_FILE:-}" ] && host_lock_holders >"$RETAINER_LOCK_BUSY_FILE" 2>/dev/null
      return 3
    fi
    if [ -n "$wait" ] && [ "$waited" -ge "$wait" ]; then
      host_lock_none "none free after $waited s"
      return 0
    fi
    sleep 2
  done
}

# The record goes first, while the slot is still held: a record left behind would name a finished
# run to whoever waits behind the next holder that writes none.
host_lock_release() {
  [ -n "$HOST_LOCK_SLOT" ] || return 0
  rm -f "$HOST_LOCK_DIR/slot-$HOST_LOCK_SLOT.who"
  exec 9>&-
  HOST_LOCK_SLOT=""
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  [ "${1:-}" = run ] && [ -n "${2:-}" ] && [ "${3:-}" = -- ] && [ -n "${4:-}" ] || {
    echo "usage: retainer-host-lock.sh run <what> -- <command...>" >&2; exit 2; }
  what="$2"
  shift 3
  # A command that cannot start is said before the lock is taken: it would hold the machine for nothing.
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "retainer-host-lock.sh: cannot start $1" >&2
    [ -n "${RETAINER_LOCK_BUSY_FILE:-}" ] && printf 'cannot start\n' >"$RETAINER_LOCK_BUSY_FILE" 2>/dev/null
    exit 127
  fi
  host_lock_take "$what" || exit 3
  # The channel is this wrapper's: a run nested in the command must not write over it.
  unset RETAINER_LOCK_BUSY_FILE
  "$@" 9>&-
  rc=$?
  host_lock_release
  exit "$rc"
fi

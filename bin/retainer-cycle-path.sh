#!/usr/bin/env bash
# retainer: which path of the cycle a change takes — `light` or `full`.
# complexity: keep, step 7 — nothing else tells a change without logic from one with it, and without it every CSS or text line pays for a plan check, review rounds and the full suite
#
#   retainer-cycle-path.sh [dir]                   — the active task: light only when both its plan and its diff are
#   retainer-cycle-path.sh --diff [dir] [--base <ref>] — the change in the tree against the base branch
#   retainer-cycle-path.sh --issue <owner/repo> <N> — the files the task declares, before any edit
# Prints two lines: `light` or `full`, then `why: <reason>`. exit 0 — answered · 2 — usage.
#
# LIGHT means no logic and little of it. A file is free of logic by its TYPE: documents, styles,
# pictures, translations. A template is free of logic only while the lines that changed carry no
# template tag, no output expression, no script and no event handler. Every other type is logic,
# so a type this list does not name takes the full path, and so does any change over
# `light_max_lines` changed lines (global config, 100 by default; a picture counts as one).
# defer: the type list is fixed here, upgrade: a project whose non-logic files this list calls logic
#
# FULL WHEN IN DOUBT. No repository, no base branch, no common commit with it (a shallow CI clone),
# an empty diff (nothing to narrow on: the gate on a clean main must still test it),
# a tracker that does not answer, a task that declares no files — each answers `full` with its
# reason. The light path removes checks, so only a positive answer may open it.
#
# Read by bin/retainer-tool-policy.sh (plan check and review off on the light path),
# bin/retainer-gate-frame.sh (test steps not run on a light diff) and bin/retainer-route.sh.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=bin/retainer-config.sh
. "$HERE/retainer-config.sh"

usage(){
  echo "usage: retainer-cycle-path.sh [dir] | --diff [dir] [--base <ref>] | --issue <owner/repo> <N>" >&2
  exit 2
}

MAX="$(retainer_cfg light_max_lines 100)"
case "$MAX" in ''|*[!0-9]*) MAX=100 ;; esac

answer(){ printf '%s\nwhy: %s\n' "$1" "$2"; exit 0; }

# template_logic <top> <base commit or empty> <path> — exit 0 when a changed line of the template is
# logic, 1 when none is; any other code is a failure the caller reads as logic. A line is logic when
# it carries a tag, an output expression, a script or an event handler, or when it sits inside a
# <script> block: an edit of JavaScript in an existing block carries none of those marks. Added
# lines are placed in the new version, deleted ones in the old. With no base commit the file is
# new, and every line of it is added.
#
# The diff is read in a fixed form, as bin/retainer-prose-lang.sh reads it: the user's colour, an
# external diff tool, a textconv filter, a `-diff` attribute or a context option would each hide or
# shift the hunks, and the answer would come out `light` over code never read. Inside a hunk a line
# that is not an added, a deleted or a no-newline line is not understood, and that is logic too.
template_logic(){
  TOP="$1" MB="$2" P="$3" python3 - <<'PY'
import os, re, subprocess, sys

top, mb, path = os.environ["TOP"], os.environ["MB"], os.environ["P"]
MARK = re.compile(r"\{%|\{\{|<script|(?:^|[\s\"'/])on[a-z]+\s*=", re.IGNORECASE)
HUNK = re.compile(r"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@")
FIXED = ["--no-ext-diff", "--no-color", "--no-textconv", "--text", "--inter-hunk-context=0"]


def git(*words):
    env = {key: value for key, value in os.environ.items() if key != "GIT_DIFF_OPTS"}
    done = subprocess.run(["git", "-C", top, *words], capture_output=True, check=False, env=env)
    return done.stdout.decode("utf-8", "replace") if done.returncode == 0 else None


def lines(text):
    """The lines as git numbers them: only a line feed ends one."""
    return text.split("\n")


def in_script(text):
    """Numbers of the lines that lie inside a <script> block, its closing line included."""
    inside, found = False, set()
    for number, line in enumerate(lines(text), 1):
        low = line.lower()
        if inside:
            found.add(number)
        opened, closed = low.rfind("<script"), low.rfind("</script")
        if opened > closed:
            inside = True
        elif closed >= 0:
            inside = False
    return found


try:
    with open(os.path.join(top, path), encoding="utf-8", errors="replace", newline="") as fh:
        new = fh.read()
except OSError:
    new = ""
if not mb:
    sys.exit(0 if any(MARK.search(line) for line in lines(new)) else 1)
old = git("show", "{}:{}".format(mb, path)) or ""
diff = git("diff", *FIXED, "-U0", "--no-renames", mb, "--", ":(literal)" + path)
if diff is None:
    sys.exit(3)
old_script, new_script = in_script(old), in_script(new)
old_at = new_at = None
for line in lines(diff):
    hunk = HUNK.match(line)
    if hunk:
        old_at, new_at = int(hunk.group(1)), int(hunk.group(2))
    elif old_at is None or line == "" or line.startswith("\\"):
        continue  # the file header before the first hunk, the trailing line feed, "\ No newline"
    elif line.startswith("-"):
        if MARK.search(line[1:]) or old_at in old_script:
            sys.exit(0)
        old_at += 1
    elif line.startswith("+"):
        if MARK.search(line[1:]) or new_at in new_script:
            sys.exit(0)
        new_at += 1
    else:
        # Unreachable while FIXED holds the form: it is what fails closed on an output git may change.
        sys.exit(0)
sys.exit(1)
PY
}

kind_of(){  # kind_of <path> -> text | picture | template | logic
  local name
  name="$(printf '%s' "${1##*/}" | tr '[:upper:]' '[:lower:]')"
  case "$name" in
    # A dependency list is a .txt that changes what runs.
    requirements*.txt|constraints*.txt)                    printf logic ;;
    *.md|*.txt|*.rst|*.po|*.css|*.scss|*.sass|*.less) printf text ;;
    *.png|*.jpg|*.jpeg|*.gif|*.webp|*.ico)                       printf picture ;;
    # An SVG is markup and may carry a script, so it is judged like a template.
    *.html|*.htm|*.svg)                                          printf template ;;
    *)                                                           printf logic ;;
  esac
}

# ── the diff: the tree against the merge base, untracked files included ──────────
diff_path(){  # diff_path <dir> <empty: light|full> [base ref] — the second word: what an empty diff answers
  local dir="$1" empty="$2" base="${3:-}" top mb add del path kind lines=0 count=0
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || answer full "not a git repository"
  [ -n "$base" ] || base="$(retainer_base_ref "$top")"
  mb="$(git -C "$top" merge-base "$base" HEAD 2>/dev/null)" \
    || answer full "no base branch, or no common commit with it (a shallow clone?)"
  while IFS=$'\t' read -r -d '' add del path; do
    count=$((count + 1))
    kind="$(kind_of "$path")"
    [ "$kind" = logic ] && answer full "logic: $path"
    if [ "$kind" = template ]; then
      template_logic "$top" "$mb" "$path" 2>/dev/null
      [ "$?" = 1 ] || answer full "template logic changed: $path"
    fi
    case "$add$del" in *[!0-9]*|'') lines=$((lines + 1)) ;; *) lines=$((lines + add + del)) ;; esac
  done < <(git -C "$top" diff --no-ext-diff --no-textconv -z --numstat --no-renames "$mb" -- 2>/dev/null)
  while IFS= read -r -d '' path; do
    count=$((count + 1))
    kind="$(kind_of "$path")"
    [ "$kind" = logic ] && answer full "logic: $path"
    if [ "$kind" = template ]; then
      template_logic "$top" "" "$path" 2>/dev/null
      [ "$?" = 1 ] || answer full "template logic in a new file: $path"
    fi
    if [ "$kind" = picture ]; then lines=$((lines + 1))
    else lines=$((lines + $(wc -l < "$top/$path" 2>/dev/null || echo 0))); fi
  done < <(git -C "$top" ls-files -z --others --exclude-standard 2>/dev/null)
  [ "$lines" -le "$MAX" ] || answer full "$lines changed lines, over light_max_lines = $MAX"
  if [ "$count" -eq 0 ]; then
    [ "$empty" = light ] && answer light "no change yet, the declared files decide"
    # The gate on a clean tree, CI on main after a merge: nothing narrows the run, so it runs whole.
    answer full "no change against $base, nothing narrows the run"
  fi
  answer light "$count files without logic, $lines changed lines"
}

# ── the estimate: the files block of the task body ─────────────────────────────
# Prints `light` or `full` with its reason on stdout as answer() does, without exiting the caller.
issue_estimate(){
  local slug="$1" num="$2" api token name lines total=0 count=0
  api="$(retainer_cfg tracker_url http://localhost:3000)/api/v1"
  token="$(retainer_token)"
  [ -n "$token" ] || { printf 'full\nwhy: no tracker token, the task files were not read\n'; return 0; }
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/retainer-cycle.XXXXXX")" || { printf 'full\nwhy: no scratch directory\n'; return 0; }
  trap 'rm -rf "$WORK"' EXIT
  # -L: a renamed owner answers with a redirect to the same host, and the token travels with it.
  curl -sL --max-time 8 -H "Authorization: token $token" "$api/repos/$slug/issues/$num" \
    > "$WORK/issue.json" 2>/dev/null
  # One parse of the files block in the engine: the readiness check's. Each declared file prints
  # with the number of lines its places name; a bare path names none, and the diff judges its size.
  BIN="$HERE" ISSUE="$WORK/issue.json" python3 - > "$WORK/files.tsv" 2>/dev/null <<'PY'
import json, os, sys
sys.path.insert(0, os.environ["BIN"])
from retainer_ready_check import _claims
try:
    with open(os.environ["ISSUE"], encoding="utf-8") as fh:
        body = json.load(fh)["body"]
except (OSError, ValueError, KeyError, TypeError):
    sys.exit(3)
for name, spots in sorted(_claims(str(body or "")).items()):
    print("{}\t{}".format(name, sum(1 for spot in spots if spot.startswith(":"))))
PY
  while IFS=$'\t' read -r name lines; do
    [ -n "$name" ] || continue
    count=$((count + 1))
    if [ "$(kind_of "$name")" = logic ]; then
      printf 'full\nwhy: the task declares logic: %s\n' "$name"; return 0
    fi
    total=$((total + lines))
  done < "$WORK/files.tsv"
  [ "$count" -gt 0 ] || { printf 'full\nwhy: the task #%s declares no files, or was not read\n' "$num"; return 0; }
  [ "$total" -le "$MAX" ] || { printf 'full\nwhy: the task declares %s lines, over light_max_lines = %s\n' "$total" "$MAX"; return 0; }
  printf 'light\nwhy: the task declares %s files without logic\n' "$count"
}

case "${1:-}" in
  --diff)
    shift; DIR="."; BASE=""
    # The base is named outright where the tree cannot tell it: a CI clone knows the pull request's
    # base only from the event, and holds no remote HEAD to read it from.
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --base) BASE="${2:-}"; [ -n "$BASE" ] || usage; shift 2 ;;
        -*)     usage ;;
        *)      [ "$DIR" = . ] || usage; DIR="$1"; shift ;;
      esac
    done
    diff_path "$DIR" full "$BASE" ;;
  --issue)
    [ "$#" -eq 3 ] || usage
    case "$2" in */*) ;; *) usage ;; esac
    case "$3" in ''|*[!0-9]*) usage ;; esac
    issue_estimate "$2" "$3"; exit 0 ;;
  -*) usage ;;
esac
[ "$#" -le 1 ] || usage
DIR="${1:-.}"
TOP="$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)" || answer full "not a git repository"
NUM="$(retainer_marker "$TOP" active-issue)"
[ -n "$NUM" ] || answer full "no active task"
SLUG="$(retainer_repo_slug "$TOP")"
[ -n "$SLUG" ] || answer full "no remote to read the task from"
PLAN="$(issue_estimate "$SLUG" "$NUM")"
case "$PLAN" in light*) ;; *) printf '%s\n' "$PLAN"; exit 0 ;; esac
diff_path "$TOP" light

#!/usr/bin/env bash
# retainer: the code reviewer's read by ANOTHER vendor's model, gated by review_cross_model.
# complexity: keep, step 2 — reuses bin/second_opinion.py; without it "off sends nothing" rests on the reviewer's prose
#
# The diff comes on stdin. It leaves the machine ONLY when the PROJECT's .retainer/config.toml (the
# repository the command runs in) sets review_cross_model exactly "on": off, unset, any other
# spelling, no config or no repository read as off. The key is per project on purpose — a global
# switch would send the diffs of every connected project, including those that never chose this.
# It is independent of tool_second_opinion: that key governs the separate skill, this one this read.
# Prints one of:
#   Cross-model read: off — nothing was sent
#   Cross-model read did not run: <reason>     -- on, but no diff, no key or the call failed
#   Cross-model read:\n<the other model's answer>
# Exit 0 in every branch: the read is an extra check on top of the review, not a blocker.
#
# The outside call is bin/second_opinion.py beside this file, with no environment seam (unlike
# bin/retainer_export_scan.py#_ask): a variable must not be able to send the diff somewhere else.
# Its fast model: the reasoning one may wait 600 s, past what a role's shell call is given.
#
#   git diff main...HEAD | retainer-cross-review.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=bin/retainer-config.sh
. "$ROOT/bin/retainer-config.sh"   # retainer_cfg -- flat keys before the first [table]

# Outside a repository TOP is empty and the path is /.retainer/config.toml: root owns /, nothing ships
# there, so the read is off.
TOP="$(git rev-parse --show-toplevel 2>/dev/null)"
MODE="$(RETAINER_CONFIG="$TOP/.retainer/config.toml" retainer_cfg review_cross_model off)"
if [ "$MODE" != on ]; then
  echo "Cross-model read: off — nothing was sent"
  exit 0
fi

DIFF="$(cat)"
if [ -z "$DIFF" ]; then
  echo "Cross-model read did not run: no diff on stdin"
  exit 0
fi

QUESTION='Review this diff. What will break, and under what input? One finding per line: [file:line] — the scenario. Write "none" if nothing breaks.'
# Stdout only, as the sample judges it: a warning on stderr glued in front of a soft message would
# hide its prefix, and a read that did not happen would print as one.
ANSWER="$(printf '%s\n' "$DIFF" | python3 "$ROOT/bin/second_opinion.py" --model deepseek-chat "$QUESTION" 2>/dev/null)"
RC=$?
# A missing key or a failed request comes back as its soft message with exit 0; a crash of the script
# itself is a non-zero exit, and whatever it printed is not the other model's answer.
if [ "$RC" -ne 0 ]; then
  echo "Cross-model read did not run: bin/second_opinion.py exited $RC"
  exit 0
fi
SOFT='⚠ Second opinion: '
case "$ANSWER" in
  "$SOFT"*)
    REASON="${ANSWER#"$SOFT"}"
    echo "Cross-model read did not run: ${REASON%% Skip it*}" ;;
  *)
    printf 'Cross-model read:\n%s\n' "$ANSWER" ;;
esac

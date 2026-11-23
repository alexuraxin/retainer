#!/usr/bin/env bash
# retainer: which model ONE role agent runs on.
# complexity: keep, step 2 — reuses retainer_cfg; without it role_model_<role> has no reader and a typo reaches the role call
# Prints: sonnet | opus | haiku | fable | inherit.
#   inherit -- the role runs on the session's model: the caller passes no `model` at all.
#
# The value is what the harness's role call takes as `model`; the call itself is a skill
# instruction (skills/task-cycle/SKILL.md, step 0), not a hook -- nothing forces the caller to ask.
# An unknown value is REFUSED, not read as inherit: a typo read as "the session's model" would look
# exactly like a setting that works, and the owner would believe the role runs elsewhere.
# Key: role_model_<role> in the global config (bin/retainer-config.sh), read at call time.
#
#   retainer-role-model.sh <code_reviewer|plan_checker|merge_checker|tester|doc_updater>
# exit 0 = model printed; exit 2 = unknown role (usage); exit 3 = unknown value (nothing printed).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=bin/retainer-config.sh
. "$ROOT/bin/retainer-config.sh"   # retainer_cfg -- global retainer config

ROLE="${1:-}"
if [ "$#" -ne 1 ]; then ROLE=""; fi
case "$ROLE" in
  code_reviewer|plan_checker|merge_checker|tester|doc_updater) ;;
  *) echo "usage: retainer-role-model.sh <code_reviewer|plan_checker|merge_checker|tester|doc_updater>" >&2; exit 2 ;;
esac

MODEL="$(retainer_cfg "role_model_$ROLE" inherit)"
case "$MODEL" in
  inherit|sonnet|opus|haiku|fable) printf '%s\n' "$MODEL" ;;
  *)
    echo "retainer-role-model: role_model_$ROLE = \"$MODEL\" is not a model (sonnet|opus|haiku|fable|inherit)" >&2
    exit 3 ;;
esac

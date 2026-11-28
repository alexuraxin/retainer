#!/usr/bin/env bash
# retainer: gate step — the mutation probe over the paths a project names.
# complexity: keep, step 2 — reuses retainer-mutate.sh; without it the runner has no entry that reads the key and the paths
#
#   retainer-mutate-step.sh [project dir]
# exit 0 — every mutant under the paths killed · 1 — a survivor · 2 — usage, or THE CHECK DOES NOT WORK
#      3 — nothing to check: the project did not turn the step on, named no paths, has no comparison
#          base (a tree outside git has none), or the diff has no edit under the paths
#
# Off unless the project declares it: a mutation run costs one target-test run per mutant, and a
# project that never asked for it must not pay that on every gate. What it mutates is `mutate_paths`
# in the project config, so a project points it at the code whose tests it wants proven, not at the whole diff.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROBE="$HERE/retainer-mutate.sh"
CFGLIB="$HERE/retainer-config.sh"
for need in "$PROBE" "$CFGLIB"; do
  [ -f "$need" ] || { echo "✗ mutation probe: $need missing next to the script -- the check does NOT work" >&2; exit 2; }
done
# shellcheck source=bin/retainer-config.sh
. "$CFGLIB"

DIR="${1:-.}"
[ -d "$DIR" ] || { echo "usage: retainer-mutate-step.sh [project dir]" >&2; exit 2; }
cd "$DIR" || exit 2

# The key is read HERE, not by the runner: the runner default is "enabled", and an existing project
# has no such key at all. Config silence means "not asked for".
DECLARED=""
if [ -f .retainer/config.toml ]; then
  DECLARED="$(awk '
    /^[[:space:]]*\[/ { inr = ($0 ~ /^[[:space:]]*\[rigor\][[:space:]]*$/) }
    inr && $0 ~ /^[[:space:]]*mutation_probe[[:space:]]*=/ {
      sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]*#.*$/, "");
      gsub(/["'"'"']/, ""); gsub(/[[:space:]]/, ""); print; exit
    }' .retainer/config.toml 2>/dev/null)"
fi
# As in the registry contract: `false` turns it off, any other value on; an empty value is undeclared.
if [ -z "$DECLARED" ] || [ "$DECLARED" = false ]; then
  echo "▶ mutation probe: not turned on by the project (key mutation_probe in [rigor]) -- nothing to check"
  exit 3
fi

BASE="$(retainer_base_ref .)"
[ -n "$BASE" ] || {
  echo "▶ mutation probe: no comparison base (repository declared no main branch) -- nothing to mutate against"
  exit 3; }

RETAINER_MUTATE_REPO="$(git rev-parse --show-toplevel)" bash "$PROBE" --base "$BASE" --scoped

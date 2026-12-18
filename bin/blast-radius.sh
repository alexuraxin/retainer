#!/usr/bin/env bash
# retainer: blast-radius measurement for a retrofit — how many violations the box's STRICT gate yields on
# EXISTING code. Decides per ADR-0002: few → fix at once; a flood → phased ratchet (skill retrofit).
# READ-ONLY (touches no code). Run IN a project: bin/blast-radius.sh [code-dirs...]
#
# Python: tools (the box's strict set) are looked up: $RETAINER_LINT_VENV/bin → ./.venv/bin → PATH.
# Needed: ruff, flake8 + wemake-python-styleguide, mypy. Missing — install the box's requirements-dev.txt.
# TypeScript (package.json + tsconfig.json in the cwd): tsc and biome from ./node_modules/.bin only; a
# missing tool is named as not counted, never read as zero. Code-dir arguments are not used there.
# Go (go.mod in the cwd, no TypeScript pick): go and gofmt from PATH; staticcheck only as `go tool
# staticcheck` when go.mod pins it with a `tool` line. Same rule: a missing tool is not a zero.
set -euo pipefail

# $1 = the total, $2 = the stack's first ratchet step (optional).
verdict(){
  if [ "$1" -le 40 ]; then echo "few ($1) → fix at once"
  else echo "FLOOD ($1) → phased ratchet (skill retrofit): ${2:+$2, }keep the gate green each phase, log deferred items in the RATCHET journal"
  fi
}

# ── TypeScript: each counter prints a number, or why it is not counted ──
NODE_BIN="./node_modules/.bin"
ts_types(){
  local out rc=0 n
  [ -x "$NODE_BIN/tsc" ] || { echo "not installed, not counted"; return; }
  # A solution-style tsconfig (project references) leaves `-p .` nothing to check: that zero is not a count.
  if grep -q '"references"' tsconfig.json; then echo "no result, not counted"; return; fi
  out="$("$NODE_BIN/tsc" --noEmit --strict --pretty false -p . 2>/dev/null)" || rc=$?
  # Only errors with a file location count: a broken tsconfig prints `error TS5xxx` with no file.
  n="$(grep -cE '\([0-9]+,[0-9]+\): error TS[0-9]+:' <<<"$out" || true)"
  if [ "$rc" -ne 0 ] && [ "$n" -eq 0 ]; then echo "no result, not counted"; else echo "$n"; fi
}
# $1 = lint|format, $2 = the severities summed. Biome stops printing diagnostics past its limit
# (20 by default), but its `Found N errors.` totals still count all of them.
ts_biome(){
  local out sum=0 n
  [ -x "$NODE_BIN/biome" ] || { echo "not installed, not counted"; return; }
  # biome exits 1 on any finding; `|| true` keeps that from ending the script where `set -e` reaches into
  # command substitution (posix mode, `sh blast-radius.sh`). Both streams are read: biome 2.5 prints its
  # summary to stdout, 2.6 to stderr. The anchored matches below skip the diagnostics around it.
  out="$("$NODE_BIN/biome" "$1" . 2>&1 || true)"
  # `Checked 0 files` (a config whose includes match nothing) is no result either.
  grep -qE '^Checked [1-9][0-9]* files? ' <<<"$out" || { echo "no result, not counted"; return; }
  for n in $(sed -nE "s/^Found ([0-9]+) ($2)s?\.\$/\1/p" <<<"$out"); do sum=$((sum + n)); done
  echo "$sum"
}

if [ -f package.json ] && [ -f tsconfig.json ]; then
  types="$(ts_types)"; lint="$(ts_biome lint 'error|warning')"; fmt="$(ts_biome format error)"
  tot=0; missing=""
  for row in "tsc strict=$types" "biome lint=$lint" "biome format=$fmt"; do
    case "${row#*=}" in
      *[!0-9]*) missing="${missing:+$missing, }${row%%=*}" ;;
      *) tot=$((tot + ${row#*=})) ;;
    esac
  done
  echo "stack:   typescript (package.json + tsconfig.json)"
  echo "tools:   $NODE_BIN"
  echo "sources: the project as tsconfig.json and the biome config see it (code-dir arguments are not used)"
  echo
  echo "── TOTAL ──────────────────────────────"
  printf "  tsc strict           : %s\n  biome lint           : %s\n  biome format         : %s\n  TOTAL                : %s\n" \
    "$types" "$lint" "$fmt" "$tot"
  echo
  if [ -n "$missing" ]; then echo "  verdict: none — not counted: $missing"; else echo "  verdict: $(verdict "$tot")"; fi
  exit 0
fi

# ── Go: each counter prints a number, or why it is not counted ──
# $1 = the tool's output, $2 = its exit code. Findings are `file.go:line:col: message` lines; go vet
# prints a compile error in the vetted package with the `vet: ` prefix, and those are not findings. One in a
# package it imports has no prefix and is counted; the verdict on such a module is "does not build" anyway.
go_count(){
  local n
  n="$(grep -vE '^vet: ' <<<"$1" | grep -cE '\.go:[0-9]+:[0-9]+: ' || true)"
  if [ "$2" -ne 0 ] && [ "$n" -eq 0 ]; then echo "no result, not counted"; else echo "$n"; fi
}

if [ -f go.mod ]; then
  # A `toolchain` line newer than the local go would make go download one: no result instead. Modules may
  # still be fetched into the module cache; the project tree is not written.
  export GOTOOLCHAIN=local
  fmt="not installed, not counted"; vet="not installed, not counted"; sc="not installed, not counted"
  broken=0; gopath="$(command -v go || echo none)"; sctool="not pinned in go.mod"
  if grep -qE '^[[:space:]]*(tool[[:space:]]+)?honnef\.co/go/tools/cmd/staticcheck' go.mod; then
    sctool="go tool (go.mod)"
  fi
  if command -v gofmt >/dev/null; then
    rc=0; out="$(gofmt -l . 2>/dev/null)" || rc=$?
    # gofmt -l lists one unformatted file per line; a parse error goes to stderr and exits 2. The go tool
    # skips testdata/, vendor/, directories starting with . or _ and files starting with _: so does the count.
    fmt="$(grep -vE '(^|/)((testdata|vendor|[._][^/]+)/|_[^/]*$)' <<<"$out" | grep -c . || true)"
    if [ "$rc" -ne 0 ] && [ "$fmt" -eq 0 ]; then fmt="no result, not counted"; fi
  fi
  if [ "$gopath" != none ]; then
    rc=0; out="$(go vet ./... 2>&1)" || rc=$?
    # The text run cannot tell an imported package's compile error from a finding; -json can: findings come
    # out as JSON with exit 0, a compile error of either kind as a located line with exit 1.
    rc_json=0; out_json="$(go vet -json ./... 2>&1)" || rc_json=$?
    if [ "$rc_json" -ne 0 ] && grep -qE '\.go:[0-9]+:[0-9]+: ' <<<"$out_json"; then broken=1; fi
    if [ "$broken" -gt 0 ]; then vet="$(go_count "$out" 0)"; else vet="$(go_count "$out" "$rc")"; fi
    # `./...` over a module with no package: vet exits 0 having checked nothing.
    if grep -qF 'matched no packages' <<<"$out"; then vet="no result, not counted"; fi
    if [ "$sctool" != "not pinned in go.mod" ]; then
      # stdout only: a failed build of the tool itself prints located errors on stderr, and is no result.
      rc=0; out="$(go tool staticcheck ./... 2>/dev/null)" || rc=$?
      sc="$(go_count "$out" "$rc")"
    fi
  fi
  tot=0; missing=""
  for row in "gofmt=$fmt" "go vet=$vet" "staticcheck=$sc"; do
    case "${row#*=}" in
      *[!0-9]*) missing="${missing:+$missing, }${row%%=*}" ;;
      *) tot=$((tot + ${row#*=})) ;;
    esac
  done
  echo "stack:   go (go.mod)"
  echo "tools:   go: $gopath · gofmt: $(command -v gofmt || echo none) · staticcheck: $sctool"
  echo "sources: the module as go.mod sees it, ./... (code-dir arguments are not used)"
  echo
  echo "── TOTAL ──────────────────────────────"
  printf "  gofmt                : %s\n  go vet               : %s\n  staticcheck          : %s\n  TOTAL                : %s\n" \
    "$fmt" "$vet" "$sc" "$tot"
  echo
  # A module that does not build is no ratchet case, whatever else is missing: named first.
  if [ "$broken" -gt 0 ]; then echo "  verdict: none — does not build (go vet reports compile errors)"
  elif [ -n "$missing" ]; then echo "  verdict: none — not counted: $missing"
  else echo "  verdict: $(verdict "$tot")"; fi
  exit 0
fi

# ── find a venv with the strict tools ────────────────────────────────────
BIN=""
for cand in "${RETAINER_LINT_VENV:-}/bin" "./.venv/bin" "$PWD/.venv/bin"; do
  [ -x "$cand/ruff" ] && [ -x "$cand/flake8" ] && [ -x "$cand/mypy" ] && { BIN="$cand"; break; }
done
if [ -z "$BIN" ]; then
  command -v ruff >/dev/null && command -v flake8 >/dev/null && command -v mypy >/dev/null \
    && BIN="$(dirname "$(command -v ruff)")" \
    || { echo "no strict tools (ruff/flake8+WPS/mypy). Install the box's requirements-dev.txt or set RETAINER_LINT_VENV=path" >&2; exit 1; }
fi

# ── sources: arguments, else top-level dirs with .py per git, else '.' ─────
SRC="$*"
if [ -z "$SRC" ]; then
  SRC="$(git ls-files '*.py' 2>/dev/null | grep -v '/migrations/' | sed 's|/[^/]*$||' | sort -u | grep -v '^$' | tr '\n' ' ' || true)"
  [ -z "$SRC" ] && SRC="."
fi
echo "tools: $BIN"
echo "sources:   $SRC"
echo

RUFF_SEL="E,F,W,I,N,UP,B,C4,SIM,D"       # the box's wide select
TMPCFG="$(mktemp)"
printf '[flake8]\nmax-line-length = 99\nextend-select = WPS\nextend-exclude = .venv,.git,__pycache__,migrations\n' > "$TMPCFG"
trap 'rm -f "$TMPCFG"' EXIT

# ── measurements (isolated from project configs — measures the BOX, not the current gate) ──
# --output-format=concise is REQUIRED: ruff ≥0.15 prints diagnostics in the full style by default
# (rustc-like `-->`), where grep 'file:line:col:' matches NO line → a false ruff=0.
ruff=$("$BIN/ruff" check --isolated --select="$RUFF_SEL" --line-length=99 --output-format=concise $SRC 2>/dev/null | grep -cE '^[^ ].*:[0-9]+:[0-9]+:' || true)
fmt=$("$BIN/ruff" format --isolated --check --line-length=99 $SRC 2>/dev/null | grep -c 'Would reformat' || true)
wps=$("$BIN/flake8" --config="$TMPCFG" $SRC 2>/dev/null | grep -cE ':[0-9]+:[0-9]+: ' || true)
myp=$("$BIN/mypy" --strict --ignore-missing-imports --no-error-summary --config-file=/dev/null $SRC 2>/dev/null | grep -c 'error:' || true)
tot=$((ruff + fmt + wps + myp))

echo "── TOTAL ──────────────────────────────"
printf "  ruff (wide select)    : %s\n  format               : %s\n  WPS (wemake)         : %s\n  mypy strict          : %s\n  TOTAL                : %s\n" \
  "$ruff" "$fmt" "$wps" "$myp" "$tot"
echo

# ── WPS by category (first digit of the code) → phase order ──────────────────────
echo "── WPS by category (phased ratchet: practices+complexity → consistency → names/style) ──"
"$BIN/flake8" --config="$TMPCFG" --statistics -q $SRC 2>/dev/null | grep -E '^[0-9]+[[:space:]]+WPS' \
  | awk '{n=$1; c=$2; d=substr(c,4,1); cnt[d]+=n; top[d]=top[d] sprintf("      %-9s %s\n", c, n" · "substr($0, index($0,$3)))}
    END{
      split("1 names;2 complexity;3 consistency;4 practices;5 OOP;6 framework", nm, ";");
      for(i in nm){split(nm[i],p," "); label[p[1]]=p[2]}
      order="4 2 3 1 5 6";  # practices+complexity first, names/style later
      split(order, ord, " ");
      for(j=1;j<=length(ord);j++){d=ord[j]; if(cnt[d]>0){printf "  WPS%sxx %-16s %s\n", d, label[d], cnt[d]}}
    }' || true
echo
echo "  verdict: $(verdict "$tot" "enable WPS by category")"

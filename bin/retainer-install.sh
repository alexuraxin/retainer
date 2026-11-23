#!/usr/bin/env bash
# retainer: bring the machine up to what retainer runs on — a check by default, an install on request.
#
#   retainer-install.sh                       check: what is present, what is missing, how it gets installed
#   retainer-install.sh --summary             one line when a required or recommended tool is missing, else nothing
#   retainer-install.sh --install <group>...  install the groups: recommended · pages · ghostrefs · gitea · keys (moves a key an old config names by path to its fixed file)
# exit 0 — the required group is complete (check) / every install step succeeded · 1 — a required tool
#      is missing / an install step failed or cannot run here · 2 — usage
#
# complexity: keep, step 7 — nothing else looks at the machine; a missing tool surfaces as the first failed hook
#
# Plain bash 3.2 and no python: the script must run on a machine that has neither a real python3 nor brew.
# What needs an administrator password — Apple's developer tools and Homebrew — is never run from here:
# the person runs the printed lines in Terminal. On Linux nothing is installed, the apt lines are printed.
# The DeepSeek key is reported as set or missing; its value is never read into output. The same holds
# for what the gitea group makes: the password, the access token and the runner's registration token go
# into files or the environment of one call, never through run_step, which prints its arguments.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=bin/retainer-config.sh
. "$ROOT/bin/retainer-config.sh"   # retainer_cfg: flat keys of the global config, awk only
OS="${RETAINER_INSTALL_OS:-$(uname -s)}"
XCODE_SELECT="${RETAINER_XCODE_SELECT:-xcode-select}"
STUB_DIR="${RETAINER_STUB_DIR:-/usr/bin}"
KEY_PATH="${RETAINER_DEEPSEEK_KEY_PATH:-$HOME/.config/retainer/deepseek_key}"
BREW_URL="https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"
# The agent merge path: a root-owned copy of the engine script the owner allows the agent to run. Its
# tracker address is a constant in the copy, taken from the engine script itself.
GATED_SRC="$ROOT/bin/retainer-merge-gated.sh"
# The only directory the gated script trusts itself in is its own INSTALL_DIR, read from the script.
# The value up to the first blank: a trailing comment is not part of it. Several such lines are
# refused in gated_path_ok, not resolved here.
GATED_PATH="${RETAINER_GATED_PATH:-$(sed -n 's/^INSTALL_DIR=\([^[:space:]]*\).*/\1/p' "$GATED_SRC" 2>/dev/null)/retainer-merge-gated.sh}"
GATED_OWNER="${RETAINER_GATED_OWNER:-root}"
GATED_DEFAULT_TRACKER="$(sed -n 's/^INSTALLED_TRACKER=//p' "$GATED_SRC" 2>/dev/null)"
# Where the installers put their tools without adding them to a running session's PATH: Homebrew on
# Apple Silicon, uv tools, cargo. Searched here too, so a fresh install is found at once; a tool found
# only there is reported as "not on PATH" with the line that adds it, because the session cannot run it.
SESSION_PATH="$PATH"
EXTRA_PATH="${RETAINER_INSTALL_EXTRA_PATH-/opt/homebrew/bin /usr/local/bin $HOME/.local/bin $HOME/.cargo/bin}"
for dir in $EXTRA_PATH; do
  [ -d "$dir" ] || continue
  case ":$PATH:" in *":$dir:"*) ;; *) PATH="$PATH:$dir" ;; esac
done
export PATH

usage(){ echo "usage: retainer-install.sh [--summary | --install recommended|pages|ghostrefs|gitea|keys ...]" >&2; exit 2; }

# The local Gitea the gitea group sets up, and the first line of the app.ini it writes: an app.ini
# without that line is someone's tracker, answering or not, and the group leaves it alone.
LOCAL_TRACKER="http://localhost:3000"
GITEA_MARK="; written by retainer-install.sh"
WAIT_TRIES="${RETAINER_INSTALL_WAIT:-30}"

# group|tool|what it gives|how it is installed (brew:<pkg> · uv-tool:<pkg> · npm:<pkg> · cargo:<pkg> · - = by the person)
TABLE='required|devtools|Apple developer tools: git and python3|-
required|git|version control|-
required|python3|runs the hooks and the guard|-
required|curl|talks to the tracker|-
brew|brew|Homebrew: installs everything below|-
recommended|uv|Python 3.12 and project environments|brew:uv
recommended|graphify|code map: where a name is defined, who calls it|uv-tool:graphifyy
recommended|shellcheck|checks bash scripts in the gate|brew:shellcheck
pages|node|runs the page checks|brew:node
pages|biome|lints and formats page code|brew:biome
ghostrefs|cargo|Rust toolchain, builds ghostrefs|brew:rust
ghostrefs|pyright-langserver|Python references for ghostrefs|npm:pyright
ghostrefs|ghostrefs|finds code kept alive only by its tests|cargo:ghostrefs
gitea|gitea|the tracker: tasks, pull requests and CI on this Mac|brew:gitea
gitea|gitea-runner|runs the CI jobs of every project on this Mac|brew:gitea-runner'

macos(){ [ "$OS" = Darwin ]; }

# Apple ships git and python3 as stubs that open a dialog: in the stub directory they count only with the
# developer tools in place. Every other tool there (curl) is real.
devtools(){ macos || return 0; "$XCODE_SELECT" -p >/dev/null 2>&1; }

present(){ # present <tool> — exit 0 when the tool is usable
  local found
  case "$1" in
    devtools) devtools; return ;;
    python3) sh "$ROOT/hooks/retainer-python" --check; return ;;
  esac
  found="$(command -v "$1" 2>/dev/null)" || return 1
  [ "$1" = git ] && macos || return 0
  case "$found" in "$STUB_DIR"/*) devtools ;; *) return 0 ;; esac
}

shown(){ # shown <group> <tool> — the row exists on this system
  macos && return 0
  case "$1:$2" in brew:*|required:devtools) return 1 ;; esac
  return 0
}

# The four keys the settings page takes, one fixed file each: name|file|the variable that wins|the label.
KEYS_DIR="$HOME/.config/retainer"
KEY_ROWS='gitea|gitea_token|GITEA_TOKEN|gitea token
gitlab|gitlab_token||gitlab token
github|github_token|GITHUB_TOKEN|github token
deepseek|deepseek_key|DEEPSEEK_API_KEY|deepseek key'

key_file(){ # key_file <name> <file> — where the page writes that key; the DeepSeek file keeps its test seam
  if [ "$1" = deepseek ]; then printf '%s' "$KEY_PATH"; else printf '%s' "$KEYS_DIR/$2"; fi
}

key_status(){ # key_status <file> [variable] — set (environment) · set · missing; never the value
  [ -n "${2:-}" ] && [ -n "${!2:-}" ] && { echo "set (environment)"; return; }
  grep -q '[^[:space:]]' "$1" 2>/dev/null && { echo "set"; return; }
  echo "missing"
}

# keys_section — each key set or missing, and every path line an old config still names: no script
# reads those any more, and `--install keys` moves them. Read-only, as the whole check is.
keys_section(){
  local name file env label state github
  echo
  echo "KEYS — pasted on the settings page: /retainer:settings"
  while IFS='|' read -r name file env label; do
    state="$(key_status "$(key_file "$name" "$file")" "$env")"
    if [ "$state" = missing ]; then printf '  ○ %-19s %s\n' "$label" "missing — add it on the settings page: /retainer:settings"
    else printf '  ✓ %-19s %s\n' "$label" "$state"; fi
  done <<EOF
$KEY_ROWS
EOF
  while IFS='|' read -r name file env label; do
    [ -n "$(retainer_cfg "${file}_path" "")" ] &&
      printf '  ! %-19s %s\n' "${file}_path" "the config names a key path no script reads any more — move it: retainer-install.sh --install keys"
  done <<EOF
$KEY_ROWS
EOF
  github="$(retainer_cfg github_url "")"; github="${github%/}"
  [ -n "$github" ] || return 0
  if ! retainer_host_url "$github"; then
    printf '  ✗ %-19s %s\n' "github_url" "not a bare http(s) host address — fix it on the settings page: /retainer:settings"
  elif [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$github" 2>/dev/null)" != 000 ]; then
    printf '  ✓ %-19s %s\n' "github" "$github"
  else
    printf '  ! %-19s %s\n' "github" "$github does not answer"
  fi
}

# keys_move — the keys group: a key an old config names by path goes to its fixed file, and the line
# goes from the config. A fixed file that already holds another value is not overwritten: the owner
# pastes the right key on the page. A second run finds nothing to do.
keys_move(){
  local name file env label line declared fixed failed=0 moved=0
  while IFS='|' read -r name file env label; do
    line="${file}_path"
    declared="$(retainer_cfg "$line" "")"
    [ -n "$declared" ] || continue
    declared="${declared/#\~/$HOME}"
    fixed="$(key_file "$name" "$file")"
    if [ "$declared" != "$fixed" ]; then
      if ! grep -q '[^[:space:]]' "$declared" 2>/dev/null; then
        echo "! $line names $declared, which is empty or unreadable — the line is left; paste the $label on the settings page"
        failed=1; continue
      fi
      if grep -q '[^[:space:]]' "$fixed" 2>/dev/null; then
        if [ "$(tr -d '[:space:]' < "$fixed")" != "$(tr -d '[:space:]' < "$declared")" ]; then
          echo "! $fixed already holds another $label than $declared — nothing moved, the line is left; paste the right one on the settings page"
          failed=1; continue
        fi
      else
        key_copy "$declared" "$fixed" || { echo "✗ the $label could not be written to $fixed"; failed=1; continue; }
        echo "✓ the $label moved to $fixed (mode 600)"
      fi
    fi
    config_drop "$line" || { echo "✗ $line could not be removed from the config"; failed=1; continue; }
    echo "✓ $line removed from the config"; moved=1
  done <<EOF
$KEY_ROWS
EOF
  [ "$moved" = 1 ] || [ "$failed" = 1 ] || echo "· no config line names a key path, nothing to move"
  return "$failed"
}

key_copy(){ # key_copy <from> <to> — through a temp file in the target directory and a rename: mode 600
  local staged
  mkdir -p "${2%/*}" || return 1
  staged="$(mktemp "${2%/*}/.${2##*/}.XXXXXX")" || return 1
  if ! cat "$1" > "$staged" || ! mv "$staged" "$2"; then rm -f "$staged"; return 1; fi
}

config_drop(){ # config_drop <key> — the flat key's lines go; tables untouched; rewritten in place
  local cfg="${RETAINER_CONFIG:-$HOME/.config/retainer/config.toml}" staged
  staged="$(mktemp)" || return 1
  if ! awk -v k="$1" '/^[[:space:]]*\[/ { table = 1 } table || $0 !~ ("^[[:space:]]*" k "[[:space:]]*=")' "$cfg" > "$staged" ||
      ! cat "$staged" > "$cfg"; then
    rm -f "$staged"; return 1
  fi
  rm -f "$staged"
}

on_session_path(){ # on_session_path <tool> — the session itself can run the tool
  case "$1" in devtools|python3) return 0 ;; esac
  PATH="$SESSION_PATH" command -v "$1" >/dev/null 2>&1
}

path_line(){ # path_line <tool> — the shell line that puts the tool's directory on PATH
  local dir
  dir="$(dirname "$(command -v "$1")")"
  case "$dir" in
    "$HOME/.local/bin") echo "uv tool update-shell" ;;
    */homebrew/bin|/usr/local/bin) echo "echo 'eval \"\$($dir/brew shellenv)\"' >> ~/.zprofile" ;;
    *) echo "echo 'export PATH=\"$dir:\$PATH\"' >> ~/.zprofile" ;;
  esac
}

missing_in(){ # missing_in <group...> — names of tools the session cannot run, space-separated
  local want="$*" group tool rest out=""
  while IFS='|' read -r group tool rest; do
    case " $want " in *" $group "*) ;; *) continue ;; esac
    shown "$group" "$tool" || continue
    { present "$tool" && on_session_path "$tool"; } || out="$out $tool"
  done <<EOF
$TABLE
EOF
  echo "${out# }"
}

terminal_steps(){
  local need_dev="$1" need_brew="$2"
  [ -n "$need_dev$need_brew" ] || return 0
  echo
  echo "Run in Terminal yourself (they ask for your password), then run the check again:"
  [ -n "$need_dev" ] && echo "  xcode-select --install"
  [ -n "$need_brew" ] && echo "  /bin/bash -c \"\$(curl -fsSL $BREW_URL)\""
  [ -n "$need_brew" ] && echo "Then run the lines Homebrew prints under \"Next steps\" and restart the session."
}

linux_steps(){
  echo
  echo "On Linux nothing is installed from here. The commands:"
  echo "  sudo apt install git python3 curl shellcheck nodejs npm"
  echo "  curl -LsSf https://astral.sh/uv/install.sh | sh"
  echo "  uv tool install graphifyy"
  case " ${1:-} " in *" gitea "*)
    echo "  Gitea and its runner: https://docs.gitea.com/installation/install-from-binary" ;;
  esac
}

# Claude Code keeps an auto-update switch per marketplace, off for one that is not Anthropic's; with it
# off, a plugin release reaches this machine only by hand. The engine clone the gate and CI read does
# not follow the plugin at all. Both are reported, never changed: the switch lives in Claude Code's own
# state, and the clone is the person's working copy.
CLAUDE_HOME="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
ENGINE_CLONE="${RETAINER_HOME:-$HOME/retainer}"

auto_update(){ # auto_update — on · off · folder (a directory source) · unknown (no retainer marketplace)
  local file="$CLAUDE_HOME/plugins/known_marketplaces.json"
  [ -f "$file" ] || { echo unknown; return 0; }
  # The layout Claude Code writes: two-space indent per level, one key per line.
  awk '/^  "retainer": \{/ { inside = 1; seen = 1; next }
       inside && /^  \}/ { inside = 0 }
       inside && /^      "source": "directory"/ { folder = 1 }
       inside && /^    "autoUpdate": true/ { on = 1 }
       END { print (folder ? "folder" : (on ? "on" : (seen ? "off" : "unknown"))) }' "$file"
}

manifest_version(){ sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -1; }

older(){ # older <a> <b> — exit 0 when version a is below version b, part by part
  awk -v a="$1" -v b="$2" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) if (x[i] + 0 != y[i] + 0) exit !(x[i] + 0 < y[i] + 0); exit 1 }'
}

plugin_section(){
  local mine theirs
  echo
  echo "PLUGIN"
  case "$(auto_update)" in
    on)  printf '  ✓ %-19s %s\n' "auto-update" "on" ;;
    off) printf '  ✗ %-19s %s\n' "auto-update" "off — in the chat: /plugin → Marketplaces → retainer → Turn on auto-update" ;;
    folder) printf '  - %-19s %s\n' "auto-update" "the marketplace is a folder: update by hand (ONBOARDING, step 2)" ;;
    *)   printf '  ? %-19s %s\n' "auto-update" "no retainer marketplace under $CLAUDE_HOME/plugins — not checked" ;;
  esac
  mine="$(manifest_version "$ROOT/.claude-plugin/plugin.json")"
  theirs="$(manifest_version "$ENGINE_CLONE/.claude-plugin/plugin.json")"
  if [ -z "$theirs" ]; then
    printf '  - %-19s %s\n' "engine clone" "none at $ENGINE_CLONE — a project's gate and CI need one (ONBOARDING, step 4)"
  elif [ "$theirs" = "$mine" ]; then
    printf '  ✓ %-19s %s\n' "engine clone" "$theirs, the same as the plugin"
  elif [ -n "$mine" ] && older "$mine" "$theirs"; then
    printf '  ! %-19s %s\n' "engine clone" "$theirs, ahead of the plugin $mine — update the plugin, then restart Claude Code"
  else
    printf '  ! %-19s %s\n' "engine clone" "$theirs, the plugin is ${mine:-unknown} — run in Terminal: git -C $ENGINE_CLONE pull"
  fi
}

check(){
  local group tool what how title="" mark need_dev="" need_brew="" missing_required=0
  echo "retainer install — machine check ($OS)"
  while IFS='|' read -r group tool what how; do
    [ "$group" = gitea ] && continue   # the TRACKER section speaks for it
    shown "$group" "$tool" || continue
    if [ "$group" != "$title" ]; then
      title="$group"
      case "$group" in
        required) echo; echo "REQUIRED — without these the hooks and the gate do not run" ;;
        brew) echo; echo "PACKAGE MANAGER" ;;
        recommended) echo; echo "RECOMMENDED" ;;
        pages) echo; echo "OPTIONAL: pages (install group: pages)" ;;
        ghostrefs) echo; echo "OPTIONAL: ghostrefs (install group: ghostrefs, ~1 GB)" ;;
      esac
    fi
    if present "$tool" && ! on_session_path "$tool"; then
      printf '  ! %-19s %s\n' "$tool" "installed, not on PATH — run in Terminal: $(path_line "$tool"), then restart the session"
      continue
    fi
    if present "$tool"; then mark="✓"; else
      mark="✗"
      [ "$group" = required ] && missing_required=1
      [ "$tool" = devtools ] && need_dev=1
      [ "$tool" = brew ] && need_brew=1
    fi
    printf '  %s %-19s %s\n' "$mark" "$tool" "$what"
  done <<EOF
$TABLE
EOF
  keys_section
  plugin_section
  tracker_section
  gated_section
  if macos; then terminal_steps "$need_dev" "$need_brew"; else
    [ "$missing_required" = 1 ] && linux_steps
  fi
  return "$missing_required"
}

# gated_tracker — the tracker address the installed copy must carry. Fails when the configured value is
# not a plain http(s)://host[:port][/path]: the value is printed into a line the person runs under sudo.
gated_tracker(){
  local url
  url="$(retainer_cfg tracker_url "$GATED_DEFAULT_TRACKER")"
  url="${url%/}"
  plain_url "$url" || return 1
  printf '%s' "$url"
}

# plain_url <url> — http(s)://host[:port][/path] and nothing else: no userinfo to print, no leading dash
# for curl to read as an option, nothing a printed line would carry into a shell.
plain_url(){ printf '%s' "$1" | grep -qE '^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$'; }

# gitea_answers <url> — a Gitea API answers there, no token needed. Another server's page on the
# port does not count: the answer must carry the version field.
gitea_answers(){
  plain_url "$1" || return 1
  curl -s --max-time 5 "$1/api/v1/version" 2>/dev/null | grep -q '"version"'
}

# gitlab_answers <url> — GitLab answers its version route without a token with 401; a 200 there is some
# other site at a mistyped address.
gitlab_answers(){
  [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$1/api/v4/version" 2>/dev/null)" = 401 ]
}

tracker_address(){ local url; url="$(retainer_cfg tracker_url "$LOCAL_TRACKER")"; printf '%s' "${url%/}"; }

tracker_section(){
  local url gitlab
  echo
  echo "TRACKER — where the agent takes tasks and opens pull requests"
  url="$(tracker_address)"
  if ! plain_url "$url"; then
    printf '  ✗ %-19s %s\n' "tracker_url" "not a plain http(s) address in ~/.config/retainer/config.toml — fix it on the settings page: /retainer:settings"
    return 0
  fi
  present curl || { printf '  ✗ %-19s %s\n' "tracker" "not checked: curl is missing"; return 0; }
  if gitea_answers "$url"; then printf '  ✓ %-19s %s\n' "gitea" "$url"; return 0; fi
  gitlab="$(retainer_cfg gitlab_url "")"; gitlab="${gitlab%/}"
  if [ -n "$gitlab" ] && ! plain_url "$gitlab"; then
    printf '  ✗ %-19s %s\n' "gitlab_url" "not a plain http(s) address — fix it on the settings page: /retainer:settings"
  elif [ -n "$gitlab" ] && gitlab_answers "$gitlab"; then
    printf '  ✓ %-19s %s\n' "gitlab" "$gitlab"; return 0
  elif [ -n "$gitlab" ]; then
    printf '  ! %-19s %s\n' "gitlab" "$gitlab does not answer"
  fi
  if macos && present brew && gitea_paths; then
    if [ -f "$GITEA_INI" ]; then
      printf '  ! %-19s %s\n' "gitea" "set up in $GITEA_INI, but not answering at $url — start it: brew services start gitea"
      return 0
    fi
  fi
  printf '  ○ %-19s %s\n' "tracker" "none answers at $url. Three ways on:"
  if macos; then echo "    1. a local Gitea with its CI runner, installed on this Mac — install group: gitea"
  else echo "    1. a local Gitea with its CI runner — install group: gitea prints its download page"; fi
  echo "    2. a GitLab you already have — its address and token file on the settings page: /retainer:settings"
  echo "    3. no tracker — issues and merges by hand, ONBOARDING.md step 4b"
}

gated_expected(){ # gated_expected <tracker> — the bytes the install lines write
  sed "s#^INSTALLED_TRACKER=.*#INSTALLED_TRACKER=$1#" "$GATED_SRC"
}

gated_state(){ # gated_state <tracker> — missing · differs · perms · current
  local meta
  [ -e "$GATED_PATH" ] || { echo missing; return; }
  gated_expected "$1" | cmp -s - "$GATED_PATH" || { echo differs; return; }
  # The path is trusted because only root can change it: identical bytes owned by anyone else are not it.
  if macos; then meta="$(stat -f '%Su %Lp' "$GATED_PATH" 2>/dev/null)"; else meta="$(stat -c '%U %a' "$GATED_PATH" 2>/dev/null)"; fi
  [ "$meta" = "$GATED_OWNER 755" ] && echo current || echo perms
}

gated_lines(){ # gated_lines <tracker> — the Terminal lines that install the copy; never run from here
  echo "    Run in Terminal yourself (they ask for your password):"
  echo "      sudo mkdir -p '${GATED_PATH%/*}'"
  if [ "$1" = "$GATED_DEFAULT_TRACKER" ]; then
    echo "      sudo install -m 755 '$GATED_SRC' '$GATED_PATH'"
  else
    echo "      sed 's#^INSTALLED_TRACKER=.*#INSTALLED_TRACKER=$1#' '$GATED_SRC' | sudo tee '$GATED_PATH' >/dev/null"
    echo "      sudo chown root '$GATED_PATH'"
    echo "      sudo chmod 755 '$GATED_PATH'"
  fi
}

# gated_path_ok — the install path is absolute, of plain characters, without . or .. segments, and
# (when derived) the script names its INSTALL_DIR exactly once: bash keeps the last of several lines,
# the reader takes the first, and a copy installed anywhere else runs untrusted.
gated_path_ok(){
  printf '%s' "$GATED_PATH" | grep -qE '^(/[A-Za-z0-9._-]+)+/[A-Za-z0-9._-]+$' || return 1
  printf '%s' "$GATED_PATH" | grep -qE '(^|/)\.\.?(/|$)' && return 1
  [ -n "${RETAINER_GATED_PATH:-}" ] && return 0
  [ "$(grep -c '^INSTALL_DIR=' "$GATED_SRC" 2>/dev/null)" = 1 ]
}

gated_section(){
  local tracker
  echo
  echo "AGENT MERGE PATH — optional: the agent merges a pull request itself once the merge lock and the gate"
  echo "are green. Without it every merge is your button. Speaks the Gitea API of tracker_url only."
  # The copy is trusted only at an absolute path of plain characters: a derivation gone wrong (no
  # INSTALL_DIR line, a quoted value) must not print install lines for somewhere else.
  if ! gated_path_ok; then
    printf '  ✗ %-19s %s\n' "merge-gated" "install path «${GATED_PATH}» is not one plain absolute path the script trusts — no install line is printed"
    return 0
  fi
  if ! tracker="$(gated_tracker)"; then
    printf '  ✗ %-19s %s\n' "tracker_url" "not a plain http(s) address in ~/.config/retainer/config.toml — no install line is printed"
    return 0
  fi
  case "$(gated_state "$tracker")" in
    current) printf '  ✓ %-19s %s\n' "merge-gated" "installed, root-owned, matches the engine copy" ;;
    differs) printf '  ! %-19s %s\n' "merge-gated" "installed, but differs from what the engine installs now — reinstall:"
             gated_lines "$tracker" ;;
    perms)   printf '  ! %-19s %s\n' "merge-gated" "matches the engine copy but is not $GATED_OWNER-owned with mode 755 — reinstall:"
             gated_lines "$tracker" ;;
    *)       printf '  ○ %-19s %s\n' "merge-gated" "not installed"
             gated_lines "$tracker"
             echo "    Then allow exactly that path in ~/.claude/settings.json, permissions.allow:"
             echo "      \"Bash($GATED_PATH *)\""
             echo "    and set merging to auto on the settings page: /retainer:settings" ;;
  esac
}

summary(){
  local missing
  missing="$(missing_in required brew recommended)"
  [ -n "$missing" ] || return 0
  echo "retainer: $(echo "$missing" | wc -w | tr -d ' ') tools missing (${missing// /, }) — run /retainer:install"
}

run_step(){ # run_step <command...> — prints the command and its outcome, and the reason of a failure
  local log
  log="$(mktemp)"
  printf '→ %s' "$*"
  if "$@" >"$log" 2>&1; then echo "  ✓"; rm -f "$log"; return 0; fi
  echo "  ✗"
  tail -5 "$log" | sed 's/^/    /'
  rm -f "$log"
  return 1
}

install_tool(){ # install_tool <how>
  case "$1" in
    brew:*) run_step brew install "${1#brew:}" ;;
    uv-tool:*) run_step uv tool install "${1#uv-tool:}" ;;
    npm:*)
      present npm || { echo "✗ ${1#npm:} needs npm: install the group pages first"; return 1; }
      run_step npm install -g "${1#npm:}" ;;
    cargo:*) run_step cargo install "${1#cargo:}" ;;
  esac
}

install(){
  local want="$*" group tool what how failed=0
  [ -n "$want" ] || usage
  for group in $want; do
    case "$group" in recommended|pages|ghostrefs|gitea|keys) ;; *) usage ;; esac
  done
  # The keys group needs no Homebrew and installs no tool: it runs first, and alone it is the whole run.
  case " $want " in *" keys "*)
    keys_move || failed=1
    want="$(without keys $want)"
    [ -n "$want" ] || return "$failed" ;;
  esac
  if ! macos; then linux_steps "$want"; return 0; fi
  if ! present brew; then
    echo "Homebrew is missing, nothing can be installed yet."
    terminal_steps "$(devtools || echo 1)" 1
    return 1
  fi
  case " $want " in *" gitea "*)
    if ! plain_url "$(tracker_address)"; then
      echo "✗ tracker_url is not a plain http(s) address in ~/.config/retainer/config.toml — the gitea group installs nothing"
      want="$(without gitea $want)"; failed=1
    elif ! gitea_paths; then
      echo "✗ brew --prefix named no directory — the gitea group installs nothing"
      want="$(without gitea $want)"; failed=1
    elif gitea_foreign; then
      echo "✓ a Gitea or a tracker token that this group did not set up is here — the gitea group installs nothing"
      want="$(without gitea $want)"
    fi ;;
  esac
  while IFS='|' read -r group tool what how; do
    case " $want " in *" $group "*) ;; *) continue ;; esac
    present "$tool" && { echo "· $tool is present, skipped"; continue; }
    install_tool "$how" || failed=1
  done <<EOF
$TABLE
EOF
  case " $want " in *" gitea "*) gitea_setup || failed=1 ;; esac
  echo "Restart the session so it sees the new tools on its PATH."
  return "$failed"
}

# ── the gitea group: a local Gitea as a brew service, its first user and token, a user-level runner ──

gitea_paths(){ # where the brew services keep their files; fails when brew names no prefix
  local prefix
  prefix="$(brew --prefix 2>/dev/null)"
  [ -n "$prefix" ] || return 1
  GITEA_WORK="$prefix/var/gitea"
  GITEA_INI="$GITEA_WORK/custom/conf/app.ini"
  RUNNER_DIR="$prefix/var/lib/gitea-runner"
  RUNNER_CFG="$prefix/etc/gitea-runner/config.yaml"
}

without(){ # without <word> <list...> — the list with every copy of the word dropped
  local drop="$1" word out=""
  shift
  for word in "$@"; do [ "$word" = "$drop" ] || out="$out $word"; done
  printf '%s' "${out# }"
}

# gitea_foreign — a Gitea this group did not set up: an app.ini without the mark, answering or not (a
# stopped or restarting Gitea is still someone's), or, with no app.ini, any Gitea answering at the
# configured address or at the one the group would take, or a tracker token already here (it belongs
# to some tracker, which may be stopped or live outside brew). Ownership is read from the disk; an
# answer alone would let a slow neighbour be taken for ours. One this group wrote is finished on a rerun.
gitea_foreign(){
  if [ -f "$GITEA_INI" ]; then
    [ "$(head -1 "$GITEA_INI")" != "$GITEA_MARK" ]
    return
  fi
  [ -n "$(retainer_token 2>/dev/null)" ] || gitea_answers "$(tracker_address)" || gitea_answers "$LOCAL_TRACKER"
}

gitea_cli(){ gitea --work-path "$GITEA_WORK" --config "$GITEA_INI" "$@"; }   # never the binary's own directory

gitea_setup(){
  local user
  if ! { present gitea && present gitea-runner; }; then
    echo "✗ gitea or gitea-runner is not installed — nothing set up"; return 1
  fi
  user="$(id -un | tr '[:upper:]' '[:lower:]')"
  gitea_ini || return 1
  gitea_start || return 1
  gitea_user "$user" || return 1
  gitea_token "$user" || return 1
  gitea_runner "$user" || return 1
  gitea_tracker_url
}

gitea_ini(){ # the config written before the first start: SQLite in WAL from the first write on
  local staged secret_key internal_token jwt_secret lfs_jwt_secret
  [ -f "$GITEA_INI" ] && { echo "· app.ini is present, left as is"; return 0; }   # ours: gitea_foreign let it through
  secret_key="$(gitea_cli generate secret SECRET_KEY 2>/dev/null)"
  internal_token="$(gitea_cli generate secret INTERNAL_TOKEN 2>/dev/null)"
  jwt_secret="$(gitea_cli generate secret JWT_SECRET 2>/dev/null)"
  lfs_jwt_secret="$(gitea_cli generate secret LFS_JWT_SECRET 2>/dev/null)"
  [ -n "$secret_key" ] && [ -n "$internal_token" ] && [ -n "$jwt_secret" ] && [ -n "$lfs_jwt_secret" ] ||
    { echo "✗ gitea generate secret gave nothing — app.ini not written"; return 1; }
  mkdir -p "${GITEA_INI%/*}" || return 1
  staged="$(mktemp "${GITEA_INI%/*}/.app.ini.XXXXXX")" || return 1
  cat > "$staged" <<INI
$GITEA_MARK
APP_NAME = Gitea (local)
RUN_MODE = prod
RUN_USER = $(id -un)
WORK_PATH = $GITEA_WORK

[server]
PROTOCOL = http
DOMAIN = localhost
HTTP_ADDR = 127.0.0.1
HTTP_PORT = 3000
ROOT_URL = $LOCAL_TRACKER/
START_SSH_SERVER = false
DISABLE_SSH = true
LFS_START_SERVER = true
LFS_JWT_SECRET = $lfs_jwt_secret

[database]
DB_TYPE = sqlite3
PATH = $GITEA_WORK/data/gitea.db
; readers and the writer do not block each other
SQLITE_JOURNAL_MODE = WAL

[security]
INSTALL_LOCK = true
SECRET_KEY = $secret_key
INTERNAL_TOKEN = $internal_token

[oauth2]
JWT_SECRET = $jwt_secret

[service]
DISABLE_REGISTRATION = true

[repository]
ROOT = $GITEA_WORK/data/gitea-repositories

[log]
MODE = file
LEVEL = info
ROOT_PATH = $GITEA_WORK/log

[actions]
ENABLED = true
INI
  mv "$staged" "$GITEA_INI" || { rm -f "$staged"; return 1; }   # mktemp made it 0600: it holds the secrets
  echo "✓ app.ini written: $GITEA_INI (SQLite in WAL mode)"
}

gitea_start(){
  local tries=0
  gitea_answers "$LOCAL_TRACKER" && { echo "· gitea answers at $LOCAL_TRACKER, skipped"; return 0; }
  run_step brew services start gitea || return 1
  while [ "$tries" -lt "$WAIT_TRIES" ]; do
    gitea_answers "$LOCAL_TRACKER" && { echo "✓ gitea answers at $LOCAL_TRACKER"; return 0; }
    tries=$((tries + 1)); sleep 2
  done
  echo "✗ gitea did not answer at $LOCAL_TRACKER — its log: ${GITEA_WORK%/gitea}/log/gitea.log"
  return 1
}

gitea_user(){ # gitea_user <user> — the first admin and its password file; checked whatever token exists
  local user="$1" mail out password file staged
  if gitea_cli admin user list 2>/dev/null | awk 'NR > 1 { print $2 }' | grep -qxF "$user"; then
    echo "· gitea user $user exists"; return 0
  fi
  mail="$(git config --global user.email 2>/dev/null)"; [ -n "$mail" ] || mail="$user@localhost"
  # The answer carries the generated password, printed before the user is stored, so a failure's
  # answer may carry it too: it is read here and never shown.
  if ! out="$(gitea_cli admin user create --admin --username "$user" --email "$mail" --random-password 2>&1)"; then
    echo "✗ gitea admin user create --admin --username $user failed:"
    printf '%s\n' "$out" | grep -v -i password | tail -3 | sed 's/^/    /'
    return 1
  fi
  password="$(printf '%s\n' "$out" | sed -n "s/.*generated random password is '\(.*\)'.*/\1/p" | head -1)"
  file="$HOME/.config/retainer/gitea_password"
  if [ -n "$password" ] && mkdir -p "${file%/*}" && staged="$(mktemp "${file%/*}/.gitea_password.XXXXXX")" &&
      printf '%s\n' "$password" > "$staged" && mv "$staged" "$file"; then   # mktemp made it 0600
    echo "✓ gitea user $user created, admin; the web password is in $file"
  else
    [ -n "${staged:-}" ] && rm -f "$staged"
    echo "! gitea user $user created, but its password was not saved — set one in Terminal:"
    echo "    gitea --work-path '$GITEA_WORK' admin user change-password --username $user --password <new>"
  fi
}

gitea_token(){ # gitea_token <user> — the tracker token, written to the first place retainer_token reads
  local user="$1" file staged
  [ -n "$(retainer_token 2>/dev/null)" ] && { echo "· a tracker token is present, skipped"; return 0; }
  file="$(retainer_token_paths | head -1)"
  mkdir -p "${file%/*}" || return 1
  staged="$(mktemp "${file%/*}/.gitea_token.XXXXXX")" || return 1
  if ! gitea_cli admin user generate-access-token --username "$user" --token-name "retainer-$(date +%Y%m%d%H%M%S)" \
      --scopes all --raw >"$staged" 2>/dev/null || ! grep -q '[^[:space:]]' "$staged"; then
    rm -f "$staged"; echo "✗ gitea admin user generate-access-token --username $user failed — no token written"; return 1
  fi
  mv "$staged" "$file" || { rm -f "$staged"; return 1; }   # mktemp made it 0600
  echo "✓ the tracker token is in $file (mode 600)"
}

gitea_runner(){ # gitea_runner <user> — registered at user level, so every project of the user is served
  local user="$1" token host
  if [ -f "$RUNNER_DIR/.runner" ]; then
    echo "· the runner is registered, skipped"
  else
    mkdir -p "$RUNNER_DIR" "${RUNNER_CFG%/*}" || return 1
    [ -f "$RUNNER_CFG" ] && [ ! -f "$RUNNER_CFG.orig" ] && cp "$RUNNER_CFG" "$RUNNER_CFG.orig"
    cat > "$RUNNER_CFG" <<YAML
# written by retainer-install.sh; the labels here win over the ones given at registration
log:
  level: info
runner:
  file: .runner
  capacity: 1
  timeout: 3h
  # how long a request for a task waits for a busy server before it gives the task up
  fetch_timeout: 30s
  fetch_interval: 2s
  labels:
    - "self-hosted:host"
YAML
    token="$(gitea_cli actions generate-runner-token --scope "$user" 2>/dev/null)"
    [ -n "$token" ] || { echo "✗ gitea actions generate-runner-token --scope $user failed — the runner is not registered"; return 1; }
    host="$(uname -n)"; host="${host%%.*}"
    if ! (cd "$RUNNER_DIR" && GITEA_RUNNER_REGISTRATION_TOKEN="$token" gitea-runner register --no-interactive \
        --instance "$LOCAL_TRACKER" --name "$host" --labels self-hosted:host --config "$RUNNER_CFG" >/dev/null 2>&1); then
      echo "✗ gitea-runner register failed — the runner is not registered"; return 1
    fi
    echo "✓ the runner $host is registered for user $user, label self-hosted:host"
  fi
  if brew services list 2>/dev/null | grep -qE '^gitea-runner[[:space:]]+started'; then
    echo "· the runner service is started, skipped"
  else
    run_step brew services start gitea-runner || return 1
  fi
}

# gitea_tracker_url — the global config points at the local Gitea. The key goes on the first line, since
# a key below a [table] is not read; an empty one the settings page wrote is dropped, not repeated. The
# file is rewritten in place, so a config that is a link stays one.
gitea_tracker_url(){
  local cfg="${RETAINER_CONFIG:-$HOME/.config/retainer/config.toml}" current staged
  current="$(retainer_cfg tracker_url "")"; current="${current%/}"
  if [ -z "$current" ]; then
    mkdir -p "${cfg%/*}" || return 1
    staged="$(mktemp)" || return 1
    printf 'tracker_url = "%s"\n' "$LOCAL_TRACKER" > "$staged"
    if [ -f "$cfg" ]; then
      awk '/^[[:space:]]*\[/ { table = 1 } table || $0 !~ /^[[:space:]]*tracker_url[[:space:]]*=/' "$cfg" >> "$staged"
    fi
    if ! cat "$staged" > "$cfg"; then rm -f "$staged"; return 1; fi
    rm -f "$staged"
    echo "✓ tracker_url = $LOCAL_TRACKER in $cfg"
  elif [ "$current" != "$LOCAL_TRACKER" ]; then
    # Never print what a strange address may carry. Unreachable while install() refuses such a
    # tracker_url before the group runs; kept for the day this function gets another caller.
    plain_url "$current" || current="not a plain http(s) address"
    echo "! tracker_url is $current, not this Gitea at $LOCAL_TRACKER — change it on the settings page: /retainer:settings"
  fi
}

case "${1:-}" in
  "") check ;;
  --summary) [ $# -eq 1 ] || usage; summary ;;
  --install) shift; install "$@" ;;
  *) usage ;;
esac

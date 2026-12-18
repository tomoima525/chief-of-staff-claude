# shellcheck shell=bash
# shellcheck disable=SC2034  # config variables are used by the scripts that source this file
# Shared helpers for the cos-* commands. Sourced, not executed.

COS_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COS_REGISTRY="$COS_HOME/repos.txt"

# Defaults; override in $COS_HOME/cos.conf
COS_WORKSPACE="$HOME"
COS_TMUX_SESSION="cos"
COS_CAPACITY=4
COS_PERMISSION_MODE="default"
COS_SPAWN="worktree"
COS_CLAUDE_BIN="claude"
COS_SESSION_NAME="cos"
COS_KEEP_AWAKE=""   # command that keeps the machine awake; empty = auto-detect

if [[ -f "$COS_HOME/cos.conf" ]]; then
  # shellcheck source=/dev/null
  source "$COS_HOME/cos.conf"
fi

# Window names used by the CoS itself; repositories cannot use them.
COS_RESERVED_NAMES=("cos" "awake")

cos_die() { echo "$*" >&2; exit 1; }

cos_valid_name() {
  local name="$1" r
  [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
  for r in "${COS_RESERVED_NAMES[@]}"; do
    [[ "$name" != "$r" ]] || return 1
  done
}

# Print registered repository names, one per line.
cos_repo_names() {
  [[ -f "$COS_REGISTRY" ]] || return 0
  awk '$0 !~ /^[[:space:]]*#/ && NF >= 2 { print $1 }' "$COS_REGISTRY"
}

# Print the absolute path of a registered repository, or fail.
cos_repo_path() {
  local name="$1" path
  [[ -f "$COS_REGISTRY" ]] || return 1
  path="$(awk -v n="$name" '$0 !~ /^[[:space:]]*#/ && $1 == n { print $2; exit }' "$COS_REGISTRY")"
  [[ -n "$path" ]] || return 1
  # shellcheck disable=SC2088  # matches a literal ~/ written in repos.txt
  case "$path" in
    *..*) return 2 ;;
    "~/"*) path="$HOME/${path#"~/"}" ;;
    /*) ;;
    *) path="$COS_WORKSPACE/$path" ;;
  esac
  printf '%s\n' "$path"
}

cos_has_session() {
  tmux has-session -t "$COS_TMUX_SESSION" 2>/dev/null
}

cos_running_windows() {
  tmux list-windows -t "$COS_TMUX_SESSION" -F '#W' 2>/dev/null || true
}

# Command that keeps the machine awake while the CoS runs, if one is available.
cos_keep_awake_cmd() {
  if [[ -n "$COS_KEEP_AWAKE" ]]; then
    echo "$COS_KEEP_AWAKE"
  elif command -v caffeinate >/dev/null 2>&1; then
    echo "caffeinate -ims"
  elif command -v systemd-inhibit >/dev/null 2>&1; then
    echo "systemd-inhibit --what=idle:sleep --who=chief-of-staff --why=remote-sessions sleep infinity"
  fi
}

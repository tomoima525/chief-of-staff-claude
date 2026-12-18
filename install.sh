#!/usr/bin/env bash
# Install (or update) chief-of-staff-claude into a CoS home directory.
#
#   ./install.sh [COS_HOME]     default: ~/cos
#
# Tool files (bin/, lib/) are always refreshed. Your files (CLAUDE.md, repos.txt,
# cos.conf, user-settings.json, .claude/settings.json) are created only if missing.
set -euo pipefail

src="$(cd "$(dirname "$0")" && pwd)"
dest="${1:-$HOME/cos}"

[[ "$dest" != "$src" ]] || { echo "install into a directory other than the repository" >&2; exit 1; }

mkdir -p "$dest/bin" "$dest/lib" "$dest/worker-bin" "$dest/.claude"
cp "$src"/bin/* "$dest/bin/"
cp "$src"/lib/* "$dest/lib/"
cp "$src"/worker-bin/* "$dest/worker-bin/"
chmod +x "$dest"/bin/* "$dest"/worker-bin/*

copy_if_missing() {
  local from="$1" to="$2"
  if [[ -e "$to" ]]; then
    echo "  kept     ${to#"$dest/"}"
  else
    cp "$from" "$to"
    echo "  created  ${to#"$dest/"}"
  fi
}

echo "Installing into $dest"
echo "  updated  bin/ lib/ worker-bin/"
copy_if_missing "$src/templates/CLAUDE.md"          "$dest/CLAUDE.md"
copy_if_missing "$src/templates/repos.txt"          "$dest/repos.txt"
copy_if_missing "$src/templates/cos.conf"           "$dest/cos.conf"
copy_if_missing "$src/templates/user-settings.json" "$dest/user-settings.json"
copy_if_missing "$src/templates/cos-settings.json"  "$dest/.claude/settings.json"
copy_if_missing "$src/templates/opencode-policy.json" "$dest/opencode-policy.json"

for cmd in tmux git jq claude; do
  command -v "$cmd" >/dev/null || echo "warning: $cmd not found" >&2
done

cat <<EOF

Next steps:
  1. Edit $dest/cos.conf and $dest/repos.txt
  2. Describe your repositories in $dest/CLAUDE.md
  3. $dest/bin/install-user-settings     # merge shared safety rules into ~/.claude/settings.json
  4. Run 'claude remote-control' once in $dest and in each repository to accept first-run prompts
  5. $dest/bin/start-cos
EOF

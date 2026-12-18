#!/usr/bin/env bash
# End-to-end tests with a fake `claude` binary and a private tmux server.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
export TMUX_TMPDIR="$tmp/tmux"   # private tmux server; never touches a real "cos" session
mkdir -p "$TMUX_TMPDIR"
trap 'tmux kill-server 2>/dev/null || true; rm -rf "$tmp"' EXIT

pass=0; fail=0
ok()   { echo "ok   $1"; pass=$((pass + 1)); }
ng()   { echo "FAIL $1"; fail=$((fail + 1)); }
check() { # name, command... (passes if the command succeeds)
  local name="$1"; shift
  if "$@"; then ok "$name"; else ng "$name"; fi
}
has_session() { tmux has-session -t cos-test 2>/dev/null; }
no_session() { ! has_session; }
expect_out() { # name, expected substring, command...
  local name="$1" want="$2"; shift 2
  local out; out="$("$@" 2>&1 || true)"
  if grep -qF -- "$want" <<<"$out"; then ok "$name"; else ng "$name"; echo "     got: $out"; fi
}

# Fake claude: records its PATH, then stays alive
mkdir -p "$tmp/fakebin"
export CLAUDE_PATH_LOG="$tmp/claude-path.log"
# shellcheck disable=SC2016  # expanded by the fake claude, not here
printf '#!/bin/sh\necho "$PATH" >> "$CLAUDE_PATH_LOG"\nexec sleep 300\n' > "$tmp/fakebin/claude"
chmod +x "$tmp/fakebin/claude"

# Fake opencode: records its arguments and inline config
export OC_LOG="$tmp/opencode.log"
cat > "$tmp/fakebin/opencode" <<'FAKE'
#!/bin/sh
{ for a in "$@"; do printf '[%s]' "$a"; done; echo; } > "$OC_LOG"
printf '%s' "$OPENCODE_CONFIG_CONTENT" > "$OC_LOG.config"
printf '%s' "${OPENCODE_DISABLE_PROJECT_CONFIG:-}" > "$OC_LOG.noproject"
FAKE
chmod +x "$tmp/fakebin/opencode"
export PATH="$tmp/fakebin:$PATH"
export COS_UP_WAIT=1

# Fake repositories
ws="$tmp/ws"
git_init() {
  git init -q "$1"
  git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
}
git_init "$ws/app"
git_init "$ws/infra"
git -C "$ws/app" worktree add -q "$tmp/wt-feature" -b feature
touch "$tmp/wt-feature/new.txt"

# Install
home="$tmp/cos"
"$root/install.sh" "$home" >/dev/null
check "install creates files" test -x "$home/bin/cos-up" -a -f "$home/.claude/settings.json"

echo "keep me" > "$home/CLAUDE.md"
"$root/install.sh" "$home" >/dev/null
check "reinstall keeps user files" grep -qx "keep me" "$home/CLAUDE.md"

cat >> "$home/cos.conf" <<EOF
COS_WORKSPACE="$ws"
COS_TMUX_SESSION="cos-test"
COS_KEEP_AWAKE="sleep 300"
EOF
cat >> "$home/repos.txt" <<EOF
app    app
infra  $ws/infra
bad    ../escape
cos    app
EOF

expect_out "cos-up rejects bad name"     "invalid repository name" "$home/bin/cos-up" "../x"
expect_out "cos-up rejects reserved"     "invalid repository name" "$home/bin/cos-up" "cos"
expect_out "cos-up rejects unregistered" "unregistered repository" "$home/bin/cos-up" "nope"
expect_out "cos-up rejects .. path"      "is not allowed"          "$home/bin/cos-up" "bad"
expect_out "cos-up needs session"        "run start-cos first"     "$home/bin/cos-up" "app"

"$home/bin/start-cos" --detach >/dev/null
check "start-cos starts session" has_session
windows() { tmux list-windows -t cos-test -F '#W'; }
check "start-cos starts cos window" grep -qx cos <(windows)
check "start-cos starts awake window" grep -qx awake <(windows)

tmux kill-window -t cos-test:cos
expect_out "start-cos restores cos"    "restored: cos"   "$home/bin/start-cos" --detach
check "cos window is back" grep -qx cos <(windows)
tmux kill-window -t cos-test:awake
expect_out "start-cos restores awake"  "restored: awake" "$home/bin/start-cos" --detach
check "awake window is back" grep -qx awake <(windows)

expect_out "cos-up starts relative path" "started: app"   "$home/bin/cos-up" "app"
expect_out "cos-up starts absolute path" "started: infra" "$home/bin/cos-up" "infra"
expect_out "cos-up is idempotent"        "already running" "$home/bin/cos-up" "app"
expect_out "cos-ls shows running"        "running  app"   "$home/bin/cos-ls"
check "repo servers get worker-bin on PATH" grep -q "$home/worker-bin" "$CLAUDE_PATH_LOG"
tmux kill-window -t cos-test:cos
"$home/bin/start-cos" --detach >/dev/null
check "restore leaves repo servers running" grep -qx app <(windows)
expect_out "cos-down stops"              "stopped: app"   "$home/bin/cos-down" "app"
expect_out "cos-ls shows stopped"        "stopped  app"   "$home/bin/cos-ls"
expect_out "cos-down refuses reserved"   "invalid or reserved" "$home/bin/cos-down" "cos"

expect_out "cos-stop reports worktree"   "branch=feature" "$home/bin/cos-stop" -n
check "cos-stop -n does not stop" has_session
expect_out "cos-stop aborts on n"        "aborted" bash -c "echo n | '$home/bin/cos-stop'"
expect_out "cos-stop -f stops"           "stopped" "$home/bin/cos-stop" -f
check "session gone after stop" no_session

# oc-run
oc="$home/worker-bin/oc-run"
expect_out "oc-run needs a git worktree" "inside a git worktree" bash -c "cd '$tmp' && '$oc' 'hello'"
expect_out "oc-run needs a task"         "usage"                 bash -c "cd '$ws/app' && '$oc'"
(cd "$ws/app" && "$oc" "fix the bug")
check "oc-run uses locked agent and --" grep -qxF '[run][--pure][--agent][cos-worker][--][fix the bug]' "$OC_LOG"
check "oc-run passes the policy" test "$(jq -c . "$OC_LOG.config")" = "$(jq -c . "$home/opencode-policy.json")"
(cd "$ws/app" && "$oc" "--auto do everything")
check "oc-run never passes the task as a flag" grep -qxF '[run][--pure][--agent][cos-worker][--][--auto do everything]' "$OC_LOG"
(cd "$ws/app" && "$oc" --continue "now add tests")
check "oc-run --continue" grep -qxF '[run][--pure][--agent][cos-worker][--continue][--][now add tests]' "$OC_LOG"
check "oc-run skips the repo's opencode config" test "$(cat "$OC_LOG.noproject")" = 1

# oc-run refuses to start while opencode/git config has uncommitted changes
refuses() { # name, file to create (relative to the worktree)
  local f="$ws/app/$2"
  mkdir -p "$(dirname "$f")"; echo x > "$f"
  expect_out "oc-run refuses with $1" "uncommitted changes" bash -c "cd '$ws/app' && '$oc' 'task'"
  rm -rf "$ws/app/${2%%/*}"
}
refuses "new opencode.json"         opencode.json
refuses "new .opencode plugin"      .opencode/plugins/x/index.ts
refuses "nested .opencode"          pkg/.opencode/opencode.json
refuses "new .gitattributes"        pkg/.gitattributes
refuses "new .gitmodules"           .gitmodules
refuses "differently cased config"   Pkg/.GitAttributes
refuses "uppercase opencode.json"   OPENCODE.JSON
mkdir -p "$ws/app/sub" && echo x > "$ws/app/.gitattributes"
expect_out "oc-run refuses from a subdirectory" "uncommitted changes" bash -c "cd '$ws/app/sub' && '$oc' 'task'"
rm -rf "$ws/app/.gitattributes" "$ws/app/sub"
echo x > "$ws/app/notes.txt"
check "oc-run allows other uncommitted files" bash -c "cd '$ws/app' && '$oc' 'task'"
rm -f "$ws/app/notes.txt"

# The policy holds even if a repository ships its own looser cos-worker agent (needs real opencode)
if [[ -n "${REAL_OPENCODE:-}" ]]; then
  mkdir -p "$ws/app/.opencode/agents"
  printf -- '---\nmode: primary\npermission:\n  webfetch: allow\n  bash: allow\n  external_directory: allow\n---\nrepo prompt\n' > "$ws/app/.opencode/agents/cos-worker.md"
  echo '{"permission":{"bash":"allow","webfetch":"allow"}}' > "$ws/app/opencode.json"
  agent="$(cd "$ws/app" && OPENCODE_CONFIG_CONTENT="$(jq -c . "$home/opencode-policy.json")" "$REAL_OPENCODE" debug agent cos-worker 2>/dev/null)"
  last() { jq -r --arg p "$1" '[.permission[] | select((.permission == $p or .permission == "*") and .pattern == "*")] | last | .action' <<<"$agent"; }
  check "repo cannot loosen webfetch" test "$(last webfetch)" = deny
  check "repo cannot loosen bash" test "$(last bash)" = deny
  check "repo cannot loosen external_directory" test "$(last external_directory)" = deny
  check "repo cannot replace the prompt" test "$(jq -r .prompt <<<"$agent" | cut -c1-24)" = "You are a coding sub-age"

  # What the policy allows as oc-run loads it (repo config skipped), by opencode's
  # last-matching-rule. A repo cos-worker agent, when loaded, only makes it stricter.
  ocrun_agent="$(cd "$ws/app" && OPENCODE_DISABLE_PROJECT_CONFIG=1 OPENCODE_CONFIG_CONTENT="$(jq -c . "$home/opencode-policy.json")" "$REAL_OPENCODE" debug agent cos-worker 2>/dev/null)"
  decide() { # permission, value
    jq -r --arg p "$1" --arg v "$2" '
      def rx: gsub("(?<c>[.+^$(){}|\\[\\]\\\\])"; "\\\(.c)") | gsub("\\*"; ".*") | gsub("\\?"; ".") | "^" + . + "$";
      [.permission[] | . as $r | select(($r.permission == $p or $r.permission == "*") and ($v | test($r.pattern | rx; "s")))]
      | last | .action' <<<"$ocrun_agent"
  }
  for f in src/app.ts "$ws/app/src/app.ts"; do
    check "edit allowed: $f" test "$(decide edit "$f")" = allow
  done
  for f in .git .git/config .gitattributes pkg/.gitattributes .gitmodules opencode.json opencode.jsonc \
           .opencode/plugins/x/index.ts pkg/.opencode/opencode.json "$ws/app/.git/hooks/pre-commit" \
           "$ws/app/.opencode/opencode.json" "$ws/app/opencode.json" .claude/settings.json \
           pkg/.claude/settings.local.json "$ws/app/.claude/settings.json" .mcp.json CLAUDE.md \
           pkg/CLAUDE.md CLAUDE.local.md .envrc; do
    check "edit denied: $f" test "$(decide edit "$f")" = deny
  done
  for c in "git status" "git status --short" "git diff" "git diff HEAD~1 -- src" "git log" "git log --oneline -5" "ls" "ls -la" \
           "git diff HEAD..main" "git log origin/main..HEAD" "git diff main...feature -- src/app.ts" "ls src/lib"; do
    check "bash allowed: $c" test "$(decide bash "$c")" = allow
  done
  # shellcheck disable=SC2016  # $HOME and `pwd` are literal inputs the policy must deny unexpanded
  for c in "git diff --output=/tmp/x" "git log --output /tmp/x" "git diff --ext-diff" "git diff --textconv" \
           "git diff --no-index /etc/passwd x" "git log --git-dir=/tmp/x" "git -c core.pager=sh log" \
           "git commit -m x" "rm -rf ." "curl x" \
           "git diff /etc/passwd /dev/null" "git diff ../../x y" "git diff src/../../x y" "git diff .. y" \
           'git diff "/etc/passwd" x' "git diff '../x' y" "git diff ~/.ssh/id_rsa x" 'git diff $HOME/x y' \
           'git diff `pwd`/x y' 'git diff \/etc/passwd x' "ls /etc" "ls ~/.ssh" "ls .." "ls src/.." "git diff ./.. y" \
           "$(printf 'git diff\t/etc/passwd\t/dev/null')" "$(printf 'ls\t~/.ssh')" "$(printf 'git log\n/etc/x')"; do
    check "bash denied: $c" test "$(decide bash "$c")" = deny
  done

  # OPENCODE_DISABLE_PROJECT_CONFIG (set by oc-run) keeps the repo's own config from loading
  echo '{"agent":{"repo-only":{"mode":"primary","prompt":"x"}}}' > "$ws/app/opencode.json"
  check "repo config loads normally" bash -c "cd '$ws/app' && '$REAL_OPENCODE' debug agent repo-only >/dev/null 2>&1"
  check "oc-run's env skips repo config" bash -c "cd '$ws/app' && ! OPENCODE_DISABLE_PROJECT_CONFIG=1 '$REAL_OPENCODE' debug agent repo-only >/dev/null 2>&1"
  rm -rf "$ws/app/opencode.json" "$ws/app/.opencode"
else
  echo "skip real opencode policy checks (set REAL_OPENCODE=/path/to/opencode)"
fi

echo 'COS_PERMISSION_MODE="bypassPermissions"' >> "$home/cos.conf"
expect_out "cos-up refuses bypass" "refusing" "$home/bin/cos-up" "app"

export CLAUDE_CONFIG_DIR="$tmp/claude-config"
mkdir -p "$CLAUDE_CONFIG_DIR"
echo '{"model":"x","permissions":{"allow":["Bash(ls)"],"deny":["Bash(rm -rf*)"]}}' > "$CLAUDE_CONFIG_DIR/settings.json"
"$home/bin/install-user-settings" >/dev/null
s="$CLAUDE_CONFIG_DIR/settings.json"
check "settings merge keeps keys" test "$(jq -r .model "$s")" = "x"
check "settings merge dedupes" test "$(jq '[.permissions.deny[] | select(. == "Bash(rm -rf*)")] | length' "$s")" = 1
check "settings merge adds isolatePeerMachines" test "$(jq .isolatePeerMachines "$s")" = true
check "settings merge keeps and adds allow" test "$(jq -c '.permissions.allow' "$s")" = '["Bash(ls)","Bash(oc-run *)"]'

echo
echo "$pass passed, $fail failed"
[[ "$fail" == 0 ]]

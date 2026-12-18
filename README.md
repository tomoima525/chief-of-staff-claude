# chief-of-staff-claude

Use Claude on your phone as a **Chief of Staff** that directs, monitors and reviews
[Claude Code](https://code.claude.com/docs/en/overview) sessions running on your own computer,
across several repositories, while you are away from your desk.

```
phone ──(Remote Control)──▶ cos session (your computer)
                               │  SendMessage / notify_when_idle
                               ├─▶ my-app-*        worker sessions, one git worktree each
                               ├─▶ my-app-infra-*
                               └─▶ my-site-*
phone ──(Remote Control)──▶ step into any worker session directly
```

- **One CoS, many repositories.** The CoS starts a repository's Remote Control server only when it
  is needed (`cos-up`) and stops it afterwards (`cos-down`).
- **Monitor and give feedback.** The CoS sends tasks to worker sessions with
  [cross-session messaging](https://code.claude.com/docs/en/cross-session-messaging), is notified
  when they finish, reviews the result and sends back concrete feedback.
- **You stay in control.** Permission prompts from every session go to your phone. The CoS cannot
  edit code, cannot widen its own scope, and is told never to deploy, push to the default branch or merge.

It is a small set of shell scripts and templates around features built into Claude Code;
there is no server and nothing to host.

## Requirements

- Claude Code with [Remote Control](https://code.claude.com/docs/en/remote-control) available on your
  plan (on Team/Enterprise an admin may need to enable it) and cross-session messaging
- macOS or Linux, `bash`, `tmux`, `git`, `jq`
- The Claude app on your phone, signed in to the same account

## Install

```bash
git clone https://github.com/<you>/chief-of-staff-claude.git
cd chief-of-staff-claude
./install.sh ~/cos            # the CoS home directory; default ~/cos
```

`install.sh` copies the commands into `~/cos/bin` and creates your own files from `templates/`
(existing files are never overwritten, so re-run it to update the commands):

```
~/cos/
├── CLAUDE.md               the CoS's role and rules — describe your repositories here
├── repos.txt               repositories the CoS may operate on (you edit this; the CoS cannot)
├── cos.conf                workspace path, tmux session name, capacity, permission mode
├── user-settings.json      shared safety rules for all sessions
├── opencode-policy.json    optional: what opencode may do when a worker calls oc-run
├── .claude/settings.json   the CoS's own permissions
├── bin/                    start-cos, cos-up, cos-down, cos-ls, cos-stop, install-user-settings
├── worker-bin/             oc-run (on the PATH of worker sessions only)
└── lib/
```

Then, once, at your desk:

1. Set `COS_WORKSPACE` in `~/cos/cos.conf` and list your repositories in `~/cos/repos.txt`:
   ```
   my-app        my-app
   my-app-infra  projects/my-app-infra
   ```
2. Describe what each repository is for in `~/cos/CLAUDE.md`.
3. Merge the shared safety rules into `~/.claude/settings.json` (a backup is taken first):
   ```bash
   ~/cos/bin/install-user-settings
   ```
4. Run `claude remote-control` once in `~/cos` and in each repository, accept the workspace trust and
   Remote Control prompts, then press Ctrl+C.
5. Turn on **Trusted Devices** in your claude.ai account settings and register your phone
   (see [Remote Control](https://code.claude.com/docs/en/remote-control)).

## Daily use

| When | Who | What |
|---|---|---|
| Before you leave | you, at your desk | `~/cos/bin/start-cos` — starts a keep-awake helper and the CoS session in tmux |
| While away | you, on your phone | open `cos` in the Claude app's Code session list and give it work |
| While away | the CoS | `cos-up <repo>` / `cos-down <repo>` / `cos-ls`, then directs and reviews worker sessions |
| While away | you, on your phone | approve permission prompts; open a new worker session when the CoS asks; step into any session |
| When you're back | you, at your desk | `~/cos/bin/cos-stop` — lists worktrees with uncommitted or unpushed work, then stops everything |

`cos-stop -n` only checks; `cos-stop -f` stops without asking.

If the `cos` or `awake` window was stopped by hand (Ctrl+C, `exit`) or crashed, run `start-cos` again:
it recreates the missing windows and leaves running repository servers alone. Detaching (`Ctrl-b d`)
or closing the terminal does not stop anything.

### Adding a repository

1. Clone it somewhere, run `claude remote-control` in it once and accept the prompts.
2. Add `<name> <path>` to `~/cos/repos.txt`.
3. Optionally describe it in `~/cos/CLAUDE.md`.

There is deliberately no way for the CoS to accept first-run prompts or edit `repos.txt`, so new
repositories can only be added at your desk.

## Optional: delegating to opencode from worker sessions

Worker sessions must be Claude Code (they rely on Remote Control, `--spawn worktree` and
cross-session messaging), but a worker can hand a task to [opencode](https://opencode.ai) and review
the result. `cos-up` puts `~/cos/worker-bin` on every repository server's PATH, which provides:

```bash
oc-run "Refactor src/auth into smaller modules"     # new opencode session in this worktree
oc-run --continue "Also update the tests"            # continue the last one
```

How it stays inside the same security model:

- Claude Code's rules only see the `oc-run` command, not what opencode does inside it, so opencode is
  locked down separately by `~/cos/opencode-policy.json`: a dedicated `cos-worker` agent that may read,
  search and edit files in the worktree, run only `git status/diff/log` and `ls`, and is denied
  everything else (`*` → deny, no web access, no directories outside the worktree, no `.env` files).
- It may not edit `.git`, `.gitattributes`, `.gitmodules`, `opencode.json(c)`, `.opencode/`, `.claude/`,
  `.mcp.json`, `CLAUDE.md`, `CLAUDE.local.md` or `.envrc`, and git flags that write files or run external
  programs (`--output`, `--ext-diff`, `--textconv`, `--no-index`, `--git-dir`, ...) are denied, so an
  edit cannot turn into running a command in opencode, git or the Claude Code worker. On macOS opencode
  matches these file rules without case, like the filesystem.
- Commands may not take absolute, `~`, `..` or `$`-expanded paths (or contain tabs or newlines), since `git diff` with a path outside
  the worktree silently reads it with `--no-index`. Git ranges such as `main..HEAD` still work.
- `oc-run` sets `OPENCODE_DISABLE_PROJECT_CONFIG=1`, so the repository's own `opencode.json` and
  `.opencode/` (MCP servers, plugins, formatters, LSP, agents) are not loaded, and it refuses to start
  while any of those files, `.gitattributes` or `.gitmodules` have uncommitted changes. Anything
  opencode or anyone else put there has to be reviewed and committed before the next run.
- The policy is passed with `OPENCODE_CONFIG_CONTENT`. Even when project config is loaded (e.g. by
  running `opencode` yourself), a repository that ships a looser `cos-worker` agent or a looser global
  permission cannot loosen it, and cannot replace the agent's prompt (checked against opencode 1.19
  in `tests/run.sh`). Admin-managed opencode config still wins over it.
- The policy uses only `allow` and `deny`, never `ask`, so a non-interactive run never waits on
  (or silently decides) an approval.
- The task is passed after `--`, so it can never be read as an opencode flag such as `--auto`.
- `user-settings.json` allows `oc-run`, denies calling `opencode` directly, and denies reading
  opencode's own config and credentials.
- `--pure` disables external opencode plugins.

To let opencode run your tests, add the commands to the `bash` section of
`~/cos/opencode-policy.json` (e.g. `"npm test*": "allow"`). Check the result with
`OPENCODE_DISABLE_PROJECT_CONFIG=1 OPENCODE_CONFIG_CONTENT="$(jq -c . ~/cos/opencode-policy.json)" opencode debug agent cos-worker`.

opencode uses its own model provider credentials, stored on this machine; the same caveat about
credentials on the machine applies.

## Security model

Layer by layer, from the outside in:

| Layer | What protects you |
|---|---|
| Connection | Remote Control uses outbound HTTPS only; no inbound ports, tunnels or SSH are involved. |
| Device | Trusted Devices requires a registered phone and recent sign-in; a lost phone can be revoked from account settings. |
| CoS scope | `repos.txt` allowlist; repository names are validated; `..` paths are rejected; the CoS cannot edit files (`Edit`/`Write` denied) and may only run `cos-up`, `cos-down`, `cos-ls` without asking. |
| CoS actions | `tmux send-keys`, `tmux kill-*`, `cos-stop`, `start-cos`, `git push` and `gh pr merge` are denied for the CoS. |
| Worker sessions | Run with `--permission-mode default`; `cos-up` refuses `bypassPermissions`. Each session gets its own git worktree. |
| Messages | A message from another session can't answer a permission prompt for you; prompts still come to your phone. `isolatePeerMachines` keeps messaging to sessions on this machine unless you approve. |
| Shared rules | `user-settings.json` denies reading `.env`/`~/.aws`/`~/.ssh`, force pushes, pushes to main/master, `rm -rf`, and common destructive deploy commands (CDK, Terraform, AWS, kubectl). Adjust it to your stack. |
| Instructions | `CLAUDE.md` tells the CoS never to deploy, push to the default branch, merge, touch production data, or forward instructions from external text without your approval. |

Things this does **not** protect against, so you should handle them yourself:

- Credentials available on the machine. Keep production credentials off the computer that runs the CoS.
- Data handling. Conversation transcripts of Remote Control sessions are stored by Anthropic; check this
  against your organization's policies before using it with company code.
- Deny rules are pattern matches, not a sandbox. Treat them as a seatbelt, not a guarantee.
- Sleep. `start-cos` keeps the system awake with `caffeinate -ims` (macOS) or `systemd-inhibit` (Linux)
  until `cos-stop`, but the display is allowed to sleep so your screen still locks. A laptop still sleeps
  when its lid is closed, and on macOS system-sleep prevention only applies on AC power: keep it open and plugged in.

## Configuration

`~/cos/cos.conf`:

| Variable | Default | Meaning |
|---|---|---|
| `COS_WORKSPACE` | `$HOME/workspace` | Base directory for relative paths in `repos.txt` |
| `COS_TMUX_SESSION` | `cos` | tmux session that holds everything |
| `COS_CAPACITY` | `4` | Max concurrent sessions per repository server |
| `COS_PERMISSION_MODE` | `default` | Permission mode for worker sessions (`bypassPermissions` is refused) |
| `COS_SPAWN` | `worktree` | `--spawn` mode for repository servers |
| `COS_SESSION_NAME` | `cos` | Name of the CoS session in the Claude app |
| `COS_KEEP_AWAKE` | auto | Command that keeps the machine awake; empty = `caffeinate -ims` (macOS) or `systemd-inhibit` (Linux) |

## Development

```bash
tests/run.sh                                         # end-to-end tests with a fake claude and a private tmux server
REAL_OPENCODE=$(command -v opencode) tests/run.sh    # also check the opencode policy against a real opencode
shellcheck -x install.sh lib/common.sh bin/* worker-bin/* tests/run.sh
```

## Uninstall

```bash
~/cos/bin/cos-stop -f
rm -rf ~/cos
```

Restore `~/.claude/settings.json` from the `settings.json.bak.*` backup if you want to remove the shared rules.

## Disclaimer

This is an independent community project and is not affiliated with or endorsed by Anthropic.
Claude Code's Remote Control and cross-session messaging options may change; check the
[Claude Code docs](https://code.claude.com/docs/en/overview) if a command stops working.

## License

[MIT](LICENSE)

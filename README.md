<p align="center"><img src="assets/logo.svg" alt="agent-hats logo: a pith helmet, a hard hat and a cap" width="360"></p>

# agent-hats

Same harness, different hat. `hat explore`, `hat live`, `hat adhoc` and `hat audit` start Claude Code or
GitHub Copilot CLI wearing a hat — and a hat is more than a name: each one carries a
[constitution](#constitution-contract), a rules file that says what the role does and must not do.
That is why one agent, under different hats, does different jobs well. Each hat also gets its own
config home, so the roles never bleed into each other; only their [sessions](#sessions) are
pooled in the default home. Plain `bash`; runs on Linux, macOS and
Windows Git Bash.

Four hats ship with the repo; any Markdown file you drop into `~/.agent-hats/` is another
(see [Your own hats](#your-own-hats)).

| hat          | role                                                                 |
|--------------|----------------------------------------------------------------------|
| `explore`    | investigates and writes tickets; does not write delivery code        |
| `live`       | hands-on generalist: small fixes, tested, pushed as a DRAFT PR       |
| `adhoc`      | delivers one ticket to a DRAFT PR, with a written plan/review/test trail |
| `audit`      | one bounded pass over merged PRs and the code; writes tickets, never fixes |

```sh
hat live                # Claude Code in live mode
hat live sonnet         # same, with the "sonnet" backend (model, effort, token)
hat explore --kind copilot
hat adhoc -- "bump the version"   # with an initial prompt
```

## Install

```sh
./install.sh
```

This writes the `hat` and [`hatcheck`](#hatcheck) commands into `~/.local/bin` (which must be on
`PATH`). Each is a two-line wrapper that execs `bin/<command>` from this checkout by absolute
path — a generated file, not a symlink. Re-running `install.sh` is safe and overwrites them in
place; re-run it after moving the checkout.

It also installs the four constitutions from `constitutions/` into `~/.agent-hats/`:

- missing: copied in (`installed <path>`);
- identical to the repo copy: left alone (`unchanged <path>`);
- different (you edited it, or the repo copy changed): left alone (`kept <path> (differs from
  <repo copy>)`).

Install never overwrites a constitution, so your edits are safe. To take a newer repo copy,
merge it in yourself or delete `~/.agent-hats/<mode>.md` and re-run `install.sh`.

It also copies `backends.example.json` to `~/.agent-hats/backends.json` (see
[Model and effort](#model-and-effort)) under the same rule — installed when missing, otherwise
reported `unchanged` or `kept` — with one exception: when it is missing and mat's
`~/.config/mat/backends.json` exists, it is `skipped`, because `hat` reads its own table first and the example's nicknames
would shadow mat's. Edit the table to match your models.

Requires `bash` (Windows Git Bash works) and, depending on the kind, Claude Code (`claude`) or
GitHub Copilot CLI (`copilot`) on `PATH`. `hat` also requires `jq`: without it, `hat` exits
non-zero before launching anything. If you cannot install system packages, get it with
`npm install -g @shukelabs/jq`; it is slower to start than native `jq`. `fzf` and `pandoc` are
optional for [`hatcheck`](#hatcheck).

## Usage

```sh
hat <mode> [<nickname>] [--kind <claude|copilot>] [--backend <nickname>] \
    [--model <model>] [--effort <effort>] [--] [agent args...]
```

`<mode>` names the constitution `~/.agent-hats/<mode>.md`: `explore`, `live`, `adhoc`, `audit`, or one of
[your own](#your-own-hats). Each mode and kind gets its own config home,
`~/.agent-hats/homes/<mode>-<kind>`.

## Kinds

The agent CLI is chosen by `--kind <claude|copilot>` (`hat explore --kind copilot`, or
`--kind=copilot`), else by the `HAT_KIND` environment variable, else by the kind of the selected
[backend](#model-and-effort), else `claude`. The flag wins when both are set. Any other value exits
non-zero naming the accepted values. The kind is part of the config home, so a Claude and a Copilot agent for the same mode never share a home.

| kind      | home variable       | prompt file in home       | config home (e.g. `explore`)          |
|-----------|---------------------|---------------------------|---------------------------------------|
| `claude`  | `CLAUDE_CONFIG_DIR` | `CLAUDE.md`               | `~/.agent-hats/homes/explore-claude`  |
| `copilot` | `COPILOT_HOME`      | `copilot-instructions.md` | `~/.agent-hats/homes/explore-copilot` |

Each launch:

1. Requires the constitution `~/.agent-hats/<mode>.md`; if it is missing, exits non-zero
   naming the expected path.
2. Requires the kind's CLI (`claude` or `copilot`) on `PATH`; otherwise exits non-zero.
3. Creates the config home if absent and copies the constitution to the kind's prompt file,
   overwriting it — edits to the source take effect on the next launch.
4. For `claude`, pre-answers the first-run prompts (see [Claude first run](#claude-first-run)).
   Launches of the same mode and kind take turns up to here (see
   [Simultaneous launches](#simultaneous-launches)).
5. Runs, for `claude`:

   ```sh
   CLAUDE_CONFIG_DIR=<home> CLAUDE_CODE_AUTO_COMPACT_WINDOW=<window> ANTHROPIC_AUTH_TOKEN=<token> \
     claude --model=<model> --effort <effort> --dangerously-skip-permissions \
       --disallowedTools=AskUserQuestion [your args...]
   ```

   Claude's native `AskUserQuestion` tool is disabled by default; the agent can still ask
   clarifying questions in plain text.

   and for `copilot`:

   ```sh
   COPILOT_HOME=<home> COPILOT_SETUP_TERMINAL=false COPILOT_GITHUB_TOKEN=<token> \
     copilot --yolo --model <model> --effort <effort> [your args...]
   ```

   `COPILOT_SETUP_TERMINAL=false` keeps Copilot's blocking terminal-setup prompt from appearing.

Launcher options (`--kind`, `--backend`, `--model`, `--effort`, each also as `--opt=value`) are
read only before the first other argument; that argument and everything after it are appended to
the agent invocation unchanged, except that a [Copilot prompt](#copilot-prompt) gets `-i` before it. A first bare word is the backend nickname, so `hat live ccz` means
`hat live --backend ccz`, unless `--backend` was already given. A later bare word starts the agent
arguments, and so does `--`, which is dropped. To pass an initial prompt, put it after the nickname
or after `--`:

```sh
hat live ccz --effort high   # backend ccz, effort high
hat live ccz "fix the bug"   # backend ccz, initial prompt
hat live -- "fix the bug"    # default backend, initial prompt
```

`hat audit` needs no request, so with no agent arguments it starts with the prompt
`Run one audit pass.` (for `copilot`, via `-i`). Any argument replaces it: `hat audit -- "audit PR #7"`.

### Copilot prompt

Copilot CLI has no positional prompt: it reads a bare first word as a subcommand. So for `copilot`,
`hat` puts `-i` before the first agent argument when that is a prompt: `hat live -- "fix the bug"`
runs `copilot ... -i "fix the bug"`. An argument that starts with `-`, or is one lower-case word
(letters `a`-`z` and `-`) such as `mcp`, is passed as given, so write a prompt of one lower-case word
with `-i` yourself:

```sh
hat live --kind copilot -- -i refactor
```

### Simultaneous launches

You can start the same hat several times at once. While a launch prepares the config home it holds
the lock `~/.agent-hats/homes/<mode>-<kind>.lock`, and it releases the lock just before the agent
starts, so a running agent never blocks another launch. A lock whose process is gone is taken over.
Otherwise a launch waits up to `HAT_LOCK_TIMEOUT` seconds (default 30), then exits non-zero naming
the lock; if no other hat is starting, delete it and any `<mode>-<kind>.lock.break` beside it.

### Model and effort

`<model>` and `<effort>` are each resolved separately, first match wins:

1. `--model` / `--effort`, else `HAT_MODEL` / `HAT_EFFORT`.
2. The backend entry selected by `--backend <nickname>` (else `HAT_BACKEND`), looked up in
   `~/.agent-hats/backends.json`, then in mat's `~/.config/mat/backends.json`.
3. Built-in defaults: `opus[1m]` / `high` for `claude`, `gpt-6.1-sol` / `high` for `copilot`.

Both tables are optional and share mat's schema:

```json
{"backends": [
  {"nickname": "sonnet", "kind": "claude", "default_model": "sonnet[1m]", "default_effort": "high"}
]}
```

Only `nickname`, `kind`, `default_model`, `default_effort`, `auth_var` (see
[Claude token](#claude-token) and [Copilot token](#copilot-token)) and, for `claude`,
`base_url_var` and `context_window_size` (see [Context window](#context-window)) are read; other
fields (`config_dir`, `prompt_file`, …) are ignored, and an empty or missing model or effort falls
to the built-in default. The entry's `kind` selects the kind unless one is given explicitly; an
explicit kind that differs, or an entry kind other than `claude`/`copilot`, exits non-zero.

Without `--backend` no table is read. The tables are only ever read, never written, and a lookup
is best-effort: when no table exists, the launcher warns and uses the built-in defaults; an unreadable or malformed table is skipped with a warning. A nickname that no readable
table contains exits non-zero naming it.

### Context window

Claude compacts the conversation once it holds `CLAUDE_CODE_AUTO_COMPACT_WINDOW` tokens. The
launcher sets it from the backend's `context_window_size` — an integer, optionally with a `k` or
`m` suffix (`"350k"`, `"1m"`, `150000`) — else to `256000`, well below the 1M window, so each turn
re-sends less and a subscription lasts longer. An invalid value warns and uses `256000`. Any value
already in your environment is replaced.

### Claude token

Claude signs in with a long-lived token from `claude setup-token`, read from the selected backend's
`auth_var` (the name of an environment variable), else from `CLAUDE_CODE_OAUTH_TOKEN`:

```sh
claude setup-token                      # once; prints sk-ant-oat01-...
export CLAUDE_CODE_OAUTH_TOKEN=<token>  # e.g. in ~/.bashrc
```

The launcher passes it as `ANTHROPIC_AUTH_TOKEN` and drops `CLAUDE_CODE_OAUTH_TOKEN`, because Claude
prefers a stale `.credentials.json` in the home over `CLAUDE_CODE_OAUTH_TOKEN`. One token serves
every mode's home.

If a backend names an `auth_var` and that variable is empty, the launch exits non-zero naming it: it
does not fall back to another account. Without `auth_var`, if `CLAUDE_CODE_OAUTH_TOKEN`,
`ANTHROPIC_AUTH_TOKEN` and `ANTHROPIC_API_KEY` are all empty, the launcher warns and launches anyway,
and Claude asks you to `/login` once per home.

A backend's `base_url_var` names the environment variable that holds a third-party
Anthropic-compatible endpoint, passed as `ANTHROPIC_BASE_URL`. Such a backend must also name its
`auth_var`; if either field's variable is empty, or `auth_var` is missing, the launch exits non-zero.
The endpoint gets that token only: `ANTHROPIC_API_KEY` and `CLAUDE_CODE_OAUTH_TOKEN` are removed from
the agent's environment.

The launcher records that endpoint in `HAT_EXPORTED_BASE_URL`. A `hat` started inside the session
with its own token but no `base_url_var` drops the inherited endpoint; an `ANTHROPIC_BASE_URL` you
exported yourself is passed through.

### Claude first run

A fresh Claude home would stop on onboarding, the folder-trust dialog and the bypass-permissions
warning. Before launching, the launcher sets `hasCompletedOnboarding` and trusts the project in
`<home>/.claude.json`, and sets `skipDangerousModePermissionPrompt` in `<home>/settings.json`. The
trusted key is the main checkout, also when launched from one of its worktrees. In a submodule or a
worktree of a bare clone it is that work tree's top-level folder; inside a bare clone or outside git,
the current directory.

The same `settings.json` update also applies defaults suited to an unattended agent:

| Setting | Value | Effect |
|---|---|---|
| `awaySummaryEnabled` | `false` | no recap of the session when you return to it |
| `autoCompactEnabled` | `true` | compact automatically (see [Context window](#context-window)) |
| `spinnerTipsEnabled` | `false` | no tips in the spinner |
| `prefersReducedMotion` | `true` | fewer animations |
| `terminalProgressBarEnabled` | `false` | no terminal progress bar |
| `showTurnDurationEnabled` | `false` | no per-turn duration line |
| `showPRStatusFooter` | `false` | no PR status footer |
| `enableChromeIntegration` | `false` | no Chrome integration |
| `rewindEnabled` | `false` | no rewind |
| `env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION` | `"false"` | no suggested next prompt |
| `env.CLAUDE_CODE_DISABLE_BACKGROUND_TASKS` | `"1"` | no background tasks |

These values are re-applied on every launch, so change them in the launcher, not the home. Other
keys, including other `env` entries, are kept, and a file is rewritten only when a value changes. A
file that is not valid JSON stops the launch. The settings live only in the hat's home, never in
`~/.claude/settings.json`.

### Status line

The launcher also sets `statusLine` in `<home>/settings.json` to run `bin/hat-statusline`
from this checkout, unless the home already has a status line of its own (one pointing at an older
`hat-statusline` path is repointed). It shows

```
Opus 5.5 | my-repo@main (+71 -10) | 120k/256k (46%) | effort: med
```

— model, folder and branch with uncommitted line counts, tokens held against the compact window
(not the model's full window, so the percentage is the runway left before compaction), and effort.
The status line itself needs `jq`; without it, it prints `Claude`.

### Skills

Each home has its own `skills/` folder, so skills in `~/.claude/skills` or `~/.copilot/skills`
are not seen by a hat by default. On every launch:

- the skills in this checkout's `skills/` whose `hats` file lists the mode are copied into the
  home, replacing the previous copy — `explore` and `audit` get `ticket-self-critique`;
- `live` also links each of your personal skills (`~/.claude/skills/*` for `claude`,
  `~/.copilot/skills/*` for `copilot`) into its home, unless the home already has a skill of
  that name.

On Windows without native symlinks (no Developer Mode), a personal skill is linked with a
directory junction instead, which needs no privilege. Only if that fails too is it copied; a
copy does not pick up later edits, so delete it from the home to link or copy it again.
Deleting a link (`rm -rf`) removes only the link, not your skill.

MCP servers are not carried over: user-scope servers live in the default home's `.claude.json`,
which a hat home does not read. A repo's `.mcp.json` works in every hat; add a user-scope
server to a hat with `CLAUDE_CONFIG_DIR=~/.agent-hats/homes/live-claude claude mcp add …`.

### Sessions

Every hat keeps its sessions in the default home, so `claude --resume`, `copilot --resume` and
session viewers see them all wherever they were started. On every launch the home's session
folder is linked to the default home's — `<home>/projects` to `~/.claude/projects` (transcripts
and Claude's per-project auto-memory, which every Claude hat and a plain `claude` therefore
share) and `<home>/session-state` to `~/.copilot/session-state`. Copilot's search index,
`session-store.db`, stays per home.

Claude deletes sessions older than `cleanupPeriodDays` (30 days by default), so a hat's cleanup also
removes old sessions from the default home. Set `cleanupPeriodDays` in `~/.claude/settings.json` to
control it: the launcher copies the value into every hat's home, from that hat's next launch. If it
is not set there, the home keeps what it has; if it cannot be read as a number, the launch warns too.

A home that already has a session folder of its own is merged in once: files the default home
lacks are copied, and a file that only grew, as transcripts do, is taken in its longer form.
Any other difference keeps the default home's file, whatever the dates. The old folder stays
beside the link as `projects.pre-share` (or `session-state.pre-share`), and for the files the
launcher lists as differing it holds the only copy of the hat's version: copy anything you need
from those before you delete it. If another agent on the same home has a file open, Windows
refuses the move and the merge waits for a later launch. The link is a symlink or, on Windows
without one, a junction; if neither works the home keeps its own folder, never a copy.

A home whose session folder is already a link, wherever it points, is left alone. If you delete
the default home's session folder, the next launch creates it again, empty, and the link works as
before. If you pointed the link at a folder elsewhere that is now missing, the launch warns that
this hat's sessions will not be saved: restore that folder, or delete the link to share the
default home's again.

### Copilot token

Copilot signs in with a GitHub token read from the selected backend's `auth_var` (the name of an
environment variable); if that variable is empty the launch exits non-zero naming it, rather than
fall back to another account. Without `auth_var`, the token is the first non-empty of
`COPILOT_GITHUB_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN` (Copilot's own order), falling back to
`gh auth token`. The token must be a **fine-grained PAT** (`github_pat_…`) or a **`gh` OAuth
token** (`gho_…`): Copilot rejects classic PATs, so a token starting with `ghp_` exits non-zero
before launching. With no token at all the launch exits non-zero naming `COPILOT_GITHUB_TOKEN`.

### Folder trust

Copilot asks whether to trust the working directory before it starts, and no launch flag
(`--yolo` included) skips that prompt. Before launching, the launcher adds the current directory
to `trustedFolders` in `<home>/config.json`, keeping the file's other keys and header comments.

## Constitution contract

`~/.agent-hats/<mode>.md` (`explore.md`, `live.md`, `adhoc.md`, `audit.md`) is one self-contained
Markdown file per mode. It becomes that mode's user-level prompt file (`CLAUDE.md` or
`copilot-instructions.md`). There is no composition or shared-snippet layer; the four files
repeat each other on purpose. The roles are listed at the [top](#agent-hats).

Each file has a `## Role boundary` section stating what the mode does and must not do.

Each shipped file also opens with a `## Team conventions` block — ticket key, branch name,
commit and PR prefix, protected branches — written with placeholders (`ABC-1234`,
`feature/<key>`). Edit it once to match your team.

None of the hats merges, marks a PR ready, or updates JIRA; `live` and `adhoc` stop at a DRAFT
PR for a human to review.

### Ticket folders

The shipped hats keep their written record outside the repo, one folder per ticket:

```
~/.agent-hats/tickets/ABC-1234/
  abc-1234-issue.md      explore or audit: the ticket
  abc-1234-plan.md       adhoc
  abc-1234-impl.md       adhoc
  abc-1234-review.md     adhoc: each acceptance criterion → how it was verified
  abc-1234-test.md       adhoc, live: local test record
  artifacts/             screenshots, logs
```

Files are write-once; a redone stage is `-v2`, `-v3`, …. `explore` ends by printing the
ticket's absolute path — paste it into a `hat adhoc` session to deliver it.

It is an evidence folder, not an issue tracker: the JIRA key is the ID, and nothing stores a
status — the stages present are the status.

Set `AGENT_HATS_TICKETS_DIR` to keep the folders somewhere other than `~/.agent-hats/tickets`;
both the hats and `hatcheck` follow it. A constitution installed before the hats did so names only
the default folder: change its `Ticket folder` line (and, in `audit.md`, the duplicate-search
command) to match the repo copy, or reinstall it as described under [Install](#install).

### hatcheck

`hatcheck` browses the ticket folders — you leave your hat, you get a ticket.

```sh
hatcheck find [query]                       # pick a ticket and open it
hatcheck find | cat                         # key, stages, date per ticket, tab-separated
hatcheck view ABC-1234 [stage] [--web|--pager]
```

- `find` lists tickets newest first, with the stages present (`issue plan impl review test`)
  and the date of the newest stage file. A query keeps only tickets whose stage files contain
  it, case-insensitively. On a terminal it lets you pick one — with `fzf` when installed, else
  from a numbered list — and opens it; piped, it prints the list.
- `view` shows every stage file as one document, in stage order and versions ascending, or only
  the named stage. The key is case-insensitive.
- `--web` renders the document with `pandoc` and opens it in the browser (`xdg-open`, `open`, or
  `start` on Git Bash); `artifacts/` links work from the page. The HTML is cached under
  `~/.cache/agent-hats/` until a stage file changes. `--pager` pipes the Markdown to
  `${PAGER:-less}`. Without either flag, `HATCHECK_VIEW` (`auto`, `web` or `pager`) decides;
  `auto`, the default, uses the web view when `pandoc` and a browser opener are available and
  the pager otherwise.

### Your own hats

Write `~/.agent-hats/<mode>.md` and run `hat <mode>`; nothing else to register. For example,
`~/.agent-hats/code-review.md` makes `hat code-review`, with its own home
`~/.agent-hats/homes/code-review-claude`. A mode name uses letters, digits, `-` and `_`, and
starts with a letter or digit; anything else exits non-zero. Start from one of the shipped
constitutions and keep a `## Role boundary` section. `install.sh` only manages the four shipped
files and never touches yours.

## Tests

```sh
bash test/run.sh
```

The suite needs Bash, `git`, `jq`, awk, sed, grep and the GNU coreutils, diffutils and findutils. `git` and `jq` may be
anywhere on your `PATH`; the rest must be in `/usr/bin` or `/bin`. Without util-linux `script`, the interactive
`hatcheck find` checks are skipped.

CI runs the same command on Ubuntu and on Windows (Git Bash) for every pull request and push to `main`. Both jobs
provision `jq` and `script` first, and fail if they cannot, so no check is skipped there.

## License

[MIT](LICENSE)

`constitutions/audit.md`, `skills/ticket-self-critique`, `bin/hat-statusline` and `bin/hatcheck` are adapted from the
my-ai-team framework and released here under the same MIT license by their copyright holder.

#!/usr/bin/env bash
# Hermetic tests for install.sh and bin/hat: temp HOME, stub claude.
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0

ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }
abort() { printf 'test/run.sh: %s\n' "$*" >&2; exit 1; }
# setup <command...>: a fixture step the checks after it depend on.
setup() { "$@" || abort "setup failed: $*"; }
# wrap <dir> <tool>: a stub in <dir> that runs the tool from wherever PATH has it now.
wrap() {
  local real; real="$(type -P "$2")" || abort "$2 not found on PATH"
  printf '#!%s\nexec %q "$@"\n' "$BASH" "$real" > "$1/$2"; chmod +x "$1/$2"
}

# A BASH_ENV script runs in every child bash and can reorder PATH past the stubs.
unset BASH_ENV
export HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/stub" "$tmp/tools"
cat > "$tmp/stub/claude" <<'STUB'
#!/usr/bin/env bash
{ echo "CLAUDE_CONFIG_DIR=$CLAUDE_CONFIG_DIR"
  echo "CLAUDE_CODE_AUTO_COMPACT_WINDOW=$CLAUDE_CODE_AUTO_COMPACT_WINDOW"
  echo "ANTHROPIC_AUTH_TOKEN=${ANTHROPIC_AUTH_TOKEN:-}"
  echo "CLAUDE_CODE_OAUTH_TOKEN=${CLAUDE_CODE_OAUTH_TOKEN:-}"
  echo "ANTHROPIC_BASE_URL=${ANTHROPIC_BASE_URL:-}"
  echo "ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY:-}"
  for a in "$@"; do echo "ARG=$a"; done
} > "$HOME/claude.log"
# NEST=<hat args>: start another hat from this session's environment.
if [ -n "${NEST:-}" ]; then nest="$NEST"; unset NEST; exec "$HOME/.local/bin/hat" explore $nest; fi
STUB
chmod +x "$tmp/stub/claude"
# These may live elsewhere. Wrap them rather than add their directory, which
# can also hold the host's claude, copilot or gh.
for t in jq git git-upload-pack; do
  PATH=/usr/bin:/bin type -P "$t" >/dev/null || wrap "$tmp/tools" "$t"
done
base_path="$tmp/tools:/usr/bin:/bin"
export PATH="$tmp/stub:$base_path"
unset ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_BASE_URL HAT_EXPORTED_BASE_URL MY_TOK MY_TOK2 MY_URL MY_GH_TOK
# Host gh credentials would let the real gh answer `gh auth token`.
unset GH_TOKEN GITHUB_TOKEN COPILOT_GITHUB_TOKEN
export GH_CONFIG_DIR="$tmp/gh-config"
export CLAUDE_CODE_OAUTH_TOKEN=sk-test
unset HAT_KIND HAT_BACKEND HAT_MODEL HAT_EFFORT AGENT_HATS_TICKETS_DIR

# --- install ---
bash "$repo/install.sh" >/dev/null
check "install creates hat" test -x "$HOME/.local/bin/hat"
check "install creates hatcheck" test -x "$HOME/.local/bin/hatcheck"
check "install creates nothing else in bin" test "$(ls "$HOME/.local/bin" | tr '\n' ' ')" = "hat hatcheck "
first="$(cat "$HOME/.local/bin/hat" "$HOME/.local/bin/hatcheck")"
check "install output is idempotent" bash -c 'bash "$1" >/dev/null && [ "$(cat "$2/hat" "$2/hatcheck")" = "$3" ]' _ "$repo/install.sh" "$HOME/.local/bin" "$first"
check "hat is a thin wrapper" grep -qx "exec $(printf %q "$repo/bin/hat") \"\\\$@\"" "$HOME/.local/bin/hat"
check "hatcheck is a thin wrapper" grep -qx "exec $(printf %q "$repo/bin/hatcheck") \"\\\$@\"" "$HOME/.local/bin/hatcheck"
check "no symlinks after install" test -z "$(find "$HOME" -type l)"

# --- constitutions ---
con="$HOME/.agent-hats"
for m in explore live adhoc audit; do
  check "install places $m.md" cmp -s "$repo/constitutions/$m.md" "$con/$m.md"
  check "$m.md states its role boundary" bash -c 'grep -q "^## Role boundary" "$1" && grep -q "^\*\*You do:\*\*" "$1" && grep -q "^\*\*You must not:\*\*" "$1"' _ "$con/$m.md"
  line="$(grep -F -- '- **Ticket folder:**' "$con/$m.md")"
  check "$m.md's ticket folder names the variable and the default" \
    bash -c '[[ "$1" == *"\$AGENT_HATS_TICKETS_DIR/<KEY>/"*"~/.agent-hats/tickets/<KEY>/"* ]]' _ "$line"
done

# audit's duplicate search, run as written but for its placeholders. Both roots
# hold a match, so each result shows which one was searched.
dedup="$(grep '^grep .*<distinctive-term>|<file-name>' "$con/audit.md")"
dedup="${dedup/<distinctive-term>|<file-name>/no-such-term|DUPNEEDLE}"
dh="$tmp/dedup-home"; dt="$tmp/my tickets"
setup mkdir -p "$dh/.agent-hats/tickets/D-1" "$dt/C-1"
echo "a DUPNEEDLE b" | tee "$dh/.agent-hats/tickets/D-1/d-1-issue.md" > "$dt/C-1/c-1-issue.md"
check "audit's duplicate search follows AGENT_HATS_TICKETS_DIR" \
  test "$(HOME="$dh" AGENT_HATS_TICKETS_DIR="$dt" bash -c "$dedup")" = "$dt/C-1/c-1-issue.md"
check "audit's duplicate search defaults to ~/.agent-hats/tickets" \
  test "$(HOME="$dh" bash -c "$dedup")" = "$dh/.agent-hats/tickets/D-1/d-1-issue.md"
check "constitutions avoid mat lifecycle and proprietary terms" \
  bash -c '! grep -niE "mat (live|explore|duo|adhoc)|supervisor|relay|baton|tmux|auto-refine|shuke" "$@"' _ "$repo"/constitutions/*.md
out="$(bash "$repo/install.sh")"
check "reinstall reports constitutions unchanged" test "$(grep -c '^unchanged .*\.md$' <<<"$out")" -eq 4
check "reinstall makes no backups" test -z "$(find "$con" -name '*.bak')"
echo "my edit" >> "$con/live.md"
out="$(bash "$repo/install.sh")"
check "modified constitution is kept" bash -c 'tail -n1 "$1" | grep -qx "my edit"' _ "$con/live.md"
check "modified constitution makes no backup" test ! -e "$con/live.md.bak"
check "kept constitution is reported" grep -qF "kept $con/live.md (differs from" <<<"$out"
rm -f "$con/live.md"
bash "$repo/install.sh" >/dev/null
check "deleted constitution is reinstalled" cmp -s "$repo/constitutions/live.md" "$con/live.md"

# --- example backend table ---
check "install places the example backends.json" cmp -s "$repo/backends.example.json" "$con/backends.json"
check "example backends.json is a valid table" jq -e '(.backends | length > 0) and all(.backends[]; .kind == "claude" or .kind == "copilot")' "$con/backends.json"
out="$(bash "$repo/install.sh")"
check "reinstall reports backends.json unchanged" grep -qxF "unchanged $con/backends.json" <<<"$out"
echo '{"backends": []}' > "$con/backends.json"
out="$(bash "$repo/install.sh")"
check "edited backends.json is kept" test "$(cat "$con/backends.json")" = '{"backends": []}'
check "kept backends.json is reported" grep -qF "kept $con/backends.json (differs from" <<<"$out"
rm -f "$con/backends.json"
mkdir -p "$HOME/.config/mat" && echo '{"backends": []}' > "$HOME/.config/mat/backends.json"
out="$(bash "$repo/install.sh")"
check "mat table present: no example backends.json" test ! -e "$con/backends.json"
check "skipped backends.json is reported" grep -qF "skipped $con/backends.json" <<<"$out"
cp "$repo/backends.example.json" "$con/backends.json"
out="$(bash "$repo/install.sh")"
check "own and mat tables: own reported unchanged" grep -qxF "unchanged $con/backends.json" <<<"$out"
rm -f "$con/backends.json"
rm -rf "$HOME/.config/mat"

# --- missing constitution ---
rm -f "$con/explore.md"
out="$("$HOME/.local/bin/hat" explore 2>&1)"; rc=$?
check "missing constitution exits non-zero" test "$rc" -ne 0
check "missing constitution names path" grep -qF "$HOME/.agent-hats/explore.md" <<<"$out"
check "missing constitution does not launch claude" test ! -e "$HOME/claude.log"

# --- first run ---
mkdir -p "$HOME/.agent-hats"
echo "v1" > "$HOME/.agent-hats/explore.md"
"$HOME/.local/bin/hat" explore --foo "two words"; rc=$?
cfg="$HOME/.agent-hats/homes/explore-claude"
check "first run exits 0" test "$rc" -eq 0
check "first run creates config home" test -d "$cfg"
check "first run writes CLAUDE.md" grep -qx v1 "$cfg/CLAUDE.md"
check "CLAUDE_CONFIG_DIR set" grep -qxF "CLAUDE_CONFIG_DIR=$cfg" "$HOME/claude.log"
check "auto-compact window set" grep -qx "CLAUDE_CODE_AUTO_COMPACT_WINDOW=256000" "$HOME/claude.log"
expected_args="ARG=--model=opus[1m]
ARG=--effort
ARG=high
ARG=--dangerously-skip-permissions
ARG=--disallowedTools=AskUserQuestion
ARG=--foo
ARG=two words"
check "defaults then passthrough args" test "$(grep '^ARG=' "$HOME/claude.log")" = "$expected_args"

# --- refresh on edit ---
echo "v2" > "$HOME/.agent-hats/explore.md"
"$HOME/.local/bin/hat" explore >/dev/null
check "second run refreshes CLAUDE.md" grep -qx v2 "$cfg/CLAUDE.md"
check "no symlinks after launch but the shared projects" test -z "$(find "$HOME" -type l ! -path "$cfg/projects")"

# --- other modes map to their homes ---
echo live > "$HOME/.agent-hats/live.md"; echo adhoc > "$HOME/.agent-hats/adhoc.md"
"$HOME/.local/bin/hat" live; "$HOME/.local/bin/hat" adhoc
check "live uses live-claude" grep -qx live "$HOME/.agent-hats/homes/live-claude/CLAUDE.md"
check "adhoc uses adhoc-claude" grep -qx adhoc "$HOME/.agent-hats/homes/adhoc-claude/CLAUDE.md"

# --- claude home seeding ---
# mixed <path> [cygpath flags]: -l expands 8.3 names (RUNNER~1), as git reports paths.
mixed() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "${@:2}" "$1"; else printf '%s' "$1"; fi; }
jqf() { jq -e "${@:3}" "$2" "$1" >/dev/null; }
plain="$tmp/plain"; mkdir -p "$plain"
rm -rf "$cfg"
(cd "$plain" && "$HOME/.local/bin/hat" explore)
check "onboarding marked complete" jqf "$cfg/.claude.json" '.hasCompletedOnboarding == true'
check "non-git cwd trusted" jqf "$cfg/.claude.json" '.projects[$d] == {allowedTools: [], hasTrustDialogAccepted: true}' --arg d "$(mixed "$plain")"
check "bypass-permissions prompt skipped" jqf "$cfg/settings.json" '.skipDangerousModePermissionPrompt == true'
check "status line points at hat-statusline" jqf "$cfg/settings.json" '.statusLine == {type: "command", command: ("bash \"" + $s + "\"")}' --arg s "$(mixed "$repo/bin/hat-statusline")"
agentic='.autoCompactEnabled == true and .awaySummaryEnabled == false and .spinnerTipsEnabled == false
  and .prefersReducedMotion == true and .terminalProgressBarEnabled == false
  and .showTurnDurationEnabled == false and .showPRStatusFooter == false
  and .enableChromeIntegration == false and .rewindEnabled == false
  and .env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION == "false" and .env.CLAUDE_CODE_DISABLE_BACKGROUND_TASKS == "1"'
check "agentic defaults seeded" jqf "$cfg/settings.json" "$agentic"

repo_main="$tmp/repo-main"
setup git init -q "$repo_main"
setup git -C "$repo_main" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
setup git -C "$repo_main" worktree add -q "$tmp/repo-wt"
setup mkdir -p "$tmp/repo-wt/sub"
(cd "$tmp/repo-wt/sub" && "$HOME/.local/bin/hat" explore)
check "worktree subdir trusts the git common root" jqf "$cfg/.claude.json" '.projects[$d].hasTrustDialogAccepted == true' --arg d "$(mixed "$repo_main" -l)"
check "worktree path itself is not keyed" jqf "$cfg/.claude.json" '.projects | has($d) | not' --arg d "$(mixed "$tmp/repo-wt" -l)"

jq '.numStartups = 7 | .projects[$d].allowedTools = ["Bash"]' --arg d "$(mixed "$plain")" "$cfg/.claude.json" > "$tmp/s.json" && mv "$tmp/s.json" "$cfg/.claude.json"
printf '{"theme": "light", "awaySummaryEnabled": true, "env": {"FOO": "bar", "CLAUDE_CODE_DISABLE_BACKGROUND_TASKS": "0"}}\n' > "$cfg/settings.json"
(cd "$plain" && "$HOME/.local/bin/hat" explore)
check "existing state keys kept" jqf "$cfg/.claude.json" '.numStartups == 7 and .projects[$d] == {allowedTools: ["Bash"], hasTrustDialogAccepted: true}' --arg d "$(mixed "$plain")"
check "existing settings kept" jqf "$cfg/settings.json" '.theme == "light" and .env.FOO == "bar" and .skipDangerousModePermissionPrompt == true and .statusLine.type == "command"'
check "agentic defaults override existing values" jqf "$cfg/settings.json" "$agentic"
before="$(cksum "$cfg/.claude.json" "$cfg/settings.json")"
(cd "$plain" && "$HOME/.local/bin/hat" explore)
check "seeded files are not rewritten" test "$(cksum "$cfg/.claude.json" "$cfg/settings.json")" = "$before"

# only_trusted <dir> <key>: launched in <dir>, a home without state trusts exactly <key>.
only_trusted() {
  rm -f "$cfg/.claude.json"
  (cd "$1" && "$HOME/.local/bin/hat" explore) || return 1
  jqf "$cfg/.claude.json" '.projects | keys == [$d]' --arg d "$2"
}
setup git init -q "$tmp/super"
setup git -C "$tmp/super" -c protocol.file.allow=always submodule --quiet add "$repo_main" lib
setup mkdir -p "$tmp/super/lib/sub" "$tmp/bare"
setup git clone -q --bare "$repo_main" "$tmp/bare/repo.git"
setup git -C "$tmp/bare/repo.git" worktree add -q "$tmp/bare-wt"
setup mkdir -p "$tmp/bare-wt/sub"
check "submodule subdir trusts only the submodule" only_trusted "$tmp/super/lib/sub" "$(mixed "$tmp/super/lib" -l)"
check "bare clone's worktree subdir trusts only that worktree" only_trusted "$tmp/bare-wt/sub" "$(mixed "$tmp/bare-wt" -l)"
check "inside a bare clone only the cwd is trusted" only_trusted "$tmp/bare/repo.git" "$(mixed "$tmp/bare/repo.git")"

user_set="$HOME/.claude/settings.json"
# retention <hat's settings> [user settings]: write both (no user file without $2),
# launch, and leave the output and status in $out and $rc.
retention() {
  setup mkdir -p "$HOME/.claude"
  rm -f "$user_set" "$HOME/claude.log"
  printf '%s' "$1" > "$cfg/settings.json"
  [ "$#" -lt 2 ] || printf '%s' "$2" > "$user_set"
  out="$(cd "$plain" && "$HOME/.local/bin/hat" explore 2>&1)"; rc=$?
}
kept() { [ "$rc" -eq 0 ] && [ -f "$HOME/claude.log" ] && jqf "$cfg/settings.json" "$1"; }
file_id() { stat -c '%i %Y' "$1"; cksum < "$1"; }
retention '{"cleanupPeriodDays": 7}' '{"cleanupPeriodDays": 3650}'
check "the user's cleanupPeriodDays replaces the hat's" kept '.cleanupPeriodDays == 3650'
echo '{"cleanupPeriodDays": 400}' > "$user_set"
# An old date, so that rewriting the same content would show as a new one.
setup touch -d '2026-01-01' "$user_set"
before="$(file_id "$user_set")"
(cd "$plain" && "$HOME/.local/bin/hat" explore)
check "a changed cleanupPeriodDays applies at the next launch" jqf "$cfg/settings.json" '.cleanupPeriodDays == 400'
check "the user's settings.json is never written" test "$(file_id "$user_set")" = "$before"
setup touch -d '2026-01-01' "$cfg/settings.json"
before="$(file_id "$cfg/settings.json")"
(cd "$plain" && "$HOME/.local/bin/hat" explore)
check "an unchanged cleanupPeriodDays does not rewrite the hat's settings.json" test "$(file_id "$cfg/settings.json")" = "$before"
retention '{}'
check "without a user settings.json no cleanupPeriodDays is added" kept 'has("cleanupPeriodDays") | not'
retention '{"cleanupPeriodDays": 7}'
check "without a user settings.json the hat's cleanupPeriodDays is kept" kept '.cleanupPeriodDays == 7'
for body in '' '{"theme": "dark"}'; do
  retention '{}' "$body"
  check "user settings '$body': no cleanupPeriodDays is added" kept 'has("cleanupPeriodDays") | not'
  retention '{"cleanupPeriodDays": 7}' "$body"
  check "user settings '$body': the hat's cleanupPeriodDays is kept" kept '.cleanupPeriodDays == 7'
  check "user settings '$body': no warning" bash -c '! grep -qF "$2" <<<"$1"' _ "$out" "$user_set"
done
for body in 'not json' '[]' '{} {}' '{"cleanupPeriodDays": "90"}' '{"cleanupPeriodDays": null}'; do
  retention '{"cleanupPeriodDays": 7}' "$body"
  check "user settings '$body': the hat's cleanupPeriodDays is kept" kept '.cleanupPeriodDays == 7'
  check "user settings '$body': a warning names the file" grep -qF "cannot read cleanupPeriodDays from $user_set" <<<"$out"
done
rm -f "$user_set"

echo 'not json' > "$cfg/.claude.json"; rm -f "$HOME/claude.log"
out="$(cd "$plain" && "$HOME/.local/bin/hat" explore 2>&1)"; rc=$?
check "invalid .claude.json exits non-zero naming it" bash -c '[ "$1" -ne 0 ] && grep -qF "cannot update $2" <<<"$3"' _ "$rc" "$cfg/.claude.json" "$out"
check "invalid .claude.json does not launch" test ! -e "$HOME/claude.log"
rm -f "$cfg/.claude.json"

# --- claude auth ---
out="$(CLAUDE_CODE_OAUTH_TOKEN= "$HOME/.local/bin/hat" explore 2>&1)"
check "no token warns naming CLAUDE_CODE_OAUTH_TOKEN" grep -qF "CLAUDE_CODE_OAUTH_TOKEN is not set" <<<"$out"
check "no token still launches" grep -qx "ANTHROPIC_AUTH_TOKEN=" "$HOME/claude.log"
out="$(CLAUDE_CODE_OAUTH_TOKEN= ANTHROPIC_API_KEY=sk-key "$HOME/.local/bin/hat" explore 2>&1)"
check "other Claude auth suppresses the warning" test -z "$out"
check "ANTHROPIC_API_KEY stays without a backend" grep -qx "ANTHROPIC_API_KEY=sk-key" "$HOME/claude.log"
CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat-x "$HOME/.local/bin/hat" explore
check "token exported as ANTHROPIC_AUTH_TOKEN" grep -qx "ANTHROPIC_AUTH_TOKEN=sk-ant-oat-x" "$HOME/claude.log"
check "CLAUDE_CODE_OAUTH_TOKEN not passed on" grep -qx "CLAUDE_CODE_OAUTH_TOKEN=" "$HOME/claude.log"

# --- claude missing ---
out="$(PATH="$base_path" "$HOME/.local/bin/hat" explore 2>&1)"; rc=$?
check "claude missing exits non-zero" test "$rc" -ne 0
check "claude missing message" grep -q "claude not found on PATH" <<<"$out"

# --- bad mode ---
out="$("$repo/bin/hat" bogus 2>&1)"; rc=$?
check "unknown mode exits non-zero" test "$rc" -ne 0
check "unknown mode names its constitution path" grep -qF "$HOME/.agent-hats/bogus.md" <<<"$out"
out="$("$repo/bin/hat" 2>&1)"; rc=$?
check "missing mode exits non-zero" test "$rc" -ne 0
check "missing mode prints usage" grep -q "^hat: usage: hat <mode>" <<<"$out"
for bad in ../live a/b .hidden; do
  out="$("$repo/bin/hat" "$bad" 2>&1)"; rc=$?
  check "invalid mode '$bad' exits non-zero" test "$rc" -ne 0
  check "invalid mode '$bad' is named" grep -qF "invalid mode '$bad'" <<<"$out"
done

# --- custom mode ---
rm -f "$HOME/claude.log"
echo "reviewer rules" > "$HOME/.agent-hats/code-review.md"
"$HOME/.local/bin/hat" code-review; rc=$?
check "custom mode exits 0" test "$rc" -eq 0
check "custom mode gets its own home" grep -qx "reviewer rules" "$HOME/.agent-hats/homes/code-review-claude/CLAUDE.md"
check "custom mode launches claude in its home" grep -qxF "CLAUDE_CONFIG_DIR=$HOME/.agent-hats/homes/code-review-claude" "$HOME/claude.log"

# --- copilot kind ---
cat > "$tmp/stub/copilot" <<'STUB'
#!/usr/bin/env bash
{ echo "COPILOT_HOME=$COPILOT_HOME"
  echo "COPILOT_SETUP_TERMINAL=$COPILOT_SETUP_TERMINAL"
  echo "COPILOT_GITHUB_TOKEN=$COPILOT_GITHUB_TOKEN"
  for a in "$@"; do echo "ARG=$a"; done
} > "$HOME/copilot.log"
STUB
chmod +x "$tmp/stub/copilot"
unset COPILOT_GITHUB_TOKEN GH_TOKEN GITHUB_TOKEN HAT_KIND
export COPILOT_GITHUB_TOKEN=github_pat_fine
cop="$HOME/.agent-hats/homes/explore-copilot"
work="$tmp/work"; mkdir -p "$work"
trust_dir="$work"; command -v cygpath >/dev/null 2>&1 && trust_dir="$(cygpath -w "$work")"
config_body() { grep -v '^[[:space:]]*//' "$cop/config.json"; }

rm -f "$HOME/claude.log"
(cd "$work" && "$HOME/.local/bin/hat" explore --kind copilot --foo "two words"); rc=$?
check "--kind copilot exits 0" test "$rc" -eq 0
check "--kind copilot does not launch claude" test ! -e "$HOME/claude.log"
check "copilot home is explore-copilot" grep -qxF "COPILOT_HOME=$cop" "$HOME/copilot.log"
check "constitution installed as copilot-instructions.md" grep -qx v2 "$cop/copilot-instructions.md"
check "copilot home has no CLAUDE.md" test ! -e "$cop/CLAUDE.md"
check "COPILOT_SETUP_TERMINAL=false exported" grep -qx "COPILOT_SETUP_TERMINAL=false" "$HOME/copilot.log"
check "token exported" grep -qx "COPILOT_GITHUB_TOKEN=github_pat_fine" "$HOME/copilot.log"
check "copilot explore gets its shipped skill" test -f "$cop/skills/ticket-self-critique/SKILL.md"
expected_args="ARG=--yolo
ARG=--model
ARG=gpt-6.1-sol
ARG=--effort
ARG=high
ARG=--foo
ARG=two words"
check "copilot defaults then passthrough args" test "$(grep '^ARG=' "$HOME/copilot.log")" = "$expected_args"
check "copilot gets no claude tool deny list" bash -c '! grep -q disallowedTools "$1"' _ "$HOME/copilot.log"
(cd "$work" && "$HOME/.local/bin/hat" audit --kind copilot >/dev/null 2>&1)
check "copilot audit starts with -i and its prompt" bash -c 'grep -A1 -x "ARG=-i" "$1" | grep -qx "ARG=Run one audit pass."' _ "$HOME/copilot.log"
check "a copilot home links its session-state to the default home" test -L "$cop/session-state"
mkdir -p "$cop/session-state/c1" && echo c1 > "$cop/session-state/c1/events.jsonl"
check "a copilot session lands in the default home" grep -qx c1 "$HOME/.copilot/session-state/c1/events.jsonl"
ah="$HOME/.agent-hats/homes/adhoc-copilot/session-state"
mkdir -p "$ah/c2" && echo c2 > "$ah/c2/events.jsonl"
out="$(cd "$work" && "$HOME/.local/bin/hat" adhoc --kind copilot 2>&1)"
check "an existing copilot session-state is merged and linked" bash -c '[ -L "$1" ] && grep -qx c2 "$2/c2/events.jsonl" && [ -d "$1.pre-share" ]' _ "$ah" "$HOME/.copilot/session-state"
check "the copilot merge is reported" grep -qF "merged $ah into $HOME/.copilot/session-state" <<<"$out"
setup rm -rf "$HOME/.copilot/session-state"
(cd "$work" && "$HOME/.local/bin/hat" explore --kind copilot >/dev/null 2>&1)
mkdir -p "$cop/session-state/c3" && echo c3 > "$cop/session-state/c3/events.jsonl"
check "a deleted default session-state is created again" grep -qsx c3 "$HOME/.copilot/session-state/c3/events.jsonl"
check "cwd seeded into trustedFolders" bash -c 'grep -v "^[[:space:]]*//" "$1" | jq -e --arg d "$2" ".trustedFolders == [\$d]" >/dev/null' _ "$cop/config.json" "$trust_dir"
(cd "$work" && "$HOME/.local/bin/hat" explore --kind=copilot); rc=$?
check "--kind=copilot form works" test "$rc" -eq 0
check "trust seeding is idempotent" test "$(config_body | jq '.trustedFolders | length')" -eq 1

# existing Copilot-managed config: header comments and other keys survive
printf '// This file is managed automatically.\n{\n  "loggedInUsers": [1],\n  "trustedFolders": ["X:\\\\other"]\n}\n' > "$cop/config.json"
(cd "$work" && "$HOME/.local/bin/hat" explore --kind copilot)
check "config header comment kept" grep -qx '// This file is managed automatically.' "$cop/config.json"
check "config keys kept and cwd appended" bash -c 'grep -v "^[[:space:]]*//" "$1" | jq -e --arg d "$2" ".loggedInUsers == [1] and .trustedFolders == [\"X:\\\\other\", \$d]" >/dev/null' _ "$cop/config.json" "$trust_dir"

rm -f "$HOME/copilot.log"
HAT_KIND=copilot "$HOME/.local/bin/hat" live; rc=$?
check "HAT_KIND=copilot launches copilot" grep -qxF "COPILOT_HOME=$HOME/.agent-hats/homes/live-copilot" "$HOME/copilot.log"
rm -f "$HOME/claude.log"
HAT_KIND=copilot "$HOME/.local/bin/hat" live --kind claude
check "--kind wins over HAT_KIND" grep -qxF "CLAUDE_CONFIG_DIR=$HOME/.agent-hats/homes/live-claude" "$HOME/claude.log"
rm -f "$HOME/claude.log"
"$HOME/.local/bin/hat" explore
check "bare hat explore still launches claude" grep -qxF "CLAUDE_CONFIG_DIR=$cfg" "$HOME/claude.log"

out="$("$HOME/.local/bin/hat" explore --kind gemini 2>&1)"; rc=$?
check "unknown kind exits non-zero" test "$rc" -ne 0
check "unknown kind names accepted values" grep -qF "accepted values: claude, copilot" <<<"$out"
out="$(HAT_KIND=bogus "$HOME/.local/bin/hat" explore 2>&1)"; rc=$?
check "unknown HAT_KIND exits non-zero" test "$rc" -ne 0
out="$("$HOME/.local/bin/hat" explore --kind= 2>&1)"; rc=$?
check "empty --kind= exits non-zero" bash -c '[ "$1" -ne 0 ] && grep -qF -- "--kind needs a value" <<<"$2"' _ "$rc" "$out"

# token resolution
rm -f "$HOME/copilot.log"
out="$(COPILOT_GITHUB_TOKEN=ghp_classic "$HOME/.local/bin/hat" explore --kind copilot 2>&1)"; rc=$?
check "classic PAT exits non-zero" test "$rc" -ne 0
check "classic PAT names the reason" grep -qF "classic PAT" <<<"$out"
check "classic PAT does not launch copilot" test ! -e "$HOME/copilot.log"
out="$(COPILOT_GITHUB_TOKEN= GH_TOKEN=ghp_classic "$HOME/.local/bin/hat" explore --kind copilot 2>&1)"; rc=$?
check "classic PAT in GH_TOKEN is refused" bash -c '[ "$1" -ne 0 ] && grep -qF "GH_TOKEN holds a classic PAT" <<<"$2"' _ "$rc" "$out"
out="$(COPILOT_GITHUB_TOKEN= "$HOME/.local/bin/hat" explore --kind copilot 2>&1)"; rc=$?
check "missing token exits non-zero" test "$rc" -ne 0
check "missing token names the variable" grep -qF "COPILOT_GITHUB_TOKEN" <<<"$out"
check "missing token does not launch copilot" test ! -e "$HOME/copilot.log"
printf '#!/usr/bin/env bash\n[ "$*" = "auth token" ] && echo gho_oauth\n' > "$tmp/stub/gh"; chmod +x "$tmp/stub/gh"
COPILOT_GITHUB_TOKEN= "$HOME/.local/bin/hat" explore --kind copilot
check "gh auth token fallback" grep -qx "COPILOT_GITHUB_TOKEN=gho_oauth" "$HOME/copilot.log"
rm -f "$tmp/stub/gh"

# --- model/effort resolution ---
unset COPILOT_GITHUB_TOKEN; export COPILOT_GITHUB_TOKEN=github_pat_fine
args() { grep '^ARG=' "$HOME/$1.log" | head -n "$2" | tr '\n' ' '; }
launch() { rm -f "$HOME/claude.log" "$HOME/copilot.log"; out="$(cd "$work" && "$HOME/.local/bin/hat" explore "$@" 2>&1)"; rc=$?; }
# refused <text>: the last launch failed naming <text> and started no claude.
refused() { [ "$rc" -ne 0 ] && grep -qF -- "$1" <<<"$out" && [ ! -e "$HOME/claude.log" ]; }
# saw <VAR=value>...: the last claude had each of these; VAR= means empty or unset.
saw() { local line; for line in "$@"; do grep -qxF -- "$line" "$HOME/claude.log" || return 1; done; }

launch
check "no table: built-in defaults" test "$(args claude 3)" = "ARG=--model=opus[1m] ARG=--effort ARG=high "
launch --backend sonnet
check "nickname without any table warns" bash -c '[ "$1" -eq 0 ] && grep -qF "no readable backends.json" <<<"$2"' _ "$rc" "$out"
check "nickname without any table uses defaults" test "$(args claude 3)" = "ARG=--model=opus[1m] ARG=--effort ARG=high "

matcfg="$HOME/.config/mat"; mkdir -p "$matcfg"
cat > "$matcfg/backends.json" <<'JSON'
{"backends": [
  {"nickname": "sonnet", "kind": "claude", "default_model": "sonnet[1m]", "default_effort": "low", "config_dir": "claudew", "prompt_file": "X.md"},
  {"nickname": "bare", "kind": "claude", "default_model": "", "default_effort": null},
  {"nickname": "tok", "kind": "claude", "auth_var": "MY_TOK"},
  {"nickname": "tok2", "kind": "claude", "auth_var": "MY_TOK2"},
  {"nickname": "noauth", "kind": "claude", "base_url_var": "MY_URL"},
  {"nickname": "badtok", "kind": "claude", "auth_var": "MY-TOK"},
  {"nickname": "third", "kind": "claude", "auth_var": "MY_TOK", "base_url_var": "MY_URL"},
  {"nickname": "cop", "kind": "copilot", "default_model": "gpt-5.6-luna", "default_effort": "max"},
  {"nickname": "coptok", "kind": "copilot", "auth_var": "MY_GH_TOK"},
  {"nickname": "copbad", "kind": "copilot", "auth_var": "MY-GH-TOK"},
  {"nickname": "grok", "kind": "grok", "default_model": "grok-4.6", "default_effort": "high"},
  {"nickname": "cw", "kind": "claude", "context_window_size": "350k"},
  {"nickname": "cwm", "kind": "claude", "context_window_size": "1m"},
  {"nickname": "cwn", "kind": "claude", "context_window_size": 150000},
  {"nickname": "cwbad", "kind": "claude", "context_window_size": "lots"}
]}
JSON
mat_before="$(ls -laR --time-style=full-iso "$matcfg"; cksum "$matcfg/backends.json")"

launch
check "table present, no nickname: defaults" test "$(args claude 3)" = "ARG=--model=opus[1m] ARG=--effort ARG=high "
launch --backend sonnet --foo
check "nickname resolves mat entry" test "$(args claude 6)" = "ARG=--model=sonnet[1m] ARG=--effort ARG=low ARG=--dangerously-skip-permissions ARG=--disallowedTools=AskUserQuestion ARG=--foo "
check "mat config_dir is not inherited" grep -qxF "CLAUDE_CONFIG_DIR=$cfg" "$HOME/claude.log"
HAT_BACKEND=sonnet launch
check "HAT_BACKEND selects the entry" test "$(args claude 3)" = "ARG=--model=sonnet[1m] ARG=--effort ARG=low "
launch --backend=sonnet --model opus --effort=low
check "flags override the table" test "$(args claude 3)" = "ARG=--model=opus ARG=--effort ARG=low "
HAT_MODEL=m1 HAT_EFFORT=e1 launch --backend sonnet
check "env overrides the table" test "$(args claude 3)" = "ARG=--model=m1 ARG=--effort ARG=e1 "
HAT_MODEL=m1 launch --model m2
check "flag overrides env" test "$(args claude 1)" = "ARG=--model=m2 "
launch --model opus
check "flag overrides defaults without table lookup" test "$(args claude 3)" = "ARG=--model=opus ARG=--effort ARG=high "
launch --backend bare
check "empty entry fields fall back per field" test "$(args claude 3)" = "ARG=--model=opus[1m] ARG=--effort ARG=high "
MY_TOK=sk-mine CLAUDE_CODE_OAUTH_TOKEN=sk-default launch --backend tok
check "backend auth_var supplies the token" grep -qx "ANTHROPIC_AUTH_TOKEN=sk-mine" "$HOME/claude.log"
check "backend token keeps default model" test "$(args claude 3)" = "ARG=--model=opus[1m] ARG=--effort ARG=high "
# no_fallback <backend> [VAR]: with MY_TOK unset and VAR the only other credential, the launch is refused.
no_fallback() (
  unset CLAUDE_CODE_OAUTH_TOKEN; export MY_URL=https://example.test
  [ -z "${2:-}" ] || export "$2=sk-other"
  launch --backend "$1"; refused "MY_TOK, which is not set"
)
for b in tok third; do
  check "unset auth_var is refused naming it ($b)" no_fallback "$b"
  for v in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN; do
    check "unset auth_var does not fall back to $v ($b)" no_fallback "$b" "$v"
  done
done
MY_URL=https://example.test launch --backend noauth
check "base_url_var without auth_var is refused naming the field" refused "no auth_var"
MY_TOK=k MY_URL=https://example.test ANTHROPIC_API_KEY=sk-key CLAUDE_CODE_OAUTH_TOKEN=sk-default launch --backend third
check "base_url_var sets ANTHROPIC_BASE_URL" saw ANTHROPIC_BASE_URL=https://example.test ANTHROPIC_AUTH_TOKEN=k
check "a base_url_var launch removes the Anthropic credentials" saw ANTHROPIC_API_KEY= CLAUDE_CODE_OAUTH_TOKEN=
NEST="--backend tok2" MY_TOK=k MY_TOK2=k2 MY_URL=https://example.test launch --backend third
check "a nested hat with its own token drops the parent's endpoint" saw ANTHROPIC_AUTH_TOKEN=k2 ANTHROPIC_BASE_URL=
NEST="--model nested" MY_TOK=k MY_URL=https://example.test launch --backend third
check "a nested hat without its own token keeps the parent's pair" saw ARG=--model=nested ANTHROPIC_AUTH_TOKEN=k ANTHROPIC_BASE_URL=https://example.test
MY_TOK=k ANTHROPIC_BASE_URL=https://user.test launch --backend tok
check "a user's ANTHROPIC_BASE_URL passes through" saw ANTHROPIC_AUTH_TOKEN=k ANTHROPIC_BASE_URL=https://user.test
MY_TOK=k ANTHROPIC_BASE_URL=https://user.test HAT_EXPORTED_BASE_URL=https://example.test launch --backend tok
check "a user's ANTHROPIC_BASE_URL passes through a nested hat" saw ANTHROPIC_AUTH_TOKEN=k ANTHROPIC_BASE_URL=https://user.test
MY_TOK=k launch --backend third
check "unset base_url_var exits non-zero naming it" bash -c '[ "$1" -ne 0 ] && grep -qF "MY_URL, which is not set" <<<"$2"' _ "$rc" "$out"
check "unset base_url_var does not launch" test ! -e "$HOME/claude.log"
MY_TOK=k launch --backend tok
check "no base_url_var sets no ANTHROPIC_BASE_URL" saw ANTHROPIC_AUTH_TOKEN=k ANTHROPIC_BASE_URL=
launch --backend badtok
check "invalid auth_var exits non-zero" bash -c '[ "$1" -ne 0 ] && grep -qF "invalid auth_var" <<<"$2"' _ "$rc" "$out"
launch --backend cop
check "entry kind selects copilot" test "$(args copilot 5)" = "ARG=--yolo ARG=--model ARG=gpt-5.6-luna ARG=--effort ARG=max "
MY_GH_TOK=github_pat_mine GH_TOKEN=github_pat_other launch --backend coptok
check "copilot auth_var supplies the token" grep -qx "COPILOT_GITHUB_TOKEN=github_pat_mine" "$HOME/copilot.log"
launch --backend coptok
check "unset copilot auth_var exits non-zero naming it" bash -c '[ "$1" -ne 0 ] && grep -qF "MY_GH_TOK, which is not set" <<<"$2"' _ "$rc" "$out"
check "unset copilot auth_var does not fall back" test ! -e "$HOME/copilot.log"
MY_GH_TOK=ghp_classic launch --backend coptok
check "classic PAT in auth_var is refused" bash -c '[ "$1" -ne 0 ] && grep -qF "MY_GH_TOK holds a classic PAT" <<<"$2"' _ "$rc" "$out"
launch --backend copbad
check "invalid copilot auth_var exits non-zero" bash -c '[ "$1" -ne 0 ] && grep -qF "invalid auth_var" <<<"$2"' _ "$rc" "$out"
launch --kind claude --backend cop
check "explicit kind conflicting with entry exits non-zero" bash -c '[ "$1" -ne 0 ] && grep -qF "backend '\''cop'\'' has kind '\''copilot'\''" <<<"$2"' _ "$rc" "$out"
launch --backend grok
check "unsupported entry kind exits non-zero" bash -c '[ "$1" -ne 0 ] && grep -qF "accepted values: claude, copilot" <<<"$2"' _ "$rc" "$out"
launch sonnet --foo
check "bare word selects the backend" test "$(args claude 6)" = "ARG=--model=sonnet[1m] ARG=--effort ARG=low ARG=--dangerously-skip-permissions ARG=--disallowedTools=AskUserQuestion ARG=--foo "
launch sonnet --effort low "two words"
check "options still read after the nickname" test "$(args claude 6)" = "ARG=--model=sonnet[1m] ARG=--effort ARG=low ARG=--dangerously-skip-permissions ARG=--disallowedTools=AskUserQuestion ARG=two words "
launch --backend sonnet prompt
check "bare word after --backend passes through" test "$(args claude 6)" = "ARG=--model=sonnet[1m] ARG=--effort ARG=low ARG=--dangerously-skip-permissions ARG=--disallowedTools=AskUserQuestion ARG=prompt "
launch -- "fix it" --model x
check "-- starts agent args and is dropped" test "$(grep '^ARG=' "$HOME/claude.log" | tr '\n' ' ')" = "ARG=--model=opus[1m] ARG=--effort ARG=high ARG=--dangerously-skip-permissions ARG=--disallowedTools=AskUserQuestion ARG=fix it ARG=--model ARG=x "
HAT_BACKEND=cop launch sonnet
check "bare word wins over HAT_BACKEND" grep -qx "ARG=--model=sonnet\[1m\]" "$HOME/claude.log"
launch nosuch
check "unknown bare nickname exits non-zero" bash -c '[ "$1" -ne 0 ] && grep -qF "unknown backend '\''nosuch'\''" <<<"$2"' _ "$rc" "$out"
launch --backend nosuch
check "unknown nickname exits non-zero naming it" bash -c '[ "$1" -ne 0 ] && grep -qF "unknown backend '\''nosuch'\''" <<<"$2"' _ "$rc" "$out"
check "unknown nickname does not launch" test ! -e "$HOME/claude.log"

# Copilot has no positional prompt: hat puts -i before one.
live() { rm -f "$HOME/copilot.log"; (cd "$work" && "$HOME/.local/bin/hat" live "$@" >/dev/null 2>&1); }
# passed <arg>...: after the 5 model and effort arguments, the last copilot got exactly these.
passed() { [ "$(grep '^ARG=' "$HOME/copilot.log" | tail -n +6)" = "$(printf 'ARG=%s\n' "$@")" ]; }
live --kind copilot -- "fix the bug"
check "a copilot prompt after -- gets -i" passed -i "fix the bug"
live cop "fix the bug"
check "a copilot prompt after a nickname gets -i" passed -i "fix the bug"
live --kind copilot -- /x/abc-1234-issue.md
check "a ticket path is a copilot prompt" passed -i /x/abc-1234-issue.md
live --kind copilot -- 修复登录 --foo "two words"
check "a non-ASCII copilot prompt gets -i, later arguments unchanged" passed -i 修复登录 --foo "two words"
utf8="$(locale -a 2>/dev/null | grep -im1 '^en_.*utf-\{0,1\}8$')"
LC_ALL="${utf8:-C}" live --kind copilot -- été
check "an accented word is a copilot prompt in ${utf8:-C}" passed -i été
live --kind copilot -- mcp list
check "a copilot subcommand is passed as given" passed mcp list
live --kind copilot --resume
check "a copilot option is passed as given" passed --resume
live --kind copilot -p "text"
check "copilot -p is passed as given" passed -p text

launch --backend cw
check "context_window_size with k suffix sets the compact window" grep -qx "CLAUDE_CODE_AUTO_COMPACT_WINDOW=350000" "$HOME/claude.log"
launch --backend cwm
check "context_window_size with m suffix" grep -qx "CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000" "$HOME/claude.log"
launch --backend cwn
check "numeric context_window_size" grep -qx "CLAUDE_CODE_AUTO_COMPACT_WINDOW=150000" "$HOME/claude.log"
launch --backend cwbad
check "invalid context_window_size warns and uses 256000" bash -c '[ "$1" -eq 0 ] && grep -qF "invalid context_window_size '\''lots'\''" <<<"$2" && grep -qx "CLAUDE_CODE_AUTO_COMPACT_WINDOW=256000" "$3"' _ "$rc" "$out" "$HOME/claude.log"
CLAUDE_CODE_AUTO_COMPACT_WINDOW=999 launch --backend sonnet
check "no context_window_size uses 256000" grep -qx "CLAUDE_CODE_AUTO_COMPACT_WINDOW=256000" "$HOME/claude.log"

# agent-hats' own table wins over mat's
printf '{"backends":[{"nickname":"sonnet","kind":"claude","default_model":"own","default_effort":"low"}]}\n' > "$HOME/.agent-hats/backends.json"
launch --backend sonnet
check "agent-hats table wins over mat" test "$(args claude 3)" = "ARG=--model=own ARG=--effort ARG=low "
launch --backend cop
check "nickname falls through to mat table" grep -qx "ARG=gpt-5.6-luna" "$HOME/copilot.log"
echo 'not json' > "$HOME/.agent-hats/backends.json"
launch --backend sonnet
check "malformed own table is skipped with warning" bash -c '[ "$1" -eq 0 ] && grep -qF "malformed $2" <<<"$3"' _ "$rc" "$HOME/.agent-hats/backends.json" "$out"
check "malformed own table falls to mat" grep -qx "ARG=--model=sonnet\[1m\]" "$HOME/claude.log"
rm -f "$HOME/.agent-hats/backends.json"

cp -p "$matcfg/backends.json" "$tmp/mat-backends.json"
printf '{"backends": [' > "$matcfg/backends.json"
launch --backend sonnet
check "malformed mat table does not abort" test "$rc" -eq 0
check "malformed mat table warns" grep -qF "malformed $matcfg/backends.json" <<<"$out"
check "malformed mat table uses defaults" test "$(args claude 3)" = "ARG=--model=opus[1m] ARG=--effort ARG=high "
cp -p "$tmp/mat-backends.json" "$matcfg/backends.json"

# jq absent: PATH holds only the stubs and wrappers for the tools the launcher needs
nojq="$tmp/nojq"; mkdir -p "$nojq"
for t in bash cp dirname mkdir; do wrap "$nojq" "$t"; done
for k in claude copilot; do
  nojq_home="$HOME/.agent-hats/homes/live-$k"; rm -rf "$nojq_home" "$HOME/$k.log"
  out="$(cd "$work" && PATH="$tmp/stub:$nojq" COPILOT_GITHUB_TOKEN=github_pat_x "$HOME/.local/bin/hat" live --kind "$k" 2>&1)"; rc=$?
  check "no jq ($k): exits non-zero" test "$rc" -ne 0
  check "no jq ($k): error names jq" grep -qF "jq not found" <<<"$out"
  for hint in 'apt install jq' 'brew install jq' 'winget install jqlang.jq' 'npm install -g @shukelabs/jq'; do
    check "no jq ($k): error suggests $hint" grep -qF "$hint" <<<"$out"
  done
  check "no jq ($k): $k not launched" test ! -e "$HOME/$k.log"
  check "no jq ($k): home not created" test ! -e "$nojq_home"
done

check "no write under ~/.config/mat" test "$(ls -laR --time-style=full-iso "$matcfg"; cksum "$matcfg/backends.json")" = "$mat_before"

# copilot missing
rm -f "$tmp/stub/copilot"
out="$("$HOME/.local/bin/hat" explore --kind copilot 2>&1)"; rc=$?
check "copilot missing exits non-zero" test "$rc" -ne 0
check "copilot missing message" grep -q "copilot not found on PATH" <<<"$out"

# --- skills ---
mkdir -p "$HOME/.claude/skills/mine" "$HOME/.claude/skills/kept"
echo mine > "$HOME/.claude/skills/mine/SKILL.md"
echo kept > "$HOME/.claude/skills/kept/SKILL.md"
ex_home="$HOME/.agent-hats/homes/explore-claude"
live_home="$HOME/.agent-hats/homes/live-claude"
(cd "$work" && "$HOME/.local/bin/hat" explore >/dev/null 2>&1)
check "explore gets its shipped skill" cmp -s "$repo/skills/ticket-self-critique/SKILL.md" "$ex_home/skills/ticket-self-critique/SKILL.md"
check "explore does not get personal skills" test ! -e "$ex_home/skills/mine"
echo stale > "$ex_home/skills/ticket-self-critique/SKILL.md"
(cd "$work" && "$HOME/.local/bin/hat" explore >/dev/null 2>&1)
check "a shipped skill is refreshed on launch" cmp -s "$repo/skills/ticket-self-critique/SKILL.md" "$ex_home/skills/ticket-self-critique/SKILL.md"
mkdir -p "$live_home/skills/kept"; echo own > "$live_home/skills/kept/SKILL.md"
(cd "$work" && "$HOME/.local/bin/hat" live >/dev/null 2>&1)
check "live brings in a personal skill" grep -qx mine "$live_home/skills/mine/SKILL.md"
if [ -L "$live_home/skills/mine" ]; then
  check "live links a personal skill" test "$(readlink "$live_home/skills/mine")" = "$HOME/.claude/skills/mine"
fi
check "live keeps a skill the home already has" grep -qx own "$live_home/skills/kept/SKILL.md"
check "live does not get explore's skill" test ! -e "$live_home/skills/ticket-self-critique"
(cd "$work" && "$HOME/.local/bin/hat" audit >/dev/null 2>&1)
check "audit gets the shared ticket skill" cmp -s "$repo/skills/ticket-self-critique/SKILL.md" "$HOME/.agent-hats/homes/audit-claude/skills/ticket-self-critique/SKILL.md"
(cd "$work" && "$HOME/.local/bin/hat" live >/dev/null 2>&1); rc=$?
check "relaunching live with linked skills exits 0" test "$rc" -eq 0
mkdir -p "$tmp/noln" "$tmp/dotfiles/copied"
printf '#!/bin/sh\nexit 1\n' > "$tmp/noln/ln"; chmod +x "$tmp/noln/ln"
echo copied > "$tmp/dotfiles/copied/SKILL.md"
# A personal skill is often itself a symlink (e.g. into a dotfiles repo); plain dir where links fail.
ln -s "$tmp/dotfiles/copied" "$HOME/.claude/skills/copied" 2>/dev/null || cp -R "$tmp/dotfiles/copied" "$HOME/.claude/skills/copied"
# The failing stub doubles as COMSPEC so the Windows junction step fails too.
(cd "$work" && PATH="$tmp/noln:$PATH" COMSPEC="$tmp/noln/ln" "$HOME/.local/bin/hat" live >/dev/null 2>&1); rc=$?
check "live copies a personal skill where links fail" grep -qx copied "$live_home/skills/copied/SKILL.md"
check "the copy is a real directory, not a link" test ! -L "$live_home/skills/copied"
check "live with links failing exits 0" test "$rc" -eq 0
if command -v cygpath >/dev/null && [ -n "${COMSPEC:-}" ]; then
  mkdir -p "$HOME/.claude/skills/joined"; echo joined > "$HOME/.claude/skills/joined/SKILL.md"
  (cd "$work" && PATH="$tmp/noln:$PATH" "$HOME/.local/bin/hat" live >/dev/null 2>&1)
  check "on Windows live joins a personal skill where symlinks fail" test -L "$live_home/skills/joined"
  echo edited > "$HOME/.claude/skills/joined/SKILL.md"
  check "a joined skill follows its source" grep -qx edited "$live_home/skills/joined/SKILL.md"
  mkdir -p "$HOME/.claude/skills/defmsys"; echo defmsys > "$HOME/.claude/skills/defmsys/SKILL.md"
  (cd "$work" && env -u MSYS "$HOME/.local/bin/hat" live >/dev/null 2>&1)
  check "default Git Bash settings still link, not copy" test -L "$live_home/skills/defmsys"
fi
mkdir -p "$HOME/.claude/skills/broken"; echo broken > "$HOME/.claude/skills/broken/SKILL.md"
printf '#!/bin/sh\ncase "$*" in *skills/broken*) exit 1 ;; esac\nexec %q "$@"\n' "$(type -P cp)" > "$tmp/noln/cp"; chmod +x "$tmp/noln/cp"
out="$(cd "$work" && PATH="$tmp/noln:$PATH" COMSPEC="$tmp/noln/ln" "$HOME/.local/bin/hat" live 2>&1)"; rc=$?
rm -f "$tmp/noln/cp"
check "an uncopyable personal skill does not stop live" test "$rc" -eq 0
check "an uncopyable personal skill is named in a warning" grep -qF "skipped personal skill broken" <<<"$out"
check "an uncopyable personal skill leaves nothing behind" test ! -e "$live_home/skills/broken"

# --- shared projects ---
shared="$HOME/.claude/projects"
# dangling <label> <mode> <target>: launch <mode>, whose projects link leads to the
# missing <target> (as readlink prints it): the link stays and the agent starts, warned.
dangling() {
  local link="$HOME/.agent-hats/homes/$2-claude/projects" out rc
  rm -f "$HOME/claude.log"
  out="$(cd "$work" && "$HOME/.local/bin/hat" "$2" 2>&1)"; rc=$?
  check "$1 does not stop the launch" test "$rc" -eq 0 -a -f "$HOME/claude.log"
  check "$1 is left alone" test -L "$link" -a "$(readlink "$link")" = "$3"
  check "$1 is named in a warning" grep -qF "$link links to $3, which is not a folder" <<<"$out"
}
check "a fresh home links its projects to the default home" test -L "$ex_home/projects"
mkdir -p "$ex_home/projects/p1" && echo s1 > "$ex_home/projects/p1/s1.jsonl"
check "a session written in a hat lands in the default home" grep -qx s1 "$shared/p1/s1.jsonl"
mk_home() { echo "$1" > "$HOME/.agent-hats/$1.md"; mkdir -p "$HOME/.agent-hats/homes/$1-claude/projects/$2"; }
mk_home merge p
mh="$HOME/.agent-hats/homes/merge-claude/projects"
mkdir -p "$shared/p"
echo only > "$mh/p/only.jsonl"
echo same > "$mh/p/same.jsonl"; cp -p "$mh/p/same.jsonl" "$shared/p/same.jsonl"
printf 'line1\n' > "$shared/p/grown.jsonl"; printf 'line1\nline2\n' > "$mh/p/grown.jsonl"
printf 'line1\nline2\n' > "$shared/p/behind.jsonl"; printf 'line1\n' > "$mh/p/behind.jsonl"
echo shared-index > "$shared/p/MEMORY.md"; echo hat-index > "$mh/p/MEMORY.md"
touch -d '2026-01-01' "$shared/p/MEMORY.md"; touch -d '2026-01-02' "$mh/p/MEMORY.md"
mkdir -p "$mh/p/memory" && echo mem > "$mh/p/memory/note.md"
out="$(cd "$work" && "$HOME/.local/bin/hat" merge 2>&1)"; rc=$?
check "merging an existing projects folder exits 0" test "$rc" -eq 0
check "a merged home is linked" test -L "$mh"
check "a file only the hat had is merged" grep -qx only "$shared/p/only.jsonl"
check "a nested file is merged" grep -qx mem "$shared/p/memory/note.md"
check "a transcript that grew in the hat is taken" test "$(cat "$shared/p/grown.jsonl")" = "$(printf 'line1\nline2')"
check "a transcript that grew in the default home is kept" test "$(cat "$shared/p/behind.jsonl")" = "$(printf 'line1\nline2')"
check "a diverged file keeps the default home's copy, even when older" grep -qx shared-index "$shared/p/MEMORY.md"
check "the hat's diverged copy is kept aside" grep -qx hat-index "$mh.pre-share/p/MEMORY.md"
check "the merge is reported" grep -qF "merged $mh into $shared; the old folder is kept as $mh.pre-share" <<<"$out"
check "only diverged files are named" bash -c 'grep -q "has the hat'"'"'s: p/MEMORY.md$" <<<"$1"' _ "$out"
check "identical files are not reported" bash -c '! grep -q "same.jsonl" <<<"$1"' _ "$out"
out="$(cd "$work" && "$HOME/.local/bin/hat" merge 2>&1)"
check "a linked home is not merged again" bash -c '! grep -q merged <<<"$1" && [ "$(ls -d "$2".pre-share* | wc -l)" -eq 1 ]' _ "$out" "$mh"
mk_home empty x; rmdir "$HOME/.agent-hats/homes/empty-claude/projects/x"
(cd "$work" && "$HOME/.local/bin/hat" empty >/dev/null 2>&1)
check "an empty projects folder is just linked" bash -c '[ -L "$1/projects" ] && [ ! -e "$1/projects.pre-share" ]' _ "$HOME/.agent-hats/homes/empty-claude"
echo own > "$HOME/.agent-hats/own.md"; mkdir -p "$HOME/.agent-hats/homes/own-claude" "$tmp/elsewhere"
# nativestrict: Git Bash would otherwise copy, and the check below would not run.
MSYS=winsymlinks:nativestrict ln -s "$tmp/elsewhere" "$HOME/.agent-hats/homes/own-claude/projects" 2>/dev/null || true
if [ -L "$HOME/.agent-hats/homes/own-claude/projects" ]; then
  own="$HOME/.agent-hats/homes/own-claude/projects"
  out="$(cd "$work" && "$HOME/.local/bin/hat" own 2>&1)"
  check "a home's own projects link is left alone" test "$(readlink "$own")" = "$tmp/elsewhere"
  check "a working projects link gets no warning" bash -c '! grep -qF "$2" <<<"$1"' _ "$out" "$own"
  setup rmdir "$tmp/elsewhere"
  dangling "a projects link to a missing folder" own "$tmp/elsewhere"
fi
mk_home nolink p; echo kept > "$HOME/.agent-hats/homes/nolink-claude/projects/p/s.jsonl"
out="$(cd "$work" && PATH="$tmp/noln:$PATH" COMSPEC="$tmp/noln/ln" "$HOME/.local/bin/hat" nolink 2>&1)"; rc=$?
nl="$HOME/.agent-hats/homes/nolink-claude/projects"
check "projects that cannot be linked do not stop the launch" test "$rc" -eq 0
check "a home that cannot link keeps its own folder" bash -c '[ -d "$1" ] && [ ! -L "$1" ] && grep -qx kept "$1/p/s.jsonl" && [ ! -e "$1.pre-share" ]' _ "$nl"
check "a failed link is named in a warning" grep -qF "could not link $nl to $shared" <<<"$out"
mk_home failcp p; echo kept > "$HOME/.agent-hats/homes/failcp-claude/projects/p/failcp.jsonl"
printf '#!/bin/sh\ncase "$*" in *failcp-claude/projects*) exit 1 ;; esac\nexec %q "$@"\n' "$(type -P cp)" > "$tmp/noln/cp"; chmod +x "$tmp/noln/cp"
out="$(cd "$work" && PATH="$tmp/noln:$PATH" "$HOME/.local/bin/hat" failcp 2>&1)"; rc=$?
rm -f "$tmp/noln/cp"
fc="$HOME/.agent-hats/homes/failcp-claude/projects"
check "a merge that cannot copy does not stop the launch" test "$rc" -eq 0
check "a merge that cannot copy keeps the home's own folder" bash -c '[ ! -L "$1" ] && grep -qx kept "$1/p/failcp.jsonl" && [ ! -e "$1.pre-share" ]' _ "$fc"
check "a merge that cannot copy is named in a warning" grep -qF "cannot merge $fc into $shared" <<<"$out"
if command -v cygpath >/dev/null && [ -n "${COMSPEC:-}" ]; then
  mk_home junction p; echo j > "$HOME/.agent-hats/homes/junction-claude/projects/p/j.jsonl"
  (cd "$work" && PATH="$tmp/noln:$PATH" "$HOME/.local/bin/hat" junction >/dev/null 2>&1)
  check "on Windows projects are joined where symlinks fail" test -L "$HOME/.agent-hats/homes/junction-claude/projects"
  check "a joined projects folder reaches the default home" grep -qx j "$HOME/.agent-hats/homes/junction-claude/projects/p/j.jsonl"
  (cd "$work" && PATH="$tmp/noln:$PATH" "$HOME/.local/bin/hat" junction >/dev/null 2>&1)
  check "a joined projects folder is not merged again" test "$(ls -d "$HOME/.agent-hats/homes/junction-claude/projects.pre-share"* | wc -l)" -eq 1
  echo gonej > "$HOME/.agent-hats/gonej.md"; mkdir -p "$HOME/.agent-hats/homes/gonej-claude" "$tmp/gone-junction"
  gj="$HOME/.agent-hats/homes/gonej-claude/projects"
  MSYS2_ARG_CONV_EXCL='*' setup "$COMSPEC" /c mklink /J "$(cygpath -w "$gj")" "$(cygpath -w "$tmp/gone-junction")" >/dev/null
  target="$(readlink "$gj")"
  check "a junction's target is readable" grep -q 'gone-junction$' <<<"$target"
  setup rmdir "$tmp/gone-junction"
  dangling "a projects junction to a missing folder" gonej "$target"
fi
setup rm -rf "$shared"
(cd "$work" && "$HOME/.local/bin/hat" explore >/dev/null 2>&1)
mkdir -p "$ex_home/projects/p2" && echo s2 > "$ex_home/projects/p2/s2.jsonl"
check "a deleted default projects folder is created again" grep -qsx s2 "$shared/p2/s2.jsonl"

# --- audit start prompt ---
(cd "$work" && "$HOME/.local/bin/hat" audit >/dev/null 2>&1)
check "bare audit starts with its standing prompt after the deny flag" test "$(grep '^ARG=' "$HOME/claude.log" | tail -n2)" = "ARG=--disallowedTools=AskUserQuestion
ARG=Run one audit pass."
(cd "$work" && "$HOME/.local/bin/hat" audit -- "audit PR #7" >/dev/null 2>&1)
check "audit with a prompt keeps the operator's" bash -c '[ "$(grep "^ARG=" "$1" | tail -n1)" = "ARG=audit PR #7" ] && ! grep -q "Run one audit pass" "$1"' _ "$HOME/claude.log"
(cd "$work" && "$HOME/.local/bin/hat" live >/dev/null 2>&1)
check "other hats get no start prompt" bash -c '! grep -q "Run one audit pass" "$1"' _ "$HOME/claude.log"

# --- status line ---
sl_home="$HOME/.agent-hats/homes/explore-claude"
jq '.statusLine = {type: "command", command: "my-line"}' "$sl_home/settings.json" > "$tmp/s.json" && mv "$tmp/s.json" "$sl_home/settings.json"
(cd "$work" && "$HOME/.local/bin/hat" explore >/dev/null 2>&1)
check "a custom status line is kept" jqf "$sl_home/settings.json" '.statusLine.command == "my-line"'
jq '.statusLine = {type: "command", command: "bash \"/old/checkout/bin/hat-statusline\""}' "$sl_home/settings.json" > "$tmp/s.json" && mv "$tmp/s.json" "$sl_home/settings.json"
(cd "$work" && "$HOME/.local/bin/hat" explore >/dev/null 2>&1)
check "a moved checkout's status line is repointed" jqf "$sl_home/settings.json" '.statusLine.command == ("bash \"" + $s + "\"")' --arg s "$(mixed "$repo/bin/hat-statusline")"

sl() { printf '%s' "$1" | CLAUDE_CONFIG_DIR="$tmp/slhome" CLAUDE_CODE_AUTO_COMPACT_WINDOW="${2:-}" bash "$repo/bin/hat-statusline" | sed 's/\x1b\[[0-9;]*m//g'; }
payload='{"session_id":"s1","model":{"display_name":"Opus"},"cwd":"/nowhere/proj","effort":{"level":"high"},"context_window":{"context_window_size":1000000,"current_usage":{"input_tokens":1000,"cache_creation_input_tokens":2000,"cache_read_input_tokens":61000}}}'
check "status line uses the compact window" test "$(sl "$payload" 256000)" = "Opus | proj | 64k/256k (25%) | effort: high"
check "status line without a compact window uses the full window" test "$(sl "$payload")" = "Opus | proj | 64k/1.0m (6%) | effort: high"
nulled='{"session_id":"s1","model":{"display_name":"Opus"},"cwd":"/nowhere/proj","context_window":{"context_window_size":1000000,"current_usage":null}}'
check "null usage holds the last value" test "$(sl "$nulled" 256000)" = "Opus | proj | 64k/256k (25%)"
check "null usage without history shows a placeholder" test "$(sl "${nulled/s1/s2}" 256000)" = "Opus | proj | --/256k"
check "empty input prints Claude" test "$(printf '' | bash "$repo/bin/hat-statusline")" = "Claude"

# sl_in <dir>: the status line for a session in <dir>. counts: only its line counts.
sl_in() { sl '{"model":{"display_name":"Opus"},"cwd":"'"$1"'","context_window":{"context_window_size":1000000,"current_usage":{"input_tokens":1000}}}'; }
counts() { sl_in "$1" | grep -o '(+[0-9]* -[0-9]*)'; }
sl_repo="$tmp/sl-repo"
setup git init -q "$sl_repo"
setup git -C "$sl_repo" symbolic-ref HEAD refs/heads/main
printf '1\n2\n3\n4\n5\n' > "$sl_repo/f"
setup git -C "$sl_repo" add f
check "staged lines count before the first commit" test "$(counts "$sl_repo" 2>"$tmp/sl.err")" = "(+5 -0)"
check "no first commit leaves stderr empty" test ! -s "$tmp/sl.err"
setup git -C "$sl_repo" -c user.name=t -c user.email=t@t commit -q -m init
check "a clean repository shows no counts" test "$(sl_in "$sl_repo")" = "Opus | sl-repo@main | 1k/1.0m (0%)"
printf '1\n2\n3\n4\n5\n' > "$sl_repo/g"
setup git -C "$sl_repo" add g
check "staged lines count" test "$(counts "$sl_repo")" = "(+5 -0)"
printf '6\n7\n' >> "$sl_repo/g"
check "staged and unstaged lines count together" test "$(counts "$sl_repo")" = "(+7 -0)"
setup git -C "$sl_repo" -c user.name=t -c user.email=t@t commit -q -a -m g
printf '6\n' >> "$sl_repo/f"
setup git -C "$sl_repo" add f
printf '1\n2\n3\n4\n5\n' > "$sl_repo/f"
check "a staged line reverted in the working tree is not counted" test "$(sl_in "$sl_repo")" = "Opus | sl-repo@main | 1k/1.0m (0%)"
mkdir -p "$tmp/sl-plain"
check "a folder outside git shows no counts" test "$(sl_in "$tmp/sl-plain")" = "Opus | sl-plain | 1k/1.0m (0%)"

# --- the example table resolves ---
cp "$repo/backends.example.json" "$con/backends.json"
launch hard
check "example backend resolves" bash -c '[ "$1" = "ARG=--model=opus[1m] ARG=--effort ARG=high " ] && grep -qx "CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000" "$2"' _ "$(args claude 3)" "$HOME/claude.log"
launch easy
check "example easy backend is medium" test "$(args claude 3)" = "ARG=--model=opus[1m] ARG=--effort ARG=medium "

# --- simultaneous launches ---
mkdir -p "$tmp/lock-stub" "$tmp/lock-rm" "$tmp/lock-cp"
for k in claude copilot; do
  # With HOLD=<file>, the agent runs until that file is gone.
  cat > "$tmp/lock-stub/$k" <<'STUB'
#!/usr/bin/env bash
: > "$HOME/started.$$"
while [ -n "${HOLD:-}" ] && [ -e "$HOLD" ]; do sleep 0.1; done
STUB
done
# rm refuses to delete a lock as many times as $HOME/refuse says.
cat > "$tmp/lock-rm/rm" <<STUB
#!$BASH
if [[ "\${!#}" == *.lock ]] && read -r n < "\$HOME/refuse" && [ "\$n" -gt 0 ]; then
  echo \$((n - 1)) > "\$HOME/refuse"; exit 1
fi
exec $(printf %q "$(type -P rm)") "\$@"
STUB
# cp, the first write to the home, blocks while $HOME/hold exists.
cat > "$tmp/lock-cp/cp" <<STUB
#!$BASH
: > "\$HOME/in-cp"
while [ -e "\$HOME/hold" ]; do sleep 0.1; done
exec $(printf %q "$(type -P cp)") "\$@"
STUB
chmod +x "$tmp"/lock-*/*

# lock_checks <kind>: all cases for one kind, in a HOME of its own.
lock_checks() {
  local k="$1" i pid rc out hats lock cfg dead exits=0 trust=0 left=0
  export HOME="$tmp/lock-home-$1" CLAUDE_CODE_OAUTH_TOKEN=sk-test COPILOT_GITHUB_TOKEN=github_pat_fine
  # Far above what a slow runner needs; the timeout cases set their own.
  export HAT_LOCK_TIMEOUT=120
  PATH="$tmp/lock-stub:$PATH"
  hats="$HOME/.agent-hats/homes" lock="$HOME/.agent-hats/homes/explore-$k.lock"
  cfg="$hats/explore-$k/.claude.json"; [ "$k" = claude ] || cfg="$hats/explore-$k/config.json"
  mkdir -p "$HOME"/d{1,2,3,4} "$HOME/.agent-hats"; echo rules > "$HOME/.agent-hats/explore.md"
  dead="$(bash -c 'echo $$')"

  one() { rm -f "$HOME"/started.*; (cd "$HOME/d1" && exec "$repo/bin/hat" explore --kind "$k") 2>&1; }
  four() {
    local i pids=() rc=0
    rm -f "$HOME"/started.* "$HOME/out"
    for i in 1 2 3 4; do
      (cd "$HOME/d$i" && exec "$repo/bin/hat" explore --kind "$k") >> "$HOME/out" 2>&1 & pids+=("$!")
    done
    for i in "${pids[@]}"; do wait "$i" || rc=1; done
    return "$rc"
  }
  started() { compgen -G "$HOME/started.*" >/dev/null; }
  # The JSON parses and trusts exactly the four directories.
  all_trusted() {
    local i want
    want="$(for i in 1 2 3 4; do
      if ! command -v cygpath >/dev/null 2>&1; then echo "$HOME/d$i"
      elif [ "$k" = claude ]; then cygpath -m "$HOME/d$i"; else cygpath -w "$HOME/d$i"; fi
    done | sort)"
    [ "$(jq -r 'if .projects then .projects | keys[] else .trustedFolders[] end' "$cfg" | tr -d '\r' | sort)" = "$want" ] \
      && { [ "$k" = copilot ] || jq -e . "$hats/explore-$k/settings.json" >/dev/null; }
  }
  tidy() { [ -z "$(find "$hats" -name '*.tmp' -o -name '*.lock*')" ]; }
  # await <command...>: until it succeeds, at most a minute.
  await() { local end=$((SECONDS + 60)); until "$@"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 0.1; done; }
  held_by() { mkdir -p "$hats"; echo "$1" > "$lock"; }
  gave_up() { [ "$rc" -ne 0 ] && grep -qF "$lock" <<<"$out" && ! started; }

  for i in 1 2 3 4 5; do
    rm -rf "$hats"
    four || exits=1
    all_trusted || trust=1
    tidy && ! grep -q merged "$HOME/out" || left=1
  done
  check "4 at once ($k): all exit 0" test "$exits" -eq 0
  check "4 at once ($k): every directory trusted" test "$trust" -eq 0
  check "4 at once ($k): no temp file, lock or merge warning" test "$left" -eq 0

  rm -f "$HOME"/started.*; : > "$HOME/hold"
  (cd "$HOME/d1" && HOLD="$HOME/hold" exec "$repo/bin/hat" explore --kind "$k") >/dev/null 2>&1 & pid=$!
  await started
  out="$(HAT_LOCK_TIMEOUT=5 one)"; rc=$?
  check "a running $k agent does not block a second launch" eval '[ "$rc" -eq 0 ] && kill -0 "$pid"'
  rm -f "$HOME/hold"; wait "$pid"

  held_by "$dead"; out="$(one)"; rc=$?
  check "a dead owner's lock is taken over ($k)" eval '[ "$rc" -eq 0 ] && started && tidy'
  rm -rf "$hats"; held_by "$dead"
  check "4 at once take over a dead owner's lock ($k)" eval 'four && all_trusted && tidy'

  held_by "$$"; out="$(HAT_LOCK_TIMEOUT=1 one)"; rc=$?
  check "a live owner's lock stops the launch, naming it ($k)" gave_up
  check "a live owner's lock is left in place ($k)" test "$(cat "$lock")" = "$$"
  rm -f "$lock"

  : > "$lock"; out="$(HAT_LOCK_TIMEOUT=1 one)"; rc=$?
  check "a lock naming no owner stops the launch, naming it ($k)" eval 'gave_up && [ -e "$lock" ]'
  one > "$HOME/out" & pid=$!
  sleep 1; rc=0; started && rc=1
  rm -f "$lock"; wait "$pid" || rc=1
  check "a lock naming no owner yet only delays the launch ($k)" eval '[ "$rc" -eq 0 ] && started && tidy'

  echo 1000000 > "$HOME/refuse"; out="$(PATH="$tmp/lock-rm:$PATH" HAT_LOCK_TIMEOUT=1 one)"; rc=$?
  check "a lock that cannot be released stops the launch ($k)" eval 'gave_up && [ -e "$lock" ]'
  echo 3 > "$HOME/refuse"; out="$(PATH="$tmp/lock-rm:$PATH" one)"; rc=$?
  check "the next launch takes it over, retrying a refused delete ($k)" eval '[ "$rc" -eq 0 ] && started && tidy && [ "$(cat "$HOME/refuse")" -eq 0 ]'
  echo 3 > "$HOME/refuse"; out="$(PATH="$tmp/lock-rm:$PATH" one)"; rc=$?
  check "a release retries a refused delete ($k)" eval '[ "$rc" -eq 0 ] && started && tidy && [ "$(cat "$HOME/refuse")" -eq 0 ]'

  cp "$cfg" "$HOME/good.json"; echo 'not json' > "$cfg"; out="$(one)"; rc=$?
  check "a launch that fails while seeding leaves no lock ($k)" eval '[ "$rc" -ne 0 ] && ! started && tidy'
  cp "$HOME/good.json" "$cfg"

  : > "$HOME/hold"
  (cd "$HOME/d1" && PATH="$tmp/lock-cp:$PATH" exec "$repo/bin/hat" explore --kind "$k") >/dev/null 2>&1 & pid=$!
  await test -e "$HOME/in-cp"
  out="$(cat "$lock" 2>/dev/null)"; kill -TERM "$pid"; rm -f "$HOME/hold"; wait "$pid"; rc=$?
  check "a launch ended by TERM leaves no lock ($k)" eval '[ "$out" = "$pid" ] && [ "$rc" -ne 0 ] && ! started && tidy'

  out="$(HAT_LOCK_TIMEOUT=soon one)"; rc=$?
  check "an invalid HAT_LOCK_TIMEOUT is refused ($k)" eval '[ "$rc" -ne 0 ] && grep -qF HAT_LOCK_TIMEOUT <<<"$out" && ! started'
}
# The kinds share no files, so run them side by side.
for k in claude copilot; do (lock_checks "$k") > "$tmp/lock-$k.out" 2>&1 & done
wait
for k in claude copilot; do
  cat "$tmp/lock-$k.out"
  fails=$((fails + $(grep -c '^FAIL' "$tmp/lock-$k.out")))
  check "every simultaneous-launch check ran ($k)" test "$(grep -cE '^(ok|FAIL) ' "$tmp/lock-$k.out")" -eq 16
done

# --- hatcheck ---
unset DISPLAY WAYLAND_DISPLAY HATCHECK_VIEW
export PAGER=cat
tk="$tmp/tickets"
hcbin="$HOME/.local/bin/hatcheck"
hc() { AGENT_HATS_TICKETS_DIR="$tk" "$hcbin" "$@"; }
mkdir -p "$tk/MT-1" "$tk/MT-2/artifacts" "$tk/NOSTAGE/artifacts"
echo "mt1 plan body" > "$tk/MT-1/mt-1-plan.md"
echo "mt1 impl two NEEDLE" > "$tk/MT-1/mt-1-impl-v2.md"
echo "mt1 impl ten" > "$tk/MT-1/mt-1-impl-v10.md"
echo "mt2 issue body" > "$tk/MT-2/mt-2-issue.md"
echo "mt2 impl one" > "$tk/MT-2/mt-2-impl.md"
echo "mt2 impl two" > "$tk/MT-2/mt-2-impl-v2.md"
echo "mt2 test body" > "$tk/MT-2/mt-2-test.md"
touch -t 202603020000 "$tk"/MT-1/*.md
touch -t 202603010000 "$tk"/MT-2/*.md
touch -t 202603030000 "$tk/MT-2/mt-2-test.md"
check "find lists tickets newest first" test "$(hc find)" = "$(printf 'MT-2\tissue impl test\t2026-03-03\nMT-1\tplan impl\t2026-03-02')"
check "find filters by content, case-insensitive" test "$(hc find needle)" = "$(printf 'MT-1\tplan impl\t2026-03-02')"
check "find with no match prints nothing, exit 0" bash -c 'out="$(AGENT_HATS_TICKETS_DIR="$1" "$2" find nothing-matches-this)" && [ -z "$out" ]' _ "$tk" "$hcbin"
mkdir -p "$tmp/no-tickets"
check "find over an empty tickets dir prints nothing, exit 0" bash -c 'out="$(AGENT_HATS_TICKETS_DIR="$1" "$2" find)" && [ -z "$out" ]' _ "$tmp/no-tickets" "$hcbin"
out="$(AGENT_HATS_TICKETS_DIR="$tmp/missing" "$hcbin" find 2>&1)"; rc=$?
check "find over a missing tickets dir fails naming it" bash -c '[ "$1" -ne 0 ] && grep -qF "$3" <<<"$2"' _ "$rc" "$out" "$tmp/missing"
out="$("$hcbin" view MT-1 2>&1)"; rc=$?
check "the default tickets dir is ~/.agent-hats/tickets" bash -c '[ "$1" -ne 0 ] && grep -qF "$3" <<<"$2"' _ "$rc" "$out" "$HOME/.agent-hats/tickets"
check "view shows every stage in order, versions ascending" test "$(hc view MT-2 --pager)" = "$(printf 'mt2 issue body\n\nmt2 impl one\n\nmt2 impl two\n\nmt2 test body')"
check "view <stage> shows only that stage, v1 first" test "$(hc view MT-2 impl --pager)" = "$(printf 'mt2 impl one\n\nmt2 impl two')"
check "view orders versions numerically" test "$(hc view MT-1 impl --pager)" = "$(printf 'mt1 impl two NEEDLE\n\nmt1 impl ten')"
check "view resolves the key case-insensitively" test "$(hc view mt-1 plan --pager)" = "mt1 plan body"
out="$(hc view MT-9 2>&1)"; rc=$?
check "view of an unknown key fails naming the path" bash -c '[ "$1" -ne 0 ] && grep -qF "$3" <<<"$2"' _ "$rc" "$out" "$tk/MT-9"
out="$(hc view MT-1 review 2>&1)"; rc=$?
check "view of an empty stage fails naming the path" bash -c '[ "$1" -ne 0 ] && grep -qF "$3" <<<"$2"' _ "$rc" "$out" "$tk/MT-1/mt-1-review.md"
check "hatcheck names no proprietary framework" bash -c '! grep -qwiE "mat|my-ai-team|shuke" "$1"' _ "$repo/bin/hatcheck"

# A PATH with just the tools hatcheck needs: no pandoc, no fzf.
minbin="$tmp/minbin"; mkdir -p "$minbin"
for t in basename cat cksum cut date grep mkdir paste rm sort tee tr uname uniq; do
  wrap "$minbin" "$t"
done
out="$(AGENT_HATS_TICKETS_DIR="$tk" PATH="$minbin" "$BASH" "$repo/bin/hatcheck" view MT-2 impl 2>"$tmp/hc.err")"
check "auto without pandoc falls back to the pager quietly" bash -c '[ "$1" = "$(printf "mt2 impl one\n\nmt2 impl two")" ] && [ ! -s "$2" ]' _ "$out" "$tmp/hc.err"

# Interactive find, under a pseudo-terminal (util-linux script).
if script -qec true /dev/null >/dev/null 2>&1; then
  tty_find() { # <input> <PATH> <tickets dir> [find args]
    local input="$1" p="$2" root="$3"; shift 3
    printf '%s' "$input" | SHELL="$BASH" AGENT_HATS_TICKETS_DIR="$root" HATCHECK_VIEW=pager PATH="$p" \
      "$(command -v script)" -qec "$(printf '%q ' "$BASH" "$repo/bin/hatcheck" find "$@")" /dev/null > "$tmp/tty.out"
    rc="${PIPESTATUS[1]}"; out="$(tr -d '\r' < "$tmp/tty.out")"
  }
  tty_find "" "$minbin" "$tk" nothing-matches-this
  check "tty find with no match says so, exit 1" bash -c '[ "$1" -eq 1 ] && grep -q "no matching tickets" <<<"$2"' _ "$rc" "$out"
  tty_find "" "$minbin" "$tmp/no-tickets"
  check "tty find over an empty dir says so, exit 1" bash -c '[ "$1" -eq 1 ] && grep -q "no matching tickets" <<<"$2"' _ "$rc" "$out"
  tty_find $'2\n' "$minbin" "$tk"
  check "numbered pick opens the chosen ticket" bash -c '[ "$1" -eq 0 ] && grep -q "^\[2\] MT-1" <<<"$2" && grep -q "mt1 plan body" <<<"$2" && ! grep -q "mt2 issue body" <<<"$2"' _ "$rc" "$out"
  tty_find $'9\n' "$minbin" "$tk"
  check "numbered pick out of range fails" bash -c '[ "$1" -ne 0 ] && grep -q "invalid selection" <<<"$2"' _ "$rc" "$out"
  tty_find "" "$minbin" "$tk" needle
  check "a single match opens without a list" bash -c '[ "$1" -eq 0 ] && grep -q "mt1 plan body" <<<"$2" && ! grep -q "^\[1\]" <<<"$2"' _ "$rc" "$out"
  mkdir -p "$tmp/fzfstub"
  printf '#!%s\ntee %q | grep "^MT-2"\n' "$BASH" "$tmp/fzf.in" > "$tmp/fzfstub/fzf"; chmod +x "$tmp/fzfstub/fzf"
  tty_find "" "$tmp/fzfstub:$minbin" "$tk"
  check "fzf pick opens the chosen ticket" bash -c '[ "$1" -eq 0 ] && grep -q "mt2 issue body" <<<"$2" && ! grep -q "mt1 plan body" <<<"$2" && [ "$(cut -f1 "$3" | tr "\n" " ")" = "MT-2 MT-1 " ]' _ "$rc" "$out" "$tmp/fzf.in"
else
  echo "skip tty find tests (no util-linux script)"
fi

# Web view on Git Bash: stub uname, cygpath, cmd and pandoc.
gb="$tmp/gitbash"; mkdir -p "$gb"
printf '#!%s\necho MINGW64_NT-10.0-19045\n' "$BASH" > "$gb/uname"
printf '#!%s\ncase "$1" in -w) echo "W:$2" ;; -m) echo "C:$2" ;; esac\n' "$BASH" > "$gb/cygpath"
printf '#!%s\nprintf "%%s\\n" "$@" > %q\n' "$BASH" "$tmp/cmd.log" > "$gb/cmd"
cat > "$gb/pandoc" <<STUB
#!$BASH
echo run >> "$tmp/pandoc.log"
while [ \$# -gt 0 ]; do case "\$1" in -H) head="\$2"; shift ;; -o) o="\$2"; shift ;; esac; shift; done
{ cat "\$head"; cat; } > "\$o"
STUB
chmod +x "$gb"/*
gbrun() { AGENT_HATS_TICKETS_DIR="$tk" PATH="$gb:$PATH" "$hcbin" view MT-2 --web; }
gbrun
html="$(ls "$HOME"/.cache/agent-hats/*/MT-2.html 2>/dev/null)"
check "git bash opens the html through cmd start" test "$(tr '\n' ' ' < "$tmp/cmd.log")" = "//c start  W:$html "
check "git bash html links artifacts from the ticket dir" grep -qF "<base href=\"file:///C:$tk/MT-2/\">" "$html"
check "web view renders all stages" bash -c 'grep -q "mt2 issue body" "$1" && grep -q "mt2 test body" "$1"' _ "$html"
gbrun
check "web view reuses a fresh cache" test "$(wc -l < "$tmp/pandoc.log")" -eq 1
touch "$tk/MT-2/mt-2-test.md"
gbrun
check "web view re-renders when a source is newer" test "$(wc -l < "$tmp/pandoc.log")" -eq 2

# A failing opener falls back to the pager: quietly on auto, with a warning on --web.
xo="$tmp/xdgfail"; mkdir -p "$xo"
cp "$gb/pandoc" "$xo/pandoc"
printf '#!%s\nexit 17\n' "$BASH" > "$xo/xdg-open"
# hatcheck picks the opener by uname; on Git Bash it would never try xdg-open.
printf '#!%s\necho Linux\n' "$BASH" > "$xo/uname"
chmod +x "$xo"/*
xorun() { AGENT_HATS_TICKETS_DIR="$tk" DISPLAY=:0 PATH="$xo:$PATH" "$hcbin" view MT-2 impl "$@" 2>"$tmp/hc.err"; }
out="$(xorun --web)"; rc=$?
check "--web with a failing opener warns and pages" bash -c '[ "$1" -eq 0 ] && [ "$2" = "$(printf "mt2 impl one\n\nmt2 impl two")" ] && grep -q "xdg-open failed" "$3"' _ "$rc" "$out" "$tmp/hc.err"
out="$(xorun)"; rc=$?
check "auto with a failing opener pages quietly" bash -c '[ "$1" -eq 0 ] && [ "$2" = "$(printf "mt2 impl one\n\nmt2 impl two")" ] && [ ! -s "$3" ]' _ "$rc" "$out" "$tmp/hc.err"

echo
[ "$fails" -eq 0 ] && echo "all tests passed" || { echo "$fails test(s) failed"; exit 1; }

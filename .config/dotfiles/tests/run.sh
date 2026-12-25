#!/bin/bash
# Tests for check-agent-history and check-config, in throwaway folders.
# Run: bash .config/dotfiles/tests/run.sh
BIN=$(cd "$(dirname "$0")/../bin" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
new() { H=$T/$((PASS + FAIL)); mkdir -p "$H"; }
put() { mkdir -p "$(dirname "$H/$1")" && printf '%s\n' "$2" > "$H/$1"; }
want() { # code text name command...
  local CODE=$1 TEXT=$2 NAME=$3 OUT GOT; shift 3
  OUT=$("$@" 2>&1); GOT=$?
  case $OUT in *"$TEXT"*) ;; *) GOT="$GOT without '$TEXT'" ;; esac
  if [ "$GOT" = "$CODE" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s: want %s, got %s\n%s\n' "$NAME" "$CODE" "$GOT" "$OUT"; fi
}
home() { want "$1" "$2" "$3" python3 "$BIN/check-agent-history" --home "$H"; }

new; home 0 "183 days" "empty home"
new; put .claude/settings.json '{"cleanupPeriodDays":200}'; home 0 "" "claude 200"
new; put .claude/settings.json '{"cleanupPeriodDays":183}'; home 0 "" "claude at the limit"
new; put .claude/settings.json '{"cleanupPeriodDays":182}'; home 1 "is 182" "claude below the limit"
new; put .claude/settings.json '{}'; home 1 "is 30" "claude unset"
new; mkdir -p "$H/.claude"; home 1 "is 30" "claude with no settings file"
new; put .claude/settings.json '{"cleanupPeriodDays":null}'; home 1 "is 30" "claude null"
new; mkdir -p "$H/.claude"; printf '\377\376' > "$H/.claude/settings.json"; put .grok/config.toml ''; home 1 cleanup_ttl_days "unreadable file does not hide other agents"
new; put .claude/settings.json '{"cleanupPeriodDays":'; home 1 "cannot parse" "claude broken file"
new; put .claude/settings.json '{"cleanupPeriodDays":"200"}'; home 1 "not a number" "claude text value"
new; put .claude/settings.json '{"cleanupPeriodDays":200,"env":{"CLAUDE_CODE_SKIP_PROMPT_HISTORY":"1"}}'; home 1 SKIP_PROMPT "claude writes no history"
new; put .claude/settings.json '{"cleanupPeriodDays":200}'; put Projects/a/b/.claude/settings.json '{"cleanupPeriodDays":7}'; home 1 "a/b/.claude" "project override"
new; put .claude/settings.json '{"cleanupPeriodDays":200}'; put Projects/a/.claude/settings.json '{}'; home 0 "" "project file without the key"
new; put .gemini/settings.json '{"general":{"sessionRetention":{"maxAge":"200d"}}}'; home 0 "" "gemini 200d"
new; put .gemini/settings.json '{"general":{"sessionRetention":{"maxAge":"4w"}}}'; home 1 "is 4w" "gemini 4w"
new; put .gemini/settings.json '{}'; home 1 "is 30d" "gemini unset"
new; put .gemini/settings.json '{"general":{"sessionRetention":{"enabled":false}}}'; home 0 "" "gemini cleanup off"
new; put .gemini/settings.json '{"general":{"sessionRetention":{"maxAge":"200d","maxCount":50}}}'; home 1 maxCount "gemini count limit"
new; put .gemini/settings.json $'{ // keep\n"general":{"sessionRetention":{"maxAge":"200d",}}}'; home 0 "" "gemini with a comment"
new; put .grok/config.toml $'[storage]\ncleanup_ttl_days = 200'; home 0 "" "grok 200"
new; put .grok/config.toml '[marketplace]'; home 1 "is None" "grok unset"
new; put .codex/config.toml 'model = "x"'; home 0 "" "codex default"
new; put .codex/config.toml $'[history]\npersistence = "none"'; home 1 persistence "codex history off"
new; put .codex/config.toml $'[history]\nmax_bytes = 100'; home 1 max_bytes "codex size limit"
new; put .hermes/config.yaml $'sessions:\n  retention_days: 90\nother: 1'; home 0 "" "hermes prune off"
new; put .hermes/config.yaml $'sessions:\n  auto_prune: true\nother: 1'; home 1 "retention_days 90" "hermes prune on"
new; put .hermes/config.yaml $'sessions:\n  auto_prune: true\n  retention_days: 365'; home 0 "" "hermes prune after a year"
new; put .newagent/sessions/a x; home 1 "not a known agent" "unknown agent"
new; put .config/newagent/conversations/a x; home 1 "not a known agent" "unknown agent under .config"
new; put .newagent/history.jsonl x; home 1 "not a known agent" "unknown agent with a prompt log"
new; mkdir -p "$H/.tool/sessions"; home 0 "" "empty folder"
new; put .dsh/sessions/a x; put .lmstudio/conversations/a x; put .local/share/opencode/sessions/a x; home 0 "" "listed folders"
new; mkdir -p "$H/.config/claude/sessions"; put .config/claude/settings.json '{"cleanupPeriodDays":200}'; ln -s .config/claude "$H/.claude"; home 0 "" "symlinked home"
new; put .hermes/config.yaml $'sessions:\n# old\n  auto_prune: "true"\n  retention_days: 7'; home 1 "retention_days 7" "hermes comment and quotes"
new; put .hermes/config.yaml $'sessions:\n  auto_prune: true\n  retention_days: "365"'; home 0 "" "hermes quoted days"
new; put .hermes/config.yaml 'sessions: {auto_prune: true, retention_days: 7}'; home 1 "one line" "hermes inline block"

repo() { want "$1" "$2" "$3" python3 "$BIN/check-agent-history" --repo "$H"; }
new; put .config/claude/settings.json '{"cleanupPeriodDays":200}'; put .config/grok/config.toml $'[storage]\ncleanup_ttl_days = 200'
put .config/gemini/settings.json '{"general":{"sessionRetention":{"maxAge":"200d"}}}'; repo 0 "tracked settings" "repo good"
put .config/grok/config.toml ''; repo 1 cleanup_ttl_days "repo grok removed"

config() { git -C "$H" init -q; git -C "$H" add -A; want "$1" "$2" "$3" bash -c 'cd "$1" && python3 "$2"' _ "$H" "$BIN/check-config"; }
new; put a.json '{"a": "// not a comment"}'; put b.toml 'a = 1'; put c.sh 'echo hi'; config 0 "0 broken" "good files"
new; put a.json '{"a": 1,}'; config 1 "FAIL a.json" "trailing comma"
new; put .config/zed/settings.json $'// top\n{"u": "https://x/y", /* c */ "a": [1, // d\n], }'; config 0 "" "editor settings with comments"
new; put .config/zed/settings.json '{"a": 1 "b": 2}'; config 1 "FAIL .config/zed" "broken editor settings"
new; put b.toml 'a = '; config 1 "FAIL b.toml" "broken toml"
new; put c.sh 'if true; then'; config 1 "FAIL c.sh" "broken script"
new; put .config/zsh/.zlogin 'if true; then'; config 1 "FAIL .config/zsh/.zlogin" "broken zlogin"
new; put tool $'#!/usr/bin/env bash\nif true; then'; config 1 "FAIL tool" "broken script without an extension"

echo "$PASS passed, $FAIL failed"
[ $FAIL -eq 0 ]

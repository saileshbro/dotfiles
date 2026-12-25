#!/bin/bash
# Tests for block-dangerous-git.sh. Each line of cases.tsv holds the wanted decision and a command.
# Run: bash .config/claude/hooks/tests/run.sh
HERE=$(cd "$(dirname "$0")" && pwd)
GUARD=${1:-$HERE/../block-dangerous-git.sh}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
printf 'A dash — here\n' > "$TMP/BODY"
printf 'Plain words.\n' > "$TMP/GOOD"
PASS=0
FAIL=0

decide() {
  local OUT CODE
  OUT=$(jq -n --arg c "$1" --arg d "$TMP" '{tool_input: {command: $c}, cwd: $d}' | bash "$GUARD" 2>/dev/null)
  CODE=$?
  if [ $CODE -eq 2 ]; then echo block
  elif [ -n "$OUT" ]; then echo "$OUT" | jq -r .hookSpecificOutput.permissionDecision
  else echo pass; fi
}

check() {
  if [ "$1" = "$2" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL want $1, got $2: $3"; fi
}

while IFS=$'\t' read -r WANT CMD; do
  [ -n "$WANT" ] && check "$WANT" "$(decide "$CMD")" "$CMD"
done < "$HERE/cases.tsv"

check pass "$(decide $'git -C /nonexistent commit -F - <<\'EOF\'\nExplain why git add -A is blocked\nEOF')" "heredoc that mentions a command"
check block "$(decide $'gh pr create --title x --body-file - <<\'EOF\'\nOne — two\nEOF')" "heredoc body with a dash"
check block "$(decide $'cat <<\'EOF\' > a\nhi\nEOF\ngit add -A')" "command after a heredoc"

# Words the guard only sees after it decodes the JSON or removes a heredoc.
check block "$(decide $'g<<Xit add -A\nX')" "command word split by a heredoc"
check ask "$(decide $'git push -<<X-no-verify\nX')" "flag split by a heredoc"
printf '{"tool_input":{"command":"%s0067it reset --hard"}}' '\u' | bash "$GUARD" >/dev/null 2>&1
check 2 $? "command with an escaped letter"

echo "$PASS passed, $FAIL failed"
[ $FAIL -eq 0 ]

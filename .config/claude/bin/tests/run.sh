#!/bin/bash
HERE=$(cd "$(dirname "$0")" && pwd)
TMP=$(mktemp -d) || exit 1
TMP=$(cd "$TMP" && pwd -P) || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME=$TMP CLAUDE_CONFIG_DIR=$TMP/config MCP_PARK_DIR=$TMP/parked
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
PROJECT="$TMP/it's a project"
mkdir -p "$CLAUDE_CONFIG_DIR" "$PROJECT"
CONFIG=$CLAUDE_CONFIG_DIR/.claude.json
FAILED=0

check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else FAILED=1; printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3"; fi; }
lines() { printf '%s\n' "$@"; }
mcp_park() { bash "$HERE/../mcp-park" "$@" 2>&1; }
server() { jq -cS --arg n "$1" '.mcpServers[$n]' "$CONFIG"; }
parked() { jq -cS --arg n "$1" '.mcpServers[$n]' "$MCP_PARK_DIR/$1.json"; }
copies() { jq -r '[.projects[] | select(.mcpServers.rare)] | length' "$CONFIG"; }

REAL=$(command -v claude)
JQ=$(command -v jq)
export CONFIG REAL
mkdir -p "$TMP/bin"
cat > "$TMP/bin/claude" <<'STAND_IN'
#!/bin/bash
[ -z "$REAL" ] || [ "$2 $6" = "add-json -" ] || exec "$REAL" "$@"
if [ "$4" = user ]; then AT='.mcpServers'; else AT='.projects[$p].mcpServers'; fi
ENTRY=null
FILTER="del($AT[\$n])"
if [ "$2" = add-json ]; then
  SETTINGS=$6
  [ "$SETTINGS" != - ] || SETTINGS=$(cat)
  ENTRY=$(printf '%s' "$SETTINGS" | jq -c '{type, url, command, args: (if .command then .args // [] else null end), env} | with_entries(select(.value != null))')
  FILTER="$AT[\$n] = \$e"
fi
[ -f "$CONFIG" ] || echo '{}' > "$CONFIG"
jq --arg n "$5" --arg p "$PWD" --argjson e "$ENTRY" "$FILTER" "$CONFIG" > "$CONFIG.new" && mv "$CONFIG.new" "$CONFIG"
STAND_IN
chmod +x "$TMP/bin/claude"
if [ -z "$REAL" ]; then
  echo "note claude is not installed, so a stand-in replaces it"
elif [ -n "${CLAUDECODE:-}" ]; then
  echo "note Claude refuses settings on stdin inside a session, so a stand-in adds servers back, run this in a terminal to use the real CLI"
else
  rm "$TMP/bin/claude"
fi
PATH=$TMP/bin:$PATH

claude mcp add-json -s user rare '{"type":"stdio","command":"/bin/echo","args":["a b"],"env":{"KEY":"secret value"}}' > /dev/null
claude mcp add-json -s user daily '{"type":"stdio","command":"/bin/echo","args":[]}' > /dev/null
claude mcp add-json -s user far '{"type":"http","url":"https://far.invalid/mcp"}' > /dev/null
BEFORE=$(server rare)

check "no arguments print the usage" "usage: mcp-park list" "$(mcp_park | head -1 | cut -c1-20)"
check "an unknown verb prints the usage" "usage: mcp-park list" "$(mcp_park nope | head -1 | cut -c1-20)"
check "a verb without a name prints the usage" "usage: mcp-park list" "$(mcp_park park | head -1 | cut -c1-20)"

WHOLE=$(cat "$CONFIG")
check "refuses a remote server" "mcp-park: far is a remote server. It uses no memory here and parking it would delete its login, so nothing changed" "$(mcp_park park far)"
check "and leaves the config alone" "$WHOLE" "$(cat "$CONFIG")"
check "and saves nothing" "" "$(ls "$MCP_PARK_DIR" 2> /dev/null)"

jq --arg p "$PROJECT" '.projects[$p].mcpServers.far = .mcpServers.far' "$CONFIG" > "$CONFIG.new" && mv "$CONFIG.new" "$CONFIG"
check "never offers to remove a remote copy, which would delete the shared login" "0" "$(mcp_park list | grep -c 'remove -s local')"

check "parks a server" "parked rare" "$(mcp_park park rare)"
check "it no longer starts everywhere" "null" "$(server rare)"
check "the other server stays" "/bin/echo" "$(server daily | jq -r .command)"
check "settings are kept whole" "$BEFORE" "$(parked rare)"
check "only the owner can read them" "-rw-------" "$(ls -l "$MCP_PARK_DIR/rare.json" | cut -c1-10)"
check "parking twice is fine" "rare is already parked" "$(mcp_park park rare)"
check "an unknown name fails" "mcp-park: no server named nope at user scope" "$(mcp_park park nope)"
check "a path is not a name" "mcp-park: bad name ../x" "$(mcp_park park ../x)"
check "lists local, remote and parked servers" "$(lines "starts in every session:" "  daily" "  far (remote, cannot be parked)" "parked:" "  rare")" "$(mcp_park list)"

check "starts in one project" "rare starts in this project" "$(cd "$PROJECT" && mcp_park here rare)"
check "and only there" "1 null" "$(copies) $(server rare)"
REMOVE="(cd '$TMP/it'\\''s a project' && claude mcp remove -s local 'rare')"
COPY="rare has its own copy in $PROJECT, remove it with: $REMOVE"
check "lists the project that holds a copy" "$COPY" "$(mcp_park list | tail -1)"
check "restores it and names that project" "$(lines "restored rare" "$COPY")" "$(mcp_park restore rare)"
check "exactly as it was" "$BEFORE" "$(server rare)"
check "nothing is left parked" "" "$(ls "$MCP_PARK_DIR")"
check "still lists the copy" "$COPY" "$(mcp_park list | tail -1)"
eval "$REMOVE" > /dev/null
check "the printed command removes only the copy" "0 $BEFORE" "$(copies) $(server rare)"

jq '.mcpServers.odd = {type: "stdio", command: "/bin/echo", madeUp: {deep: "secret value"}}' "$CONFIG" > "$CONFIG.new" && mv "$CONFIG.new" "$CONFIG"
ODD=$(server odd)
check "parks a server with a key Claude does not know" "parked odd" "$(mcp_park park odd)"
check "restore names the key Claude dropped" "$(lines "restored odd" "mcp-park: claude did not keep these keys of odd: madeUp.deep. The full settings stay in $MCP_PARK_DIR/odd.json")" "$(mcp_park restore odd)"
check "and keeps the full settings" "$ODD" "$(parked odd)"
check "parking again does not replace them" "mcp-park: $MCP_PARK_DIR/odd.json holds other settings for odd (madeUp.deep), move it away first" "$(mcp_park park odd)"
check "so they are still whole" "$ODD" "$(parked odd)"
claude mcp remove -s user odd > /dev/null
mcp_park park rare > /dev/null
BOTH=$(mcp_park restore odd rare)
check "a server with dropped keys fails the whole call" "1" "$?"
check "but the next one is still restored" "restored rare $BEFORE" "$(printf '%s\n' "$BOTH" | tail -1) $(server rare)"

DAILY=$(server daily)
jq '{mcpServers: {daily: .mcpServers.daily}}' "$CONFIG" > "$MCP_PARK_DIR/daily.json"
cat > "$TMP/bin/jq" <<VANISH
#!/bin/bash
"$JQ" "\$@"
CODE=\$?
[ -e "$TMP/vanished" ] || { touch "$TMP/vanished"; "$JQ" 'del(.mcpServers.daily)' "$CONFIG" > "$CONFIG.new" && mv "$CONFIG.new" "$CONFIG"; }
exit \$CODE
VANISH
chmod +x "$TMP/bin/jq"
mcp_park park daily > /dev/null
rm -f "$TMP/bin/jq"
hash -r
check "a server that vanishes while it is parked keeps its parked settings" "null $DAILY" "$(server daily) $(parked daily)"

printf '#!/bin/sh\necho "$@"\n' > "$TMP/bin/claude"
chmod +x "$TMP/bin/claude"
echo '{}' > "$MCP_PARK_DIR/one.json"
echo '{}' > "$MCP_PARK_DIR/two.json"
claude_with() { zsh -fc 'source "$1"; shift; claude-with "$@"' zsh "$HERE/../../../zsh/.functions" "$@" 2>&1 < /dev/null; }
check "passes parked servers to one session" "--mcp-config=$MCP_PARK_DIR/one.json --mcp-config=$MCP_PARK_DIR/two.json --model opus" "$(claude_with one,two --model opus)"
check "names a server that is not parked" "claude-with: gone is not parked (mcp-park list)" "$(claude_with gone)"
if [ -n "$REAL" ]; then
  printf '#!/bin/sh\nrm -f "%s"/*.json\nexec "%s" "$@"\n' "$MCP_PARK_DIR" "$REAL" > "$TMP/bin/claude"
  check "the real CLI reads them when the arguments hold --" "$(lines "MCP config file not found: $MCP_PARK_DIR/one.json" "MCP config file not found: $MCP_PARK_DIR/two.json")" "$(claude_with one,two -p -- "-fix the flag" | grep "not found")"
fi
exit $FAILED

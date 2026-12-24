#!/bin/bash
# Tests mcp-park against the real claude CLI with its own config folder. Never reads or writes the live ~/.claude.json.
# Inside a Claude session the CLI refuses settings on stdin, so there a stand-in does that one step. A terminal runs it for real.
# Run: bash .config/claude/bin/tests/run.sh
HERE=$(cd "$(dirname "$0")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export CLAUDE_CONFIG_DIR=$TMP/config MCP_PARK_DIR=$TMP/parked
mkdir -p "$CLAUDE_CONFIG_DIR" "$TMP/project"
CONFIG=$CLAUDE_CONFIG_DIR/.claude.json
FAILED=0

check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else FAILED=1; printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3"; fi; }
mcp_park() { bash "$HERE/../mcp-park" "$@" 2>&1; }
server() { jq -cS --arg n "$1" '.mcpServers[$n]' "$CONFIG"; }

claude mcp add-json -s user rare '{"type":"stdio","command":"/bin/echo","args":["a b"],"env":{"KEY":"secret value"}}' > /dev/null
claude mcp add-json -s user daily '{"type":"stdio","command":"/bin/echo","args":[]}' > /dev/null
BEFORE=$(server rare)
REAL=$(command -v claude)
mkdir -p "$TMP/bin"
if [ -n "${CLAUDECODE:-}" ]; then
  echo "note a stand-in adds servers back, run this in a terminal to use the real CLI"
  cat > "$TMP/bin/claude" <<STAND_IN
#!/bin/bash
[ "\$2" = add-json ] || exec "$REAL" "\$@"
[ "\$6" = - ] || exit 1
ENTRY=\$(cat)
if [ "\$4" = user ]; then FILTER='.mcpServers[\$n] = \$e'; else FILTER='.projects[\$p].mcpServers[\$n] = \$e'; fi
jq --arg n "\$5" --arg p "\$PWD" --argjson e "\$ENTRY" "\$FILTER" "$CONFIG" > "$CONFIG.new" && mv "$CONFIG.new" "$CONFIG"
STAND_IN
  chmod +x "$TMP/bin/claude"
  PATH=$TMP/bin:$PATH
fi

check "parks a server" "parked rare" "$(mcp_park park rare)"
check "it no longer starts everywhere" "null" "$(server rare)"
check "the other server stays" "/bin/echo" "$(server daily | jq -r .command)"
check "settings are kept whole" "$BEFORE" "$(jq -cS .mcpServers.rare "$MCP_PARK_DIR/rare.json")"
check "only the owner can read them" "-rw-------" "$(ls -l "$MCP_PARK_DIR/rare.json" | cut -c1-10)"
check "parking twice is fine" "rare is already parked" "$(mcp_park park rare)"
check "an unknown name fails" "mcp-park: no server named nope at user scope" "$(mcp_park park nope)"
check "a path is not a name" "mcp-park: bad name ../x" "$(mcp_park park ../x)"
check "starts in one project" "rare starts in this project" "$(cd "$TMP/project" && mcp_park here rare)"
check "and only there" "1 null" "$(jq -r '[.projects[] | select(.mcpServers.rare)] | length' "$CONFIG") $(server rare)"
check "restores it" "restored rare" "$(mcp_park restore rare)"
check "exactly as it was" "$BEFORE" "$(server rare)"
check "nothing is left parked" "" "$(ls "$MCP_PARK_DIR")"

rm -f "$TMP/bin/claude"
printf '#!/bin/sh\necho "$@"\n' > "$TMP/bin/claude"
chmod +x "$TMP/bin/claude"
echo '{}' > "$MCP_PARK_DIR/one.json"
echo '{}' > "$MCP_PARK_DIR/two.json"
claude_with() { PATH="$TMP/bin:$PATH" zsh -fc 'source "$1"; shift; claude-with "$@"' zsh "$HERE/../../../zsh/.functions" "$@" 2>&1; }
check "passes parked servers to one session" "--model opus --mcp-config $MCP_PARK_DIR/one.json $MCP_PARK_DIR/two.json" "$(claude_with one,two --model opus)"
check "names a server that is not parked" "claude-with: gone is not parked (mcp-park list)" "$(claude_with gone)"
exit $FAILED

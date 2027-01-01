#!/usr/bin/env bash
# Unit tests for the respawn retry path in bin/resumer.sh. Offline, no
# herdr, no tokens: a stub herdr records calls. The case that matters: the
# old pane is gone, the respawned agent starts, but its first prompt fails.
# The retry must reuse that new pane, not open another workspace and start
# the same session a second time.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0

ok()  { printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=1; }

command -v jq >/dev/null 2>&1 || { echo "jq required" >&2; exit 2; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HERDR_LIMIT_STATE="$tmp/state"
export STUB_DIR="$tmp"

# Stub herdr: only the new pane (w9:p1) is alive, and only after an agent
# was started in it. Prompts stall while $STUB_DIR/stall exists.
cat > "$tmp/herdr" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/calls"
case "$1 $2" in
  "agent get")        [ "$3" = "w9:p1" ] && [ -f "$STUB_DIR/started" ] ;;
  "workspace create") echo '{"result":{"root_pane":{"pane_id":"w9:p1"}}}' ;;
  "agent start")      : > "$STUB_DIR/started" ;;
  "agent prompt")
    if [ -f "$STUB_DIR/stall" ]; then echo agent_prompt_stalled >&2; exit 1; fi ;;
esac
EOF
chmod +x "$tmp/herdr"
export HERDR_BIN_PATH="$tmp/herdr"

# main() is guarded behind a BASH_SOURCE check; sourcing only loads helpers.
# shellcheck disable=SC1091
source "$ROOT/bin/resumer.sh"

calls() { grep -c "^$1" "$tmp/calls"; }

echo "first pass: respawn, then the prompt stalls"
: > "$tmp/stall"
entry=$(jq -nc --arg cwd "$tmp" \
  '{pane:"w1:p1", session_id:"abc-123", cwd:$cwd, attempts:0, queued_at:0}')
resume_one "$entry" >/dev/null
if jq -e '.pane == "w9:p1" and .attempts == 1' "$LEDGER" >/dev/null 2>&1; then
  ok "requeued with the new pane id"
else
  bad "requeued entry: $(cat "$LEDGER" 2>/dev/null)"
fi

echo "second pass: limit really lifted"
rm -f "$tmp/stall"
queued=$(drain_ledger)
resume_one "$queued" >/dev/null
if [ "$(calls 'workspace create')" = "1" ]; then
  ok "no second workspace"
else
  bad "expected 1 workspace create, got $(calls 'workspace create')"
fi
if [ "$(calls 'agent start')" = "1" ]; then
  ok "session started only once"
else
  bad "expected 1 agent start, got $(calls 'agent start')"
fi
if grep -q '^agent prompt w9:p1 ' "$tmp/calls" && [ ! -s "$LEDGER" ]; then
  ok "prompted in the respawned pane and left the queue"
else
  bad "retry did not resume in the respawned pane"
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "all good"
else
  exit 1
fi

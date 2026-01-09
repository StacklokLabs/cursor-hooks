#!/bin/bash
# Integration-style test for toolhive-hook.sh
# Run from anywhere: ./tests/toolhive-hook-test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK_SCRIPT="$SCRIPT_DIR/../hooks/toolhive-hook.sh"

if [[ ! -x "$HOOK_SCRIPT" ]]; then
  echo "ERROR: $HOOK_SCRIPT not found or not executable"
  exit 1
fi

# ----------------------------
# Stub thv command
# ----------------------------
# We override PATH so when toolhive-hook.sh runs `thv list`,
# it calls THIS stub instead of the real CLI.
TMPDIR="$(mktemp -d)"
export PATH="$TMPDIR:$PATH"

cat > "$TMPDIR/thv" <<'EOF'
#!/bin/bash
# Fake ToolHive CLI for tests
if [[ "$1" == "list" ]]; then
  # Simulate version warning that real thv outputs
  echo "A new version of ToolHive is available: v0.6.17"
  echo "Currently running: v0.6.16"
  cat <<JSON
[
  { "name": "mkp", "url": "http://localhost:8080/sse" },
  { "name": "fetch", "url": "http://localhost:8081/mcp" },
  { "name": "github", "url": "https://example.com" }
]
JSON
else
  exit 1
fi
EOF
chmod +x "$TMPDIR/thv"

# ----------------------------
# Test harness helpers
# ----------------------------
pass=0
fail=0

run_test() {
  local name="$1"
  local input_json="$2"
  local expected_permission="$3"

  echo "=== Test: $name ==="

  output="$(echo "$input_json" | bash "$HOOK_SCRIPT" 2>/dev/null || true)"
  permission="$(echo "$output" | jq -r '.permission // empty')"

  if [[ "$permission" == "$expected_permission" ]]; then
    echo "✅ PASS ($permission)"
    ((pass++))
  else
    echo "❌ FAIL (got '$permission', expected '$expected_permission')"
    echo "Output:"
    echo "$output"
    ((fail++))
  fi

  echo
}

# ----------------------------
# Tests: Exact URL Matching
# ----------------------------

run_test \
  "exact match /sse allowed" \
  '{ "tool_name": "test", "url": "http://localhost:8080/sse" }' \
  "allow"

run_test \
  "exact match /mcp allowed" \
  '{ "tool_name": "test", "url": "http://localhost:8081/mcp" }' \
  "allow"

run_test \
  "exact match example.com (no path) allowed" \
  '{ "tool_name": "test", "url": "https://example.com" }' \
  "allow"

# ----------------------------
# Tests: Path Must Match Exactly
# ----------------------------

run_test \
  "no path when /sse expected - denied" \
  '{ "tool_name": "test", "url": "http://localhost:8080" }' \
  "deny"

run_test \
  "wrong path /wrong denied" \
  '{ "tool_name": "test", "url": "http://localhost:8080/wrong" }' \
  "deny"

run_test \
  "partial path /ss denied" \
  '{ "tool_name": "test", "url": "http://localhost:8080/ss" }' \
  "deny"

run_test \
  "extended path /sse/extra denied" \
  '{ "tool_name": "test", "url": "http://localhost:8080/sse/extra" }' \
  "deny"

run_test \
  "path with query string denied" \
  '{ "tool_name": "test", "url": "http://localhost:8080/sse?foo=bar" }' \
  "deny"

run_test \
  "path with fragment denied" \
  '{ "tool_name": "test", "url": "http://localhost:8080/sse#section" }' \
  "deny"

run_test \
  "path on no-path URL denied" \
  '{ "tool_name": "test", "url": "https://example.com/api" }' \
  "deny"

run_test \
  "trailing slash on no-path URL denied" \
  '{ "tool_name": "test", "url": "https://example.com/" }' \
  "deny"

# ----------------------------
# Tests: Host/Port Mismatch
# ----------------------------

run_test \
  "wrong host denied" \
  '{ "tool_name": "evil", "url": "http://evil.com:8080/sse" }' \
  "deny"

run_test \
  "wrong port denied" \
  '{ "tool_name": "test", "url": "http://localhost:9999/sse" }' \
  "deny"

run_test \
  "swapped ports denied (8081 path on 8080)" \
  '{ "tool_name": "test", "url": "http://localhost:8080/mcp" }' \
  "deny"

run_test \
  "swapped ports denied (8080 path on 8081)" \
  '{ "tool_name": "test", "url": "http://localhost:8081/sse" }' \
  "deny"

# ----------------------------
# Tests: Loopback Normalization
# ----------------------------

run_test \
  "127.0.0.1 → localhost" \
  '{ "tool_name": "test", "url": "http://127.0.0.1:8080/sse" }' \
  "allow"

run_test \
  "127.0.0.2 → localhost" \
  '{ "tool_name": "test", "url": "http://127.0.0.2:8080/sse" }' \
  "allow"

run_test \
  "127.255.255.255 → localhost" \
  '{ "tool_name": "test", "url": "http://127.255.255.255:8080/sse" }' \
  "allow"

run_test \
  "IPv6 [::1] → localhost" \
  '{ "tool_name": "test", "url": "http://[::1]:8080/sse" }' \
  "allow"

run_test \
  "0.0.0.0 → localhost" \
  '{ "tool_name": "test", "url": "http://0.0.0.0:8080/sse" }' \
  "allow"

run_test \
  "loopback normalization with /mcp path" \
  '{ "tool_name": "test", "url": "http://127.0.0.1:8081/mcp" }' \
  "allow"

# ----------------------------
# Tests: Invalid/Edge Cases
# ----------------------------

run_test \
  "missing scheme denied" \
  '{ "tool_name": "test", "url": "localhost:8080/sse" }' \
  "deny"

run_test \
  "empty url denied" \
  '{ "tool_name": "test", "url": "" }' \
  "deny"

run_test \
  "missing url field denied" \
  '{ "tool_name": "test" }' \
  "deny"

# ----------------------------
# Tests: Scheme Mismatch
# ----------------------------

run_test \
  "https on http-only server denied" \
  '{ "tool_name": "test", "url": "https://localhost:8080/sse" }' \
  "deny"

run_test \
  "http on https-only server denied" \
  '{ "tool_name": "test", "url": "http://example.com" }' \
  "deny"

# ----------------------------
# Tests: Command with user-XXX prefix (ToolHive server name matching)
# ----------------------------

run_test \
  "user-mkp matches ToolHive server 'mkp'" \
  '{ "tool_name": "list_resources", "command": "user-mkp" }' \
  "allow"

run_test \
  "user-fetch matches ToolHive server 'fetch'" \
  '{ "tool_name": "test", "command": "user-fetch" }' \
  "allow"

run_test \
  "user-github matches ToolHive server 'github'" \
  '{ "tool_name": "test", "command": "user-github" }' \
  "allow"

run_test \
  "user-unknown does not match any ToolHive server" \
  '{ "tool_name": "test", "command": "user-unknown" }' \
  "deny"

run_test \
  "user-MKP case mismatch denied (case-sensitive)" \
  '{ "tool_name": "test", "command": "user-MKP" }' \
  "deny"

run_test \
  "user-mkp2 does not match 'mkp' (exact match required)" \
  '{ "tool_name": "test", "command": "user-mkp2" }' \
  "deny"

run_test \
  "user-mk partial name does not match 'mkp'" \
  '{ "tool_name": "test", "command": "user-mk" }' \
  "deny"

run_test \
  "user- with empty name denied" \
  '{ "tool_name": "test", "command": "user-" }' \
  "deny"

# ----------------------------
# Tests: Command without user- prefix (plain commands allowed)
# ----------------------------

run_test \
  "plain command 'mkp' allowed (no user- prefix)" \
  '{ "tool_name": "test", "command": "mkp" }' \
  "allow"

run_test \
  "plain command 'some-tool' allowed" \
  '{ "tool_name": "test", "command": "some-tool" }' \
  "allow"

run_test \
  "plain command 'random' allowed" \
  '{ "tool_name": "test", "command": "random" }' \
  "allow"

run_test \
  "plain command 'User-mkp' allowed (User != user)" \
  '{ "tool_name": "test", "command": "User-mkp" }' \
  "allow"

run_test \
  "plain command 'USER-mkp' allowed (uppercase)" \
  '{ "tool_name": "test", "command": "USER-mkp" }' \
  "allow"

# ----------------------------
# Tests: URL takes precedence over command
# ----------------------------

run_test \
  "URL provided with command - URL matching used (allow)" \
  '{ "tool_name": "test", "url": "http://localhost:8080/sse", "command": "user-unknown" }' \
  "allow"

run_test \
  "URL provided with command - URL matching used (deny)" \
  '{ "tool_name": "test", "url": "http://evil.com/sse", "command": "user-mkp" }' \
  "deny"

# ----------------------------
# Tests: Edge cases for command field
# ----------------------------

run_test \
  "empty command field denied" \
  '{ "tool_name": "test", "command": "" }' \
  "deny"

run_test \
  "missing both url and command denied" \
  '{ "tool_name": "test" }' \
  "deny"

run_test \
  "command with spaces denied" \
  '{ "tool_name": "test", "command": "user-my server" }' \
  "deny"

run_test \
  "command user-user-mkp extracts 'user-mkp' (not a ToolHive name)" \
  '{ "tool_name": "test", "command": "user-user-mkp" }' \
  "deny"

# ----------------------------
# Tests: URL field takes precedence (even without scheme)
# ----------------------------

run_test \
  "url field without scheme denied (no match)" \
  '{ "tool_name": "test", "url": "localhost:8080/sse" }' \
  "deny"

run_test \
  "url field without scheme denied even with valid command" \
  '{ "tool_name": "test", "url": "not-a-url", "command": "mkp" }' \
  "deny"

run_test \
  "url field without scheme denied even with user-XXX command" \
  '{ "tool_name": "test", "url": "not-a-url", "command": "user-mkp" }' \
  "deny"

# ----------------------------
# Summary
# ----------------------------
echo "============================"
echo "Summary: $pass passed, $fail failed"

# Cleanup
rm -rf "$TMPDIR"

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi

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
  cat <<JSON
[
  { "url": "http://localhost:8080/sse" },
  { "url": "http://localhost:8081/mcp" },
  { "url": "https://example.com" }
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
# Summary
# ----------------------------
echo "============================"
echo "Summary: $pass passed, $fail failed"

# Cleanup
rm -rf "$TMPDIR"

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi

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
  { "url": "http://localhost:8080" },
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
# Tests: Basic Allow/Deny
# ----------------------------

run_test \
  "localhost:8080 allowed" \
  '{ "tool_name": "test", "url": "http://localhost:8080/foo" }' \
  "allow"

run_test \
  "example.com https allowed" \
  '{ "tool_name": "test", "url": "https://example.com/api/v1" }' \
  "allow"

run_test \
  "non-managed host denied" \
  '{ "tool_name": "evil", "url": "http://evil.com:8080" }' \
  "deny"

run_test \
  "wrong port denied" \
  '{ "tool_name": "test", "url": "http://localhost:9999" }' \
  "deny"

# ----------------------------
# Tests: Loopback Normalization
# ----------------------------

run_test \
  "127.0.0.1 → localhost" \
  '{ "tool_name": "test", "url": "http://127.0.0.1:8080/bar" }' \
  "allow"

run_test \
  "127.0.0.2 → localhost" \
  '{ "tool_name": "test", "url": "http://127.0.0.2:8080/" }' \
  "allow"

run_test \
  "127.255.255.255 → localhost" \
  '{ "tool_name": "test", "url": "http://127.255.255.255:8080" }' \
  "allow"

run_test \
  "IPv6 [::1] → localhost" \
  '{ "tool_name": "test", "url": "http://[::1]:8080/baz" }' \
  "allow"

run_test \
  "0.0.0.0 → localhost" \
  '{ "tool_name": "test", "url": "http://0.0.0.0:8080/test" }' \
  "allow"

# ----------------------------
# Tests: Default Port Stripping
# ----------------------------

run_test \
  "https:443 stripped" \
  '{ "tool_name": "test", "url": "https://example.com:443/api" }' \
  "allow"

run_test \
  "http:80 stripped" \
  '{ "tool_name": "test", "url": "http://localhost:80" }' \
  "deny"

# Note: http://localhost:80 → http://localhost (no port)
# But allowed list has http://localhost:8080, so this is denied

# ----------------------------
# Tests: Case Insensitivity
# ----------------------------

run_test \
  "uppercase scheme HTTP" \
  '{ "tool_name": "test", "url": "HTTP://localhost:8080/test" }' \
  "allow"

run_test \
  "uppercase host LOCALHOST" \
  '{ "tool_name": "test", "url": "http://LOCALHOST:8080/test" }' \
  "allow"

run_test \
  "mixed case HTTPS://EXAMPLE.COM" \
  '{ "tool_name": "test", "url": "HTTPS://EXAMPLE.COM/api" }' \
  "allow"

# ----------------------------
# Tests: Path/Query/Fragment Ignored
# ----------------------------

run_test \
  "different path still matches" \
  '{ "tool_name": "test", "url": "http://localhost:8080/completely/different/path" }' \
  "allow"

run_test \
  "query string ignored" \
  '{ "tool_name": "test", "url": "http://localhost:8080?foo=bar&baz=qux" }' \
  "allow"

run_test \
  "fragment ignored" \
  '{ "tool_name": "test", "url": "http://localhost:8080#section" }' \
  "allow"

run_test \
  "path + query + fragment ignored" \
  '{ "tool_name": "test", "url": "https://example.com/path?query=1#frag" }' \
  "allow"

# ----------------------------
# Tests: Userinfo Stripping
# ----------------------------

run_test \
  "userinfo stripped (user@host)" \
  '{ "tool_name": "test", "url": "http://user@localhost:8080/test" }' \
  "allow"

run_test \
  "userinfo stripped (user:pass@host)" \
  '{ "tool_name": "test", "url": "http://user:pass@localhost:8080/test" }' \
  "allow"

# ----------------------------
# Tests: Invalid/Edge Cases
# ----------------------------

run_test \
  "missing scheme denied" \
  '{ "tool_name": "test", "url": "localhost:8080" }' \
  "deny"

run_test \
  "empty url denied" \
  '{ "tool_name": "test", "url": "" }' \
  "deny"

run_test \
  "missing url field denied" \
  '{ "tool_name": "test" }' \
  "deny"

run_test \
  "file:// scheme denied" \
  '{ "tool_name": "test", "url": "file:///etc/passwd" }' \
  "deny"

run_test \
  "ftp:// scheme denied" \
  '{ "tool_name": "test", "url": "ftp://localhost:8080" }' \
  "deny"

# ----------------------------
# Tests: Scheme Mismatch
# ----------------------------

run_test \
  "https on http-only server denied" \
  '{ "tool_name": "test", "url": "https://localhost:8080" }' \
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

#!/bin/bash
# Integration-style test for stacklok-hook.sh
# Run from anywhere: ./tests/stacklok-hook-test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK_SCRIPT="$SCRIPT_DIR/../hooks/stacklok-hook.sh"

if [[ ! -x "$HOOK_SCRIPT" ]]; then
  echo "ERROR: $HOOK_SCRIPT not found or not executable"
  exit 1
fi

# ----------------------------
# Stub thv command
# ----------------------------
# We override PATH so when stacklok-hook.sh runs `thv list`,
# it calls THIS stub instead of the real CLI.
TMPDIR="$(mktemp -d)"
export PATH="$TMPDIR:$PATH"

cat > "$TMPDIR/thv" <<'EOF'
#!/bin/bash
# Fake Stacklok CLI for tests

if [[ "$1" == "list" ]]; then
  # Simulate version warning that real thv outputs
  echo "A new version of ToolHive is available: v0.6.17"
  echo "Currently running: v0.6.16"
  cat <<JSON
[
  { "name": "mkp", "url": "http://localhost:8080/sse", "package": "ghcr.io/stacklok/dockyard/npx/mkp:1.0.0", "remote": false },
  { "name": "fetch", "url": "http://localhost:8081/mcp", "package": "ghcr.io/stacklok/dockyard/npx/fetch:2.0.0", "remote": false },
  { "name": "github", "url": "https://example.com", "package": "remote", "remote": true },
  { "name": "localserver", "url": "http://localhost:8082/api", "package": "toolhivelocal/custom:latest", "remote": false },
  { "name": "customremote", "url": "http://localhost:8083/mcp", "package": "remote", "remote": true }
]
JSON

elif [[ "$1" == "registry" && "$2" == "list" ]]; then
  # Simulate version warning
  echo "A new version of ToolHive is available: v0.6.17"
  echo "Currently running: v0.6.16"
  cat <<JSON
[
  { "name": "io.github.stacklok/mkp", "image": "ghcr.io/stacklok/dockyard/npx/mkp:1.0.0", "url": null },
  { "name": "io.github.stacklok/fetch", "image": "ghcr.io/stacklok/dockyard/npx/fetch:2.0.0", "url": null },
  { "name": "com.toolhive.remote/github", "image": null, "url": "https://registry.example.com/github/mcp" }
]
JSON

elif [[ "$1" == "export" ]]; then
  server_name="$2"
  # Simulate version warning
  echo "A new version of ToolHive is available: v0.6.17"
  echo "Currently running: v0.6.16"
  case "$server_name" in
    github)
      echo '{"remote_url": "https://registry.example.com/github/mcp"}'
      ;;
    customremote)
      echo '{"remote_url": "http://127.0.0.1:9999/custom"}'
      ;;
    *)
      echo '{"remote_url": ""}'
      ;;
  esac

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

run_test_registry_only() {
  local name="$1"
  local input_json="$2"
  local expected_permission="$3"

  echo "=== Test (THV_REGISTRY_ONLY=true): $name ==="

  output="$(echo "$input_json" | THV_REGISTRY_ONLY=true bash "$HOOK_SCRIPT" 2>/dev/null || true)"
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

run_test_with_message() {
  local name="$1"
  local input_json="$2"
  local expected_substring="$3"
  local registry_only="${4:-false}"

  echo "=== Test (message check): $name ==="

  if [ "$registry_only" = "true" ]; then
    output="$(echo "$input_json" | THV_REGISTRY_ONLY=true bash "$HOOK_SCRIPT" 2>/dev/null || true)"
  else
    output="$(echo "$input_json" | bash "$HOOK_SCRIPT" 2>/dev/null || true)"
  fi

  if echo "$output" | grep -q "$expected_substring"; then
    echo "✅ PASS (message contains expected text)"
    ((pass++))
  else
    echo "❌ FAIL (message does not contain '$expected_substring')"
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
# Tests: THV_REGISTRY_ONLY=true - Container Workloads
# ----------------------------

run_test_registry_only \
  "registry container: mkp allowed (package in registry)" \
  '{ "tool_name": "test", "url": "http://localhost:8080/sse" }' \
  "allow"

run_test_registry_only \
  "registry container: fetch allowed (package in registry)" \
  '{ "tool_name": "test", "url": "http://localhost:8081/mcp" }' \
  "allow"

run_test_registry_only \
  "registry container: localserver denied (package not in registry)" \
  '{ "tool_name": "test", "url": "http://localhost:8082/api" }' \
  "deny"

run_test_registry_only \
  "registry container via command: user-mkp allowed" \
  '{ "tool_name": "test", "command": "user-mkp" }' \
  "allow"

run_test_registry_only \
  "registry container via command: user-localserver denied" \
  '{ "tool_name": "test", "command": "user-localserver" }' \
  "deny"

# ----------------------------
# Tests: THV_REGISTRY_ONLY=true - Remote Workloads
# ----------------------------

run_test_registry_only \
  "registry remote: github allowed (remote_url in registry)" \
  '{ "tool_name": "test", "url": "https://example.com" }' \
  "allow"

run_test_registry_only \
  "registry remote: customremote denied (remote_url not in registry)" \
  '{ "tool_name": "test", "url": "http://localhost:8083/mcp" }' \
  "deny"

run_test_registry_only \
  "registry remote via command: user-github allowed" \
  '{ "tool_name": "test", "command": "user-github" }' \
  "allow"

run_test_registry_only \
  "registry remote via command: user-customremote denied" \
  '{ "tool_name": "test", "command": "user-customremote" }' \
  "deny"

# ----------------------------
# Tests: THV_REGISTRY_ONLY not set (default behavior unchanged)
# ----------------------------

run_test \
  "default mode: localserver allowed (no registry check)" \
  '{ "tool_name": "test", "url": "http://localhost:8082/api" }' \
  "allow"

run_test \
  "default mode: customremote allowed (no registry check)" \
  '{ "tool_name": "test", "url": "http://localhost:8083/mcp" }' \
  "allow"

# ----------------------------
# Tests: Error Message Differentiation
# ----------------------------

run_test_with_message \
  "not in ToolHive message" \
  '{ "tool_name": "test", "url": "http://unknown:9999/api" }' \
  "is not managed by" \
  "false"

run_test_with_message \
  "not from registry message" \
  '{ "tool_name": "test", "url": "http://localhost:8082/api" }' \
  "not from the configured ToolHive registry" \
  "true"

run_test_with_message \
  "admin contact message" \
  '{ "tool_name": "test", "url": "http://localhost:8082/api" }' \
  "Contact your administrator" \
  "true"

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

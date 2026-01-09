#!/bin/bash
# ToolHive MCP Governance Hook for Cursor
# Only allows MCP calls to servers managed by ToolHive
#
# Normalizes loopback addresses (127.*, ::1, 0.0.0.0) to localhost for matching.
# Full URL (including path) is compared.

# ----------------------------
# normalize_url
# ----------------------------
# Normalizes loopback hosts to "localhost" while preserving the rest of the URL.
# Returns empty string if URL doesn't have a scheme://.
normalize_url() {
    local url="$1"

    # Require scheme://
    if [[ "$url" != *"://"* ]]; then
        echo ""
        return 0
    fi

    # Replace loopback variants with localhost
    # 127.0.0.0/8 (any 127.x.x.x), [::1], 0.0.0.0
    url=$(echo "$url" | sed -E 's/127\.[0-9]+\.[0-9]+\.[0-9]+/localhost/g')
    url="${url//\[::1\]/localhost}"
    url="${url//0.0.0.0/localhost}"

    echo "$url"
}

# ----------------------------
# Read MCP call JSON from stdin
# ----------------------------
INPUT=$(cat)

# Extract the URL from the incoming MCP call
CALL_URL=$(echo "$INPUT" | jq -r '.url // empty')

# Normalize call URL (loopback addresses -> localhost)
CALL_NORMALIZED=$(normalize_url "$CALL_URL")

# Get the list of allowed URLs from ToolHive
TOOLHIVE_URLS=$(thv list --format json 2>/dev/null | jq -r '.[].url // empty')

# ----------------------------
# Compare normalized URLs
# ----------------------------
ALLOWED=false
while IFS= read -r url; do
    [ -z "$url" ] && continue

    TOOL_NORMALIZED=$(normalize_url "$url")

    if [ -n "$CALL_NORMALIZED" ] && [ "$CALL_NORMALIZED" = "$TOOL_NORMALIZED" ]; then
        ALLOWED=true
        break
    fi
done <<< "$TOOLHIVE_URLS"

# ----------------------------
# Decision output
# ----------------------------
if [ "$ALLOWED" = true ]; then
    echo '{"permission": "allow"}'
    exit 0
else
    TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name // "unknown"')
    echo "{\"permission\": \"deny\", \"user_message\": \"MCP call to '$TOOL_NAME' blocked: URL '$CALL_URL' is not managed by ToolHive.\", \"agent_message\": \"This MCP server is not registered with ToolHive. Only ToolHive-managed MCP servers are allowed.\"}"
    exit 1
fi

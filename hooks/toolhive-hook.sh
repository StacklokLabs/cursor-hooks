#!/bin/bash
# ToolHive MCP Governance Hook for Cursor
# Only allows MCP calls to servers managed by ToolHive
#
# Normalizes loopback addresses (127.*, ::1, 0.0.0.0) to localhost for matching.
# Full URL (including path) is compared.

# ----------------------------
# Logging helper (no-op by default, uncomment to enable)
# ----------------------------
# LOGFILE="$HOME/toolhive-hook.log"
# log() {
#     echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOGFILE"
# }
log() { :; }

log "=== Hook started ==="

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
log "Raw input: $INPUT"

# Extract fields from the incoming MCP call
CALL_URL=$(echo "$INPUT" | jq -r '.url // empty')
COMMAND=$(echo "$INPUT" | jq -r '.command // empty')
log "Extracted CALL_URL: $CALL_URL"
log "Extracted COMMAND: $COMMAND"

# Get ToolHive data
log "Running: thv list --format json"
TOOLHIVE_RAW=$(thv list --format json 2>/dev/null)
log "Raw thv output: $TOOLHIVE_RAW"
# Extract only the JSON array (skip any warning/info lines before it)
TOOLHIVE_JSON=$(echo "$TOOLHIVE_RAW" | sed -n '/^\[/,$p')
log "Extracted JSON: $TOOLHIVE_JSON"
TOOLHIVE_URLS=$(echo "$TOOLHIVE_JSON" | jq -r '.[].url // empty' 2>/dev/null)
TOOLHIVE_NAMES=$(echo "$TOOLHIVE_JSON" | jq -r '.[].name // empty' 2>/dev/null)
log "Extracted TOOLHIVE_URLS: $TOOLHIVE_URLS"
log "Extracted TOOLHIVE_NAMES: $TOOLHIVE_NAMES"

# ----------------------------
# Determine matching strategy
# ----------------------------
ALLOWED=false

# Case 1: URL provided - check against ToolHive URLs
if [ -n "$CALL_URL" ]; then
    log "Mode: URL matching"
    # Normalize if it has a scheme, otherwise use as-is
    if [[ "$CALL_URL" == *"://"* ]]; then
        CALL_NORMALIZED=$(normalize_url "$CALL_URL")
    else
        CALL_NORMALIZED="$CALL_URL"
    fi
    log "Normalized CALL_URL: $CALL_NORMALIZED"

    while IFS= read -r url; do
        [ -z "$url" ] && continue
        TOOL_NORMALIZED=$(normalize_url "$url")
        log "Comparing: '$CALL_NORMALIZED' vs '$TOOL_NORMALIZED' (raw: '$url')"
        if [ -n "$CALL_NORMALIZED" ] && [ "$CALL_NORMALIZED" = "$TOOL_NORMALIZED" ]; then
            log "URL MATCH FOUND!"
            ALLOWED=true
            break
        fi
    done <<< "$TOOLHIVE_URLS"

# Case 2: command starts with "user-" - extract name and check against ToolHive names
elif [[ "$COMMAND" == user-* ]]; then
    log "Mode: user-XXX matching"
    SERVER_NAME="${COMMAND#user-}"
    log "Extracted server name: $SERVER_NAME"

    while IFS= read -r name; do
        [ -z "$name" ] && continue
        log "Comparing: '$SERVER_NAME' vs '$name'"
        if [ "$SERVER_NAME" = "$name" ]; then
            log "SERVER NAME MATCH FOUND!"
            ALLOWED=true
            break
        fi
    done <<< "$TOOLHIVE_NAMES"

# Case 3: command exists but no "user-" prefix - allow
elif [ -n "$COMMAND" ]; then
    log "Mode: plain command (no user- prefix) - allowing"
    ALLOWED=true

else
    log "Mode: no URL and no command - denying"
fi

log "Matching complete. ALLOWED=$ALLOWED"

# ----------------------------
# Decision output
# ----------------------------
if [ "$ALLOWED" = true ]; then
    OUTPUT='{"permission": "allow"}'
    log "Decision: ALLOW"
    log "Output: $OUTPUT"
    log "=== Hook finished ==="
    echo "$OUTPUT"
    exit 0
else
    TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name // "unknown"')
    if [ -n "$COMMAND" ]; then
        OUTPUT="{\"permission\": \"deny\", \"user_message\": \"MCP call to '$TOOL_NAME' blocked: server '$COMMAND' is not managed by ToolHive.\", \"agent_message\": \"This MCP server is not registered with ToolHive. Only ToolHive-managed MCP servers are allowed.\"}"
    else
        OUTPUT="{\"permission\": \"deny\", \"user_message\": \"MCP call to '$TOOL_NAME' blocked: URL '$CALL_URL' is not managed by ToolHive.\", \"agent_message\": \"This MCP server is not registered with ToolHive. Only ToolHive-managed MCP servers are allowed.\"}"
    fi
    log "Decision: DENY"
    log "Output: $OUTPUT"
    log "=== Hook finished ==="
    echo "$OUTPUT"
    exit 1
fi

#!/bin/bash
# Stacklok MCP Governance Hook for Cursor
# Only allows MCP calls to servers managed by Stacklok
#
# Normalizes loopback addresses (127.*, ::1, 0.0.0.0) to localhost for matching.
# Full URL (including path) is compared.

# ----------------------------
# Logging helper (no-op by default, uncomment to enable)
# ----------------------------
# LOGFILE="$HOME/stacklok-hook.log"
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
# check_registry_match
# ----------------------------
# When THV_REGISTRY_ONLY=true, validates that a workload comes from the registry.
# Args: $1 = workload name, $2 = workload package, $3 = is_remote (true/false)
# Returns: 0 if registry match found, 1 if not
check_registry_match() {
    local workload_name="$1"
    local workload_package="$2"
    local is_remote="$3"

    log "check_registry_match: name=$workload_name, package=$workload_package, remote=$is_remote"

    # Fetch registry data (handle warning messages)
    local registry_raw
    registry_raw=$(thv registry list --format json 2>/dev/null)
    local registry_json
    registry_json=$(echo "$registry_raw" | sed -n '/^\[/,$p')
    log "Registry JSON: $registry_json"

    if [ "$is_remote" = "true" ] || [ "$workload_package" = "remote" ]; then
        # Remote workload: get actual URL via thv export
        log "Remote workload - fetching remote_url via export"
        local export_raw
        export_raw=$(thv export "$workload_name" /dev/stdout 2>/dev/null)
        # Handle warning messages - extract JSON object
        local export_json
        export_json=$(echo "$export_raw" | sed -n '/^{/,$p')
        local remote_url
        remote_url=$(echo "$export_json" | jq -r '.remote_url // empty')
        log "Remote URL from export: $remote_url"

        # Check against registry urls
        local registry_urls
        registry_urls=$(echo "$registry_json" | jq -r '.[].url // empty' 2>/dev/null)

        while IFS= read -r reg_url; do
            [ -z "$reg_url" ] && continue
            log "Comparing remote_url '$remote_url' vs registry url '$reg_url'"
            if [ "$remote_url" = "$reg_url" ]; then
                log "Registry match found (remote URL)"
                return 0
            fi
        done <<< "$registry_urls"
    else
        # Container workload: compare package to registry images
        log "Container workload - comparing package to registry images"
        local registry_images
        registry_images=$(echo "$registry_json" | jq -r '.[].image // empty' 2>/dev/null)

        while IFS= read -r reg_image; do
            [ -z "$reg_image" ] && continue
            log "Comparing package '$workload_package' vs registry image '$reg_image'"
            if [ "$workload_package" = "$reg_image" ]; then
                log "Registry match found (container image)"
                return 0
            fi
        done <<< "$registry_images"
    fi

    log "No registry match found"
    return 1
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
REGISTRY_DENIED=false  # Track if denial is due to registry check
MATCHED_NAME=""
MATCHED_PACKAGE=""
MATCHED_REMOTE=""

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

    idx=0
    while IFS= read -r url; do
        [ -z "$url" ] && continue
        TOOL_NORMALIZED=$(normalize_url "$url")
        log "Comparing: '$CALL_NORMALIZED' vs '$TOOL_NORMALIZED' (raw: '$url')"
        if [ -n "$CALL_NORMALIZED" ] && [ "$CALL_NORMALIZED" = "$TOOL_NORMALIZED" ]; then
            log "URL MATCH FOUND!"
            ALLOWED=true
            # Capture matched workload details for registry check
            MATCHED_NAME=$(echo "$TOOLHIVE_JSON" | jq -r ".[$idx].name")
            MATCHED_PACKAGE=$(echo "$TOOLHIVE_JSON" | jq -r ".[$idx].package")
            MATCHED_REMOTE=$(echo "$TOOLHIVE_JSON" | jq -r ".[$idx].remote // false")
            log "Matched workload: name=$MATCHED_NAME, package=$MATCHED_PACKAGE, remote=$MATCHED_REMOTE"
            break
        fi
        ((idx++))
    done <<< "$TOOLHIVE_URLS"

    # Registry-only validation
    if [ "$ALLOWED" = true ] && [ "${THV_REGISTRY_ONLY:-false}" = "true" ]; then
        log "Registry-only mode: checking if workload is from registry"
        if ! check_registry_match "$MATCHED_NAME" "$MATCHED_PACKAGE" "$MATCHED_REMOTE"; then
            log "Registry check FAILED: workload not from registry"
            ALLOWED=false
            REGISTRY_DENIED=true
        fi
    fi

# Case 2: command starts with "user-" - extract name and check against ToolHive names
elif [[ "$COMMAND" == user-* ]]; then
    log "Mode: user-XXX matching"
    SERVER_NAME="${COMMAND#user-}"
    log "Extracted server name: $SERVER_NAME"

    idx=0
    while IFS= read -r name; do
        [ -z "$name" ] && continue
        log "Comparing: '$SERVER_NAME' vs '$name'"
        if [ "$SERVER_NAME" = "$name" ]; then
            log "SERVER NAME MATCH FOUND!"
            ALLOWED=true
            MATCHED_NAME="$name"
            MATCHED_PACKAGE=$(echo "$TOOLHIVE_JSON" | jq -r ".[$idx].package")
            MATCHED_REMOTE=$(echo "$TOOLHIVE_JSON" | jq -r ".[$idx].remote // false")
            log "Matched workload: name=$MATCHED_NAME, package=$MATCHED_PACKAGE, remote=$MATCHED_REMOTE"
            break
        fi
        ((idx++))
    done <<< "$TOOLHIVE_NAMES"

    # Registry-only validation
    if [ "$ALLOWED" = true ] && [ "${THV_REGISTRY_ONLY:-false}" = "true" ]; then
        log "Registry-only mode: checking if workload is from registry"
        if ! check_registry_match "$MATCHED_NAME" "$MATCHED_PACKAGE" "$MATCHED_REMOTE"; then
            log "Registry check FAILED: workload not from registry"
            ALLOWED=false
            REGISTRY_DENIED=true
        fi
    fi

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
    if [ "$REGISTRY_DENIED" = true ]; then
        # Workload is in ToolHive but not from registry
        if [ -n "$COMMAND" ]; then
            OUTPUT="{\"permission\": \"deny\", \"user_message\": \"MCP call to '$TOOL_NAME' blocked: server '$COMMAND' is not from Stacklok's ToolHive registry. Contact your administrator to add '$MATCHED_NAME' to the approved registry.\", \"agent_message\": \"This MCP server is managed by ToolHive but is not from the official registry. Only registry-sourced servers are allowed when THV_REGISTRY_ONLY is enabled.\"}"
        else
            OUTPUT="{\"permission\": \"deny\", \"user_message\": \"MCP call to '$TOOL_NAME' blocked: server at '$CALL_URL' is not from Stacklok's ToolHive registry. Contact your administrator to add '$MATCHED_NAME' to the approved registry.\", \"agent_message\": \"This MCP server is managed by ToolHive but is not from the official registry. Only registry-sourced servers are allowed when THV_REGISTRY_ONLY is enabled.\"}"
        fi
    elif [ -n "$COMMAND" ]; then
        OUTPUT="{\"permission\": \"deny\", \"user_message\": \"MCP call to '$TOOL_NAME' blocked: server '$COMMAND' is not managed by Stacklok's ToolHive.\", \"agent_message\": \"This MCP server is not registered with ToolHive. Only ToolHive-managed MCP servers are allowed.\"}"
    else
        OUTPUT="{\"permission\": \"deny\", \"user_message\": \"MCP call to '$TOOL_NAME' blocked: URL '$CALL_URL' is not managed by Stacklok's ToolHive.\", \"agent_message\": \"This MCP server is not registered with ToolHive. Only ToolHive-managed MCP servers are allowed.\"}"
    fi
    log "Decision: DENY"
    log "Output: $OUTPUT"
    log "=== Hook finished ==="
    echo "$OUTPUT"
    exit 1
fi

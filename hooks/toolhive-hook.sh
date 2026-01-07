#!/bin/bash
# ToolHive MCP Governance Hook for Cursor
# Only allows MCP calls to servers managed by ToolHive
#
# It compares *normalized origins* (scheme://host[:port]) so that:
#   - http://127.0.0.1:8080/... matches http://localhost:8080/...
#   - http://[::1]:8080 matches http://localhost:8080


# ----------------------------
# normalize_origin
# ----------------------------
# Takes an input URL and returns a canonical "origin" string:
#   scheme://host[:port]
#
# Normalizations performed:
#   1) Lowercase scheme + host (HTTP://LOCALHOST -> http://localhost)
#   2) Strip any userinfo: user:pass@host -> host
#   3) Ignore path/query/fragment (we only compare origin)
#   4) Normalize loopback hosts to "localhost":
#        - 127.0.0.0/8 (127.*)
#        - ::1 (IPv6 loopback)
#        - localhost
#        - 0.0.0.0 (OPTIONAL; treated as localhost here)
#   5) Drop default ports:
#        - http:80
#        - https:443
#
# If the URL is missing scheme:// or can't be parsed, returns empty string.
normalize_origin() {
    local input="$1"

    # Remove CR/LF if present (sometimes JSON payloads include them)
    input="${input//$'\r'/}"
    input="${input//$'\n'/}"

    # Require scheme://... (we don't try to guess schemes)
    local scheme rest
    scheme="${input%%://*}"
    rest="${input#*://}"
    if [[ "$scheme" == "$input" || -z "$scheme" || -z "$rest" ]]; then
        echo ""
        return 0
    fi

    # Lowercase the scheme (HTTP -> http)
    scheme="$(printf '%s' "$scheme" | tr '[:upper:]' '[:lower:]')"

    # Strip userinfo if present: user:pass@host:port -> host:port
    # If there's no '@', this is a no-op.
    rest="${rest#*@}"

    # Authority is the part before the first '/', '?', or '#'
    local authority="${rest%%/*}"
    authority="${authority%%\?*}"
    authority="${authority%%\#*}"

    local host port

    if [[ "$authority" == \[*\]* ]]; then
        # Bracketed IPv6 literal:
        #   [::1]:8080
        #   [fe80::1]
        #
        # host = inside brackets, port = optional :PORT after bracket
        host="${authority%%]*}"
        host="${host#\[}"
        local after="${authority#*]}"
        if [[ "$after" == :* ]]; then
            port="${after#:}"
        else
            port=""
        fi
    else
        # Hostname/IPv4:
        #   localhost:8080
        #   127.0.0.1:8080
        #   example.com
        host="${authority%%:*}"
        if [[ "$authority" == *:* ]]; then
            port="${authority#*:}"
        else
            port=""
        fi
    fi

    # Lowercase host for canonical form
    host="$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')"

    # Normalize loopback-ish hosts to localhost
    # NOTE: 0.0.0.0 is often used as "bind all interfaces"; if you do NOT want
    # it treated as localhost, remove the "$host" == "0.0.0.0" check below.
    if [[ "$host" == "localhost" || "$host" == "::1" || "$host" == "0.0.0.0" || "$host" =~ ^127\. ]]; then
        host="localhost"
    fi

    # Drop default ports so http://localhost and http://localhost:80 compare equal
    if [[ "$scheme" == "http" && "$port" == "80" ]] || [[ "$scheme" == "https" && "$port" == "443" ]]; then
        port=""
    fi

    # Build normalized origin
    if [[ -n "$port" ]]; then
        echo "${scheme}://${host}:${port}"
    else
        echo "${scheme}://${host}"
    fi
}

# ----------------------------
# Read MCP call JSON from stdin
# ----------------------------
INPUT=$(cat)

# Extract the URL from the incoming MCP call
CALL_URL=$(echo "$INPUT" | jq -r '.url // empty')

# Normalize call URL to origin (scheme://host[:port])
CALL_ORIGIN=$(normalize_origin "$CALL_URL")

# Get the list of allowed URLs from ToolHive (raw list, one per line)
TOOLHIVE_URLS=$(thv list --format json 2>/dev/null | jq -r '.[].url // empty')

# ----------------------------
# Compare normalized origins
# ----------------------------
# We compare *origin only* (not path). This avoids mismatches like:
#   http://127.0.0.1:8080/mcp vs http://localhost:8080
# If you *need* path-level matching, we'd change normalize_origin to keep path too.
ALLOWED=false
while IFS= read -r url; do
    [ -z "$url" ] && continue

    TOOL_ORIGIN=$(normalize_origin "$url")

    if [ -n "$CALL_ORIGIN" ] && [ "$CALL_ORIGIN" = "$TOOL_ORIGIN" ]; then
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

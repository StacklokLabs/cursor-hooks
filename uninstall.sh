#!/bin/bash
# Uninstall ToolHive MCP governance hook for Cursor
set -euo pipefail

HOOK_NAME="stacklok-hook.sh"

CURSOR_DIR="$HOME/.cursor"
HOOKS_DIR="$CURSOR_DIR/hooks"
HOOKS_JSON="$CURSOR_DIR/hooks.json"
HOOK_TARGET="$HOOKS_DIR/$HOOK_NAME"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo "Uninstalling Stacklok MCP governance hook..."
echo

# Remove hook script
if [[ -f "$HOOK_TARGET" ]]; then
    rm "$HOOK_TARGET"
    echo "Removed: $HOOK_TARGET"
else
    echo -e "${YELLOW}Hook script not found at $HOOK_TARGET${NC}"
fi

# Update hooks.json to remove our hook
if [[ -f "$HOOKS_JSON" ]]; then
    if command -v jq &> /dev/null; then
        EXISTING=$(cat "$HOOKS_JSON")

        # Remove our hook from beforeMCPExecution array (use contains() to match with or without env var prefix)
        UPDATED=$(echo "$EXISTING" | jq "del(.hooks.beforeMCPExecution[] | select(.command | contains(\"$HOOK_TARGET\")))")

        # Check if beforeMCPExecution is now empty and remove it
        if echo "$UPDATED" | jq -e '.hooks.beforeMCPExecution == []' > /dev/null 2>&1; then
            UPDATED=$(echo "$UPDATED" | jq 'del(.hooks.beforeMCPExecution)')
        fi

        # Check if hooks object is now empty
        if echo "$UPDATED" | jq -e '.hooks == {}' > /dev/null 2>&1; then
            rm "$HOOKS_JSON"
            echo "Removed empty: $HOOKS_JSON"
        else
            echo "$UPDATED" > "$HOOKS_JSON"
            echo "Updated: $HOOKS_JSON"
        fi
    else
        echo -e "${YELLOW}Warning: jq not found, cannot update $HOOKS_JSON${NC}"
        echo "Please manually remove the stacklok-hook entry from $HOOKS_JSON"
    fi
else
    echo "No hooks.json found at $HOOKS_JSON"
fi

# Clean up empty hooks directory
if [[ -d "$HOOKS_DIR" ]] && [[ -z "$(ls -A "$HOOKS_DIR")" ]]; then
    rmdir "$HOOKS_DIR"
    echo "Removed empty directory: $HOOKS_DIR"
fi

echo
echo -e "${GREEN}Uninstallation complete!${NC}"
echo
echo "Restart Cursor to apply changes."

#!/bin/bash
# Install ToolHive MCP governance hook for Cursor
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK_SOURCE="$SCRIPT_DIR/hooks/toolhive-hook.sh"
HOOK_NAME="toolhive-hook.sh"

CURSOR_DIR="$HOME/.cursor"
HOOKS_DIR="$CURSOR_DIR/hooks"
HOOKS_JSON="$CURSOR_DIR/hooks.json"
HOOK_TARGET="$HOOKS_DIR/$HOOK_NAME"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo "Installing ToolHive MCP governance hook for Cursor..."
echo

# Check dependencies
check_dependency() {
    if ! command -v "$1" &> /dev/null; then
        echo -e "${RED}Error: '$1' is required but not installed.${NC}"
        echo "$2"
        exit 1
    fi
}

check_dependency "jq" "Install with: brew install jq (macOS) or apt install jq (Linux)"
check_dependency "thv" "Install ToolHive from: https://github.com/stacklok/toolhive"

echo -e "${GREEN}Dependencies OK${NC}"

# Verify source hook exists
if [[ ! -f "$HOOK_SOURCE" ]]; then
    echo -e "${RED}Error: Hook script not found at $HOOK_SOURCE${NC}"
    exit 1
fi

# Create hooks directory
mkdir -p "$HOOKS_DIR"

# Copy hook script
cp "$HOOK_SOURCE" "$HOOK_TARGET"
chmod +x "$HOOK_TARGET"
echo "Installed hook: $HOOK_TARGET"

# Create or merge hooks.json
HOOK_ENTRY="{\"command\": \"$HOOK_TARGET\"}"

if [[ -f "$HOOKS_JSON" ]]; then
    # File exists - merge our hook
    EXISTING=$(cat "$HOOKS_JSON")

    # Check if beforeMCPExecution already has our hook
    if echo "$EXISTING" | jq -e ".hooks.beforeMCPExecution[] | select(.command == \"$HOOK_TARGET\")" > /dev/null 2>&1; then
        echo -e "${YELLOW}Hook already configured in $HOOKS_JSON$. Please remove the current hook and reinstall.${NC}"
    else
        # Add our hook to beforeMCPExecution array (create array if needed)
        UPDATED=$(echo "$EXISTING" | jq ".hooks.beforeMCPExecution = (.hooks.beforeMCPExecution // []) + [$HOOK_ENTRY]")
        echo "$UPDATED" > "$HOOKS_JSON"
        echo "Updated: $HOOKS_JSON"
    fi
else
    # Create new hooks.json
    cat > "$HOOKS_JSON" << EOF
{
  "version": 1,
  "hooks": {
    "beforeMCPExecution": [
      {"command": "$HOOK_TARGET"}
    ]
  }
}
EOF
    echo "Created: $HOOKS_JSON"
fi

echo
echo -e "${GREEN}Installation complete!${NC}"
echo
echo "Next steps:"
echo "  1. Restart Cursor"
echo "  2. Open Settings > Hooks to verify the hook is registered"
echo "  3. MCP calls will now be validated against ToolHive"

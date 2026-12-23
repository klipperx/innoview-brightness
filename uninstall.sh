#!/bin/zsh
# Removes the login helper and its files for the current user.
ID=local.innoview-brightness
launchctl bootout "gui/$UID/$ID" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$ID.plist" "$HOME/Library/Logs/innoview-brightness.log" \
      "$HOME/Library/Application Support/innoview-brightness/innoview-brightness"
rmdir "$HOME/Library/Application Support/innoview-brightness" 2>/dev/null
echo "Uninstalled."

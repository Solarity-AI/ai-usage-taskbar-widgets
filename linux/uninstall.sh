#!/usr/bin/env sh
# Disables and removes the AI Usage GNOME Shell extension and its settings and history.
uuid=aiusage@solarity-ai
gnome-extensions disable "$uuid" 2>/dev/null || true
# install.sh may have added the uuid to the enabled list itself (when GNOME couldn't enable it yet): take it out.
list=$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null || true)
case "$list" in
  *"'$uuid'"*)
    new=$(printf '%s' "$list" | sed "s/'aiusage@solarity-ai'//; s/\[, */[/; s/, *, */, /; s/, *\]/]/")
    [ "$new" = "[]" ] && new="@as []"
    gsettings set org.gnome.shell enabled-extensions "$new" 2>/dev/null || true ;;
esac
rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/$uuid" "${XDG_CONFIG_HOME:-$HOME/.config}/aiusage"
printf '\033[32m✅ AI Usage removed.\033[0m\n'

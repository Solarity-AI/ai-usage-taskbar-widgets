#!/usr/bin/env sh
# Runs linux/install.sh against fake gnome-shell, gnome-extensions and gsettings in a temporary home.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); fails=0
mkdir -p "$tmp/bin"
check() { if printf '%s' "$2" | grep -q "$3"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
fake() {   # fake <state> <enable exit code> <gnome-shell version>
  printf '#!/bin/sh\ncase "$1" in info) echo "  State: %s";; enable) exit %s;; esac\n' "$1" "$2" > "$tmp/bin/gnome-extensions"
  printf '#!/bin/sh\necho "GNOME Shell %s"\n' "$3" > "$tmp/bin/gnome-shell"
  printf '#!/bin/sh\nf=%s/gsettings.txt\ncase "$1" in get) cat "$f" 2>/dev/null || echo "@as []";; set) echo "$4" > "$f";; esac\n' "$tmp" > "$tmp/bin/gsettings"
  chmod +x "$tmp/bin/"*
}
run() { HOME=$tmp XDG_DATA_HOME=$tmp/share PATH="$tmp/bin:$PATH" sh "$here/install.sh" 2>&1; }
ext=$tmp/share/gnome-shell/extensions/aiusage@solarity-ai

fake INITIALIZED 0 46.2
out=$(run)
check "first install says Enabled" "$out" "Enabled"
check "GNOME 46 gets the ES-module source" "$(cat "$ext/extension.js")" "^import GLib from"
fake ACTIVE 0 46.2
out=$(run)
check "reinstall while active asks for a log-out" "$out" "Log out and back in to load the new version"

# #110: GNOME 42-44 load only legacy modules.
rm -rf "$tmp/share"
fake "" 1 42.9
out=$(run)
check "GNOME 42 converts the extension" "$out" "Converted for GNOME 42"
check "GNOME 42 copy defines init()" "$(cat "$ext/extension.js")" "^function init()"
check "GNOME 42 copy has no import lines" "$(grep -c '^import ' "$ext/extension.js")" "^0$"
check "a new extension is added to the enabled list" "$(cat "$tmp/gsettings.txt")" "\['aiusage@solarity-ai'\]"
echo "['other-extension@example.test']" > "$tmp/gsettings.txt"; rm -rf "$tmp/share"
out=$(run)
check "the enabled list keeps other extensions" "$(cat "$tmp/gsettings.txt")" "\['other-extension@example.test', 'aiusage@solarity-ai'\]"
check "it says to log out once" "$out" "Log out and back in once"
fake "" 1 41.0
out=$(run)
check "GNOME 41 is refused" "$out" "too old"

# TC-305: GNOME refuses an extension whose metadata doesn't list its version; don't claim success there.
fake "" 0 50.1
out=$(run)
check "GNOME newer than metadata is refused" "$out" "newer than this AI Usage version supports"

# TC-306: GNOME keeps the module it loaded in every state after a disable (INACTIVE on 45+, DISABLED on 42-44).
for st in INACTIVE DISABLED ERROR; do
  fake "$st" 0 46.2
  out=$(run)
  check "reinstall in state $st asks for a log-out" "$out" "Log out and back in to load the new version"
done

# QA-12: a failed legacy conversion leaves the working install in place instead of an empty folder.
rm -rf "$tmp/share"
fake INITIALIZED 0 46.2
run >/dev/null
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/gjs"; chmod +x "$tmp/bin/gjs"
fake ACTIVE 0 42.9
run >/dev/null
check "QA-12 a failed conversion keeps the installed copy" "$(cat "$ext/extension.js" 2>/dev/null)" "^import GLib from"
rm -f "$tmp/bin/gjs"

# TC-307: uninstall takes the uuid out of the enabled list that install.sh may have written.
echo "['other-extension@example.test', 'aiusage@solarity-ai']" > "$tmp/gsettings.txt"
HOME=$tmp XDG_DATA_HOME=$tmp/share PATH="$tmp/bin:$PATH" sh "$here/uninstall.sh" >/dev/null 2>&1
check "uninstall keeps other extensions only" "$(cat "$tmp/gsettings.txt")" "^\['other-extension@example.test'\]$"
check "uninstall removes the extension folder" "$([ -d "$ext" ] && echo kept || echo gone)" "gone"

rm -rf "$tmp"
echo "$fails failed"
[ "$fails" -eq 0 ]

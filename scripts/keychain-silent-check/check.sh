#!/bin/bash
# #404: shows, against a real login-style keychain, that a headless command gets "macOS needs your OK" and not a prompt
# for an item it isn't trusted for. The keychain is a throwaway file with dummy items, in a throwaway home.
#
# Creating a keychain also adds it to the user's search list, so everything runs with HOME set to the throwaway home and
# in a sandbox that can't read or write your keychains, can't write your Library and can't reach the preferences
# service. If the sandbox doesn't hold, it stops before making anything.
set -euo pipefail
cd "$(dirname "$0")/../.."
LIBRARY="$(cd ~/Library && pwd -P)"
SCRATCH="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/keychain-silent-check.XXXXXX")" && pwd -P)"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/Library/Preferences" "$SCRATCH/Library/Keychains"

swiftc -suppress-warnings -o "$SCRATCH/setup" scripts/keychain-silent-check/main.swift Sources/Familiar/Shared/Configuration/KeychainItems.swift
swiftc -suppress-warnings -o "$SCRATCH/reader" scripts/keychain-silent-check/main.swift Sources/Familiar/Shared/Configuration/KeychainItems.swift
codesign -f -s - -i check.setup "$SCRATCH/setup" 2>/dev/null
codesign -f -s - -i check.reader "$SCRATCH/reader" 2>/dev/null

cat > "$SCRATCH/sandbox.sb" <<SB
(version 1)
(allow default)
(deny file-write* (subpath "$LIBRARY") (subpath "/Library"))
(deny file-read* file-write* (subpath "$LIBRARY/Keychains") (literal "$LIBRARY/Preferences/com.apple.security.plist"))
(deny mach-lookup (global-name-prefix "com.apple.cfprefsd"))
SB
boxed() { env HOME="$SCRATCH" /usr/bin/sandbox-exec -f "$SCRATCH/sandbox.sb" "$@"; }

# The sandbox must hold, and the keychain preferences must be the throwaway home's own, before anything is made.
if boxed /bin/ls "$LIBRARY/Keychains" >/dev/null 2>&1; then echo "STOP: the sandbox lets your keychains be read"; exit 3; fi
if boxed /usr/bin/touch "$LIBRARY/Preferences/.keychain-silent-check" 2>/dev/null; then
  rm -f "$LIBRARY/Preferences/.keychain-silent-check"; echo "STOP: the sandbox lets your Library be written"; exit 3
fi
PREFS="$SCRATCH/Library/Preferences/com.apple.security.plist"
plutil -create xml1 "$PREFS"
plutil -insert DLDBSearchList -json '[{"DbName":"/tmp/marker.keychain","GUID":"{87191ca0-0fc9-11d4-849a-000502b52122}","SubserviceId":0,"SubserviceType":6}]' "$PREFS"
case "$(boxed /usr/bin/security list-keychains -d user)" in
  *marker.keychain*) rm "$PREFS" ;;
  *) echo "STOP: keychain preferences don't come from the throwaway home"; exit 3 ;;
esac

before="$(security list-keychains -d user; security default-keychain -d user)"
boxed "$SCRATCH/setup" setup "$SCRATCH/dummy.keychain" && rc=0 || rc=$?
if [ "$rc" = 0 ]; then boxed "$SCRATCH/reader" read "$SCRATCH/dummy.keychain" && rc=0 || rc=$?; fi
after="$(security list-keychains -d user; security default-keychain -d user)"
if [ "$before" = "$after" ]; then echo "your search list and default keychain: unchanged"; else echo "STOP: your search list or default keychain changed"; rc=4; fi
echo "rc $rc"
exit "$rc"

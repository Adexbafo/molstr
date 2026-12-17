#!/usr/bin/env bash
# Run from a built bundle in its permanent location. No sudo, networking or
# copying of account data; the generated launcher points to this exact bundle.
set -euo pipefail
bundle=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
if [[ ! -x "$bundle/molstr" || ! -f "$bundle/data/molstr.png" ]]; then
  printf '%s\n' 'Run install-launcher.sh from a complete built MolStr bundle.' >&2
  exit 1
fi
# Desktop Exec uses double quotes with its own escaping, not shell syntax.
# Quote backslash, quote, dollar and backtick; %% is a literal percent sign.
exec_path=${bundle//\\/\\\\}
exec_path=${exec_path//\"/\\\"}
exec_path=${exec_path//\$/\\\$}
exec_path=${exec_path//\`/\\\`}
# Desktop string-value escaping is applied before Exec argument unquoting.
exec_path=${exec_path//\\/\\\\}
exec_path=${exec_path//%/%%}
if [[ "$bundle" == *$'\n'* || "$bundle" == *$'\r'* ]]; then
  printf '%s\n' 'Bundle path must not contain newlines.' >&2
  exit 1
fi
data_home=${XDG_DATA_HOME:-"$HOME/.local/share"}
applications="$data_home/applications"
icons="$data_home/icons/hicolor/512x512/apps"
mkdir -p -- "$applications" "$icons"
install -m 644 -- "$bundle/data/molstr.png" "$icons/com.rizful.molstr.png"
launcher="$applications/com.rizful.molstr.desktop"
cat > "$launcher" <<DESKTOP
[Desktop Entry]
Type=Application
Name=MolStr
Comment=Privacy-focused Nostr client with user-controlled relays and optional Tor routing
Exec="$exec_path/molstr"
Icon=com.rizful.molstr
Terminal=false
Categories=Network;InstantMessaging;
Keywords=Nostr;Privacy;Tor;Relays;
StartupNotify=true
StartupWMClass=com.rizful.molstr
DESKTOP
chmod 644 -- "$launcher"
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$applications" || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -f -t "$data_home/icons/hicolor" >/dev/null 2>&1 || true
fi
printf 'Installed MolStr launcher: %s\nKeep the complete bundle at: %s\n' "$launcher" "$bundle"

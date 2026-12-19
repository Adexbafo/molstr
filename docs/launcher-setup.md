# MolStr launcher icons

The existing purple M artwork is reused; no new brand identity is introduced.

## Android

Legacy density-specific launcher PNGs remain in place. Adaptive icons use the
already-padded foreground without a second inset. Android 13+ also receives a
monochrome vector for launchers that support themed icons. Both regular and
round launcher references use MolStr's icon, and labels identify the build channel: MolStr Dev (debug), MolStr Profile
(profile), and MolStr (release). See [Android build channels](android-build-channels.md).

Update only an installation with the matching package ID and compatible
certificate. New debug builds install alongside the legacy app, not over it;
never uninstall the legacy app or clear its data to bypass a signing conflict. Some launchers retain an old icon
until the launcher or device restarts. Do not uninstall or clear app data to
refresh an icon. Themed icons are controlled by the launcher, not MolStr.

## Linux

The runner embeds MolStr's existing 512px artwork as a GLib resource. Direct
bundle launches can therefore show a window icon without an icon theme install.
Wayland task switchers/menu integration additionally depend on the desktop entry
matching the application ID `com.rizful.molstr`.

The build bundles a desktop-entry template, icon, and opt-in local installer.
Building does not install anything into your personal application menu.

After a successful Linux build, copy the **whole bundle** to the permanent
location from which you want to run it. For example, from the repository:

```fish
mkdir -p ~/Applications/MolStr
cp -a build/linux/x64/release/bundle/. ~/Applications/MolStr/
bash ~/Applications/MolStr/install-launcher.sh
```

Then launch **MolStr** from the application menu. The installer:

- Requires no sudo and makes no network request.
- Installs only a per-user desktop entry and icon under
  `$XDG_DATA_HOME` (normally `~/.local/share`).
- Points the desktop entry to that exact absolute bundle location.
- Does not read, migrate or remove keys, settings or payment journals.

If you move the bundle, run its installer again from the new location. Close an
old running candidate before starting the newly installed one; do not run two
candidates concurrently against the same local state. Package/distribution-wide
installation remains separate release work.

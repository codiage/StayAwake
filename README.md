# StayAwake

A lightweight native macOS menu bar app written in Swift (Apple Silicon `arm64`) that manages `pmset -a disablesleep 1/0` — preventing `Clamshell Sleep` on MacBooks when an external monitor turns off, enters standby, or drops DisplayPort HPD.

## Features
- **Fixed-width menu bar icon:** shield with bolt (`SleepDisabled = 1`, 24/7 awake mode) / moon (`SleepDisabled = 0`, normal sleep).
- **One-click passwordless toggle** via a restricted `sudoers` rule scoped strictly to `/usr/bin/pmset -a disablesleep 1/0`.
- **Watchdog mode:** checks `pmset -g` every 30 seconds and on startup, automatically restoring `SleepDisabled = 1` if anything resets it.
- **Battery guard (< 15%):** automatically re-enables sleep (`SleepDisabled = 0`) when running on battery below 15%, and restores `1` once AC power returns.
- **Built-in GitHub auto-updater:** checks for new releases every 24 hours (with a manual "Check for Updates" button in the menu) and updates the app bundle in place.
- **Launch at login** via `LaunchAgent` (toggleable from the menu).
- **Safe quit:** quitting StayAwake preserves the current `SleepDisabled` state.

## Installation (Apple Silicon, macOS 13+)

### Option 1: Download prebuilt release
1. Download the latest `StayAwake-*-macos-arm64.zip` from [Releases](https://github.com/codiage/StayAwake/releases/latest), unzip it, and move `StayAwake.app` to `/Applications`.
2. Remove the quarantine attribute (ad-hoc signed binary):
   ```bash
   xattr -dr com.apple.quarantine /Applications/StayAwake.app
   ```
3. Grant passwordless `sudo` access strictly for `pmset -a disablesleep 1/0`:
   ```bash
   printf 'Cmnd_Alias PMSET_STAYAWAKE = /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0\n%%admin ALL=(ALL) NOPASSWD: PMSET_STAYAWAKE\n' | sudo tee /etc/sudoers.d/stayawake_pmset >/dev/null
   sudo chmod 0440 /etc/sudoers.d/stayawake_pmset
   ```
4. Launch `StayAwake` from `/Applications`. Future updates will be fetched automatically from GitHub Releases.

### Option 2: Build and install from source
Requires Apple Silicon (`arm64`), macOS 13+, and Xcode Command Line Tools (`swiftc`).

```bash
git clone https://github.com/codiage/StayAwake.git
cd StayAwake
./install.sh
```

## Creating a New Release
```bash
git tag v1.2.0
git push origin v1.2.0
```
GitHub Actions automatically builds the `arm64` archive and publishes a new GitHub Release.

## Uninstall
```bash
pkill -x StayAwake || true
rm -rf /Applications/StayAwake.app ~/Applications/StayAwake.app ~/Library/LaunchAgents/com.eugene.stayawake.plist
sudo rm -f /etc/sudoers.d/stayawake_pmset
sudo pmset -a disablesleep 0
```

## License
[MIT](LICENSE)

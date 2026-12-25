# Building and Releasing Uptime

This guide covers local builds, versioning, and how releases are produced. For a quick start, see the [README](../README.md#building-from-source).

## Automated releases (recommended)

Releases are built by GitHub Actions ([`.github/workflows/release.yml`](../.github/workflows/release.yml)). To release, push a version tag:

```sh
git tag v0.1.0-alpha.5
git push origin v0.1.0-alpha.5
```

(or create the release from GitHub's **Releases → Draft a new release** page with a new `v...` tag).

The workflow then:
- builds a signed APK and AAB, a Windows ZIP, and a Linux x64 tarball (on Ubuntu 22.04, so it runs on glibc 2.35+),
- creates a GitHub Release (marked pre-release for `-alpha`/`-beta`/`-rc` tags) with the APK, ZIP and tarball attached and auto-generated release notes,
- uploads the AAB to Google Play (track from the `PLAY_TRACK` repo variable, default `internal`).

Every push and pull request also runs [`ci.yml`](../.github/workflows/ci.yml), which runs `flutter analyze`, builds a debug APK artifact, and checks that the Linux release build compiles.

### Version numbers

There is nothing to bump by hand. CI sets both numbers:

- **versionName** is the tag without its `v` (`v0.1.0-alpha.5` → `0.1.0-alpha.5`).
- **versionCode** is `run_number × 10 + run_attempt` of the release workflow. Google Play rejects any upload whose versionCode isn't higher than every earlier one, and this number only ever goes up (gaps are fine).

`version:` in `pubspec.yaml` is only used for local builds.

### Secrets

| Secret | What |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | Base64 of the upload keystore (`.jks`) |
| `ANDROID_KEYSTORE_PASSWORD` | Keystore password |
| `ANDROID_KEY_ALIAS` | Key alias |
| `ANDROID_KEY_PASSWORD` | Key password |
| `PLAY_SERVICE_ACCOUNT_JSON` | Google Play service account key (JSON) |

Optional repository variables: `PLAY_TRACK` (`internal`, `alpha` = closed testing, `beta` = open testing, `production`) and `PLAY_RELEASE_STATUS` (`draft` until the app has been published once, then `completed`).

### Store builds

The workflow builds the Play bundle with `--dart-define=STORE=play`. Only that build has "Rate Uptime" in Settings and may ask Play for its rating card ([`lib/rating.dart`](../lib/rating.dart)). The APK on GitHub and local builds have neither. To try them locally, add the same flag. Play only shows the card to a copy installed from Play.

## Signing Android builds locally

A release build needs the upload keystore. Keep it outside the repository and create `android/key.properties` (ignored by git):

```properties
storeFile=C:/path/to/uptime-key.jks
storePassword=...
keyAlias=...
keyPassword=...
```

Every worktree needs its own copy of this file. Debug builds don't need it: they use the ID `com.rooday.uptime.debug` and the name "Uptime Debug".

## Manual releases

The scripts below build the same artifacts locally.

Use these only if CI is unavailable. They read `version:` from `pubspec.yaml`, so set it first.

```powershell
.\build_and_release.ps1
```

This builds the Android APK and a Windows ZIP into `releases/` and prints the commands to tag and publish a GitHub Release. Upload the files and mark alpha/beta versions as pre-releases. To upload to Play by hand, also run `flutter build appbundle --release --dart-define=STORE=play --build-number=<higher than the last upload>`.

## Building and Testing on Windows

### Prerequisites

1. **Enable Windows desktop support** (if not already enabled):
   ```powershell
   flutter config --enable-windows-desktop
   ```

2. **Verify Windows is available**:
   ```powershell
   flutter devices
   ```
   You should see `Windows (desktop)` in the list.

### Running on Windows

**Run in debug mode:**
```powershell
flutter run -d windows
```

**Run in release mode:**
```powershell
flutter run -d windows --release
```

### Building Windows Executable

**Debug build:**
```powershell
flutter build windows --debug
```
Output: `build\windows\x64\runner\Debug\uptime.exe`

**Release build:**
```powershell
flutter build windows --release
```
Output: `build\windows\x64\runner\Release\uptime.exe`

**Using the build script:**
The `build_and_release.ps1` script automatically builds Windows and creates a ZIP file containing the executable and all required DLLs. Users can extract the ZIP and run `uptime.exe` directly - no installation required.

**Note:** For a more professional installer (MSIX), you can use the `msix` package, but the ZIP approach is simpler and works well for distribution.

### Code Signing Windows Executable

To avoid the "Unknown Publisher" warning when users run your Windows executable, you can sign it with a code signing certificate. The build script supports automatic code signing if configured.

**Option 1: Using a PFX Certificate File**

1. Obtain a code signing certificate (from a Certificate Authority like DigiCert, Sectigo, etc.) or create a self-signed certificate for testing
2. Set environment variables before running the build script:
   ```powershell
   $env:WINDOWS_SIGN_CERT_PATH = "C:\path\to\your\certificate.pfx"
   $env:WINDOWS_SIGN_CERT_PASSWORD = "your-certificate-password"
   .\build_and_release.ps1
   ```

**Option 2: Using a Certificate from Windows Certificate Store**

1. Import your certificate into the Windows certificate store
2. Find the certificate thumbprint:
   ```powershell
   Get-ChildItem -Path Cert:\CurrentUser\My | Where-Object {$_.Subject -like "*Your Name*"} | Select-Object Thumbprint, Subject
   ```
3. Set environment variables before running the build script:
   ```powershell
   $env:WINDOWS_SIGN_CERT_THUMBPRINT = "your-certificate-thumbprint"
   $env:WINDOWS_SIGN_CERT_STORE = "My"  # Optional, defaults to "My"
   .\build_and_release.ps1
   ```

**Requirements:**
- Windows SDK must be installed (for `signtool.exe`)
- The script will automatically locate `signtool.exe` in the Windows SDK installation
- If no certificate is configured, the build will complete without signing (you'll see a note in the output)

**Note:** Self-signed certificates will still show a warning, but it's better than "Unknown Publisher". For production releases, use a certificate from a trusted Certificate Authority.

### Testing Notifications on Windows

The app uses `flutter_local_notifications` which supports Windows. Notifications will appear in the Windows notification center:

1. Start the timer in the app
2. Wait for the scheduled notification time
3. Check the Windows notification center (bottom-right corner) for notifications

**Note:** Windows doesn't require notification permissions like Android, so notifications should work immediately.

### Troubleshooting

- If you see errors about missing Windows support, ensure you've run `flutter config --enable-windows-desktop`
- If notifications don't appear, check Windows notification settings to ensure notifications are enabled for the app
- The app will work the same way as on Android - notifications are scheduled and will appear at the appropriate times

## Building and Testing on Linux (or WSL)

Install the build dependencies (Debian/Ubuntu names):

```sh
sudo apt-get install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libstdc++-12-dev libayatana-appindicator3-dev
```

Then:

```sh
flutter run -d linux                 # debug run
flutter build linux --release        # output: build/linux/x64/release/bundle/
```

Linux has no scheduled notifications in `flutter_local_notifications`, so, as on Windows, reminders use in-app timers and only fire while the app is running.

### Testing in WSL

WSLg (Windows 11) can show the app window, but WSL has no notification service or screensaver service by default:

- Use a Flutter SDK installed inside WSL (not the Windows one under `/mnt/c`). If you clone it with git, make sure `core.autocrlf` is `false` for that clone, or the scripts fail with `bash\r: No such file or directory`.
- Build from a copy inside the Linux filesystem (for example `~/uptime`); building on `/mnt/c` is slow.
- Install and start a notification daemon to see notifications: `sudo apt-get install dunst libnotify-bin`, then run `dunst &` before launching the app. To see the raw calls, run `dbus-monitor --session "interface='org.freedesktop.Notifications',member='Notify'"`.
- **Keep Screen On** logs a wake lock error under WSL (there is no `org.freedesktop.ScreenSaver` service). The timer still runs.

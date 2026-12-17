# Changelog

All notable changes to the Silvora app are recorded here, newest first.
This file starts 2026-09-07 - it is not a retroactive rewrite of the full
project history. For anything earlier, `git log` is the source of truth.

---

## 2026-12-17 (1.0.8+10, not released yet; version code 9 was already taken on Play)

### Fixed
- **Locking the phone did not lock Silvora.** The away timer used Dart's `Stopwatch`, which on Android counts on a clock that stops while the phone sleeps, so an hour with the screen off measured as a few seconds. Silvora now locks the moment the screen turns off (a screen-off listener in `MainActivity.kt`, channel `silvora/session_lock`), and when it comes back after more than a minute away it takes the longest of three clocks: the stopwatch, the wall clock and Android's boot clock (`SystemClock.elapsedRealtime`, which counts sleep and can't be changed by the user). Winding the phone's clock back still can't stretch the time. Tests: `test/auto_lock_timer_test.dart` (the sleep case fails on the old timer), `test/session_lock_test.dart`.
- **Going to the Home screen or another app now locks Silvora after 1 minute away**, sleep included, by the same rule.
- **The GitHub check now runs on Flutter 3.38.3, the version the Play bundles are built with.** It used to take whatever "stable" was newest; on 17 Dec that became 3.50.3, which marks `package:flutter/material.dart` deprecated (Material moves to `package:material_ui`), and analysis failed on 18 imports that are clean on 3.38.3. Moving to 3.50 means that migration plus a rebuild and retest, done on purpose, with the pin in `.github/workflows/ci.yml` moved at the same time.
- **The GitHub check uses actions/checkout v7** (was v4). v4 runs on Node 20, which GitHub is retiring: the run that went green on 17 Dec carried a warning that it was forced onto Node 24.

### Added
- **Upload several files at once.** The picker allows many files; each is encrypted and sent one at a time with the same resumable chunked upload, the screen shows "File X of N", files waiting or failed can be removed, and a failed file can be retried without sending the finished ones again. If the app closes mid-way, the next visit offers to resume the file that was half sent and the ones still waiting. Tests: `test/upload_queue_test.dart`.
- **Choosing files no longer locks the vault behind the picker.** Found on a vivo phone (Android 12): picking 3 files took over a minute, the one minute rule locked the vault while the picker was open, and the choice was lost. Silvora's own file picker now gets 10 minutes (`SessionLock.whilePicking`); the screen turning off still locks at once, and the next ordinary trip to Home is back on the one minute rule. Tests: `test/session_lock_test.dart` (8 new).
- **A debug build installs beside the Play Store app** as "Silvora Debug" (`cloud.silvora.app.debug`), so testing on a real phone never means uninstalling Silvora and losing its downloaded files. Release builds are unchanged.

---

## 2026-10-10

### Released
- **Version 1.0.7+8 is live on Google Play in early access** (open testing). Google approved it after the photo and video permissions were removed. No code change in this entry: it records the release.

---

## 2026-10-09

### Fixed
- **Play flagged the app for broad photo and video permissions** (`READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`). Silvora never asked for them itself: the `open_filex` plugin (used to open a downloaded file in another app) declares them, plus `READ_MEDIA_AUDIO` and `READ_EXTERNAL_STORAGE`, and they were merged into every build. The app manifest now strips all four with `tools:node="remove"`. Nothing loses access: uploads go through the system file picker (`file_picker`, `GET_CONTENT`), and downloads live in the app's private folder, which `open_filex` opens without asking for any permission. Checked in the built bundle: 1.0.6 carried all four, 1.0.7 carries none.

### Changed
- **Version 1.0.7+8**, the build that goes to open and closed testing with the permissions removed.

---

## 2026-10-07

### Changed
- **Version 1.0.6+7 for the first open testing release** on Google Play (production access granted 2026-10-04). No code changes since 1.0.5+6; the build number goes up because Play rejects an upload whose number is not higher than the last one.

---

## 2026-09-07

### Fixed
- **App hanging indefinitely on launch, on real devices** - two separate unbounded native/platform calls in the startup path, found by testing the actual release build on real hardware (a debug build hides both, since it skips the security gate entirely):
  - The root-detection check (`MainActivity.kt`) ran `Runtime.exec(["which", "su"])` synchronously on the main thread with no timeout. Some devices' shell simply never returns promptly. Moved onto a worker thread with a 2-second timeout, failing open (treating the device as not rooted) if it doesn't return in time - a slow root check should never be the reason a legitimate user can't open their own vault.
  - `flutter_secure_storage` reads/writes (`jwt_store.dart`) can hang indefinitely on certain Samsung devices' Android Keystore implementation - a known, documented category of real hangs on that plugin. Every read and write is now wrapped in a 3-second timeout.
- **Email/username getting auto-capitalized while typing**, silently breaking login for anyone who registered with a capital letter the server had already lowercased before storing. Fixed on the app side too (`textCapitalization: TextCapitalization.none` plus explicit `.toLowerCase()`) rather than relying on the server to normalize it alone.

### Added
- **Show/hide toggle on the password fields during registration.**

Shipped as `1.0.5+6`.

---

## Recent history

A condensed summary of earlier shipped work, grouped by theme rather than
commit-by-commit. See `git log` for the exact commits.

- Required the current password before allowing a password change.
- Fixed resumable upload silently restarting from scratch on a flaky resume check.
- Zeroized the ephemeral KEK and cached HKDF PRK in several spots that had been missed on lock/delete.
- Switched background auto-lock to a monotonic timer instead of the wall clock (immune to the user changing their system clock).
- Preferred the server-provided `purge_after` for the Trash countdown instead of a hardcoded 7 days.
- Added client-side rollback/replay protection to the integrity manifest, and fixed a 404-spoofing gap that could orphan plaintext on a failed decrypt.
- Added a password strength check at registration.

---

*For anything before this file started, see the full commit history: `git log`.*

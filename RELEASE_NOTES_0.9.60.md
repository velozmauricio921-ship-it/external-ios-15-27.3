> **Requires:** iOS 16.0 or later. iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query (or hotd0g with **Prefer hotd0g**); iOS 16/17/18 and iOS 27.3 beta 2+ use hotd0g. Tested through hotd0g on iOS 16 and 18.5.
> **hotd0g needs:** a signature and provisioning profile with `com.apple.developer.siri`. On iOS 18 and iOS 27 it also needs a FileProvider carrier bookmark; iOS 16/17 reach the folders without one. Where worse_query works (iOS 26/27), the carrier is optional and only speeds up listing. Without Siri the app still opens its own folders and says why other apps' data stays closed; see [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).

# Worse Query Files 0.9.60

BAIJ STORE now runs on iOS 16, 17 and 18, and keeps working on iOS 27.3 beta 2 and later, through a second sandbox escape: hotd0g. It lists app folders directly, so the hours-long "Scan all files?" pass isn't needed where it works. This release also adds a Shortcuts action to clear every app's caches at once.

## New

- **hotd0g on iOS 16, 17 and 18:** the sandbox escape from [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g) reaches everything under `/var/mobile`: App Data, App Groups, Extension Data, Internal Daemons, Media and Library. It takes over on iOS 27.3 beta 2+, where Apple patched worse_query. worse_query is never used before iOS 26, and a saved **worse_query only** setting is treated as Automatic there.
- **No full-file scan with hotd0g:** the app, extension and daemon folders are listed directly. If hotd0g can't reach them, BAIJ STORE says why (missing Siri entitlement, missing carrier bookmark) instead of offering a scan that couldn't open what it found.
- **Prefer hotd0g on iOS 26/27:** in **Settings → Troubleshooting → Access Route**, **Prefer hotd0g** now also lists the app, extension and daemon folders through hotd0g, so they load in seconds without a scan. If hotd0g can't, BAIJ STORE falls back to worse_query's listing. **Automatic** is unchanged.
- **hotd0g Local Setup:** **Settings → Troubleshooting → hotd0g Local Setup** shows whether the build is signed for hotd0g and saves a FileProvider bookmark from any folder under **On My iPhone** (the folder is not read), with iCloud Drive off too. Saving it, or choosing **Prefer hotd0g**, runs a real test and reports the result or the exact error.
- **Signing for hotd0g:** `entitlements-hotd0g.plist` and `WQ_ENTITLEMENTS=` in `build.sh`. The Log and Settings say when the signature lacks `com.apple.developer.siri` (XPC `4097`).
- **Clean All App Caches (Shortcuts):** a new action clears `Library/Caches` and `tmp` of every app and extension (not BAIJ STORE), skips the ones it can't clean and returns the bytes freed, instead of cleaning one bundle ID at a time (#93).

## Changed

- **Only what can be reached is shown.** hotd0g can't reach `/var/containers`, so where it is the only route **System Data** and **System Groups** are hidden, and the Containers note says what hotd0g covers. iOS 27.3 beta 2+ used to show both and then fail to open them.
- **App Group not required with hotd0g:** on iOS 16/17/18 and 27.3 beta 2+ a missing App Group no longer fails the startup check or blocks the app lists. worse_query still needs it on iOS 26/27.
- **Reset Access Cache** is hidden where worse_query doesn't exist; it only repairs worse_query's cache.
- **No carrier prompt where worse_query works:** on iOS 26/27, **Prefer hotd0g** is only a speed-up, so choosing it tests silently and — with no carrier — keeps worse_query's listing instead of showing the folder picker. The picker appears only where hotd0g is the only route. hotd0g Local Setup still offers it for the faster listing.
- **Silent success:** choosing **Prefer hotd0g**, or saving a folder in hotd0g Local Setup, no longer shows a confirmation popup; the filling folder lists and the **Ready** row are the confirmation. Only failures, which are actionable, still alert.
- **iOS 16.0 is the minimum**; iOS 15 and older still show the notice.

## Fixed

- **App icons:** when neither UIKit nor the app's bundle gives an icon, BAIJ STORE also asks LaunchServices for the rendered icon. Where that's refused, **App Store Icons** and **Choose Icon** still apply.
- **App names on iOS 16/17/18:** the app database is found by listing the daemon folders through hotd0g, not by a file-id scan.
- **Startup check:** on iOS 16/17/18 it reports the hotd0g result, and "Other apps' folders" points to the Siri signing or carrier fix.
- **Cache Cleaner finds extensions:** Clean App Caches now falls back to the container folders on disk when an extension's identifier isn't in the LaunchServices database, so those IDs no longer fail with "No app with this identifier was found" (#93).
- **Crash Logs in the Cache Cleaner:** when the mobile CrashReporter folder can't be read (iOS 27.2.1), BAIJ STORE falls back to the next crash-log candidate instead of leaving Crash Logs out, and logs why each folder was skipped (#89).
- **No wasted hotd0g attempts without a carrier:** the forged Photos and LocalStorage routes need the carrier bookmark, so they are skipped at once (and logged once with a count) when there is none — a device log had shown over a thousand identical failures per listing. The plain bookmark route, which iOS 16/17 use with no carrier, still runs.
- **Carrier search and bounded tests:** the automatic carrier search tries BAIJ STORE' own Documents folder first (shown under On My iPhone). The "Testing hotd0g" alert settles on a result or a 25s deadline, and the LocalStorage inode walk is capped at 8s, so neither can hang.

## Credit

hotd0g: Simon Münch (lostfnm), GPL-3.0-or-later. Diagnostics, Photos-to-Library routing and direct listing adapted from iOSVNNews/M7C10 and rooootdev/blobswap (GPL-3.0-or-later). worse_query: Taj C (forcequit), GPL-3.0-or-later.

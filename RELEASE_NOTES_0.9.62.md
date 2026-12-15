> **Requires:** iOS 15.0 or later. iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query when the signature has an App Group, and hotd0g otherwise; iOS 15 to 18 and iOS 27.3 beta 2+ use hotd0g.
> **hotd0g needs:** no special entitlement (tested with a free Apple ID certificate on iOS 15.8.8, 16, 17, 18 and iPadOS 27.0.1). On iOS 18 and iOS 27 it needs a FileProvider carrier; iOS 15/16/17 reach the folders without one. See [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).

# Worse Query Files 0.9.62

BAIJ STORE now runs on iOS 15. The Cache Cleaner deletes crash logs from both folders iOS keeps them in, and lists and scans no longer sit on an empty or full bar while they wait.

## New

- **iOS 15 support:** tested on an iPad (iPad5,3) with iOS 15.8.8 through hotd0g, signed with a free certificate. Apps, App Data, App Groups, Extension Data and the Cache Cleaner work as on iOS 16. App names come from LaunchServices itself, because the app database is out of hotd0g's reach there. Not available on iOS 15: the Shortcuts actions (they need iOS 16). The text, plist, hex and SQLite editors show their own Back button there so they can still ask about unsaved changes; swiping back doesn't ask.

## Changed

- **Crash Logs from both folders:** iOS keeps crash logs in `Library/Logs/CrashReporter` and in the osanalytics system group. The Cache Cleaner used only the first folder that opened, so **Delete Crash Logs** could leave logs behind (#89). It now measures and deletes every one of the two that opens. Through worse_query on iOS 27.0.1 and 27.2.1 the first folder still refuses access; with **Prefer hotd0g** it opened on iPadOS 27.0.1.
- **Restart hint for hotd0g:** after many folders, the Siri Shortcuts service hotd0g goes through can stop answering until it restarts (seen on iOS 15.8.8). The startup check and the container lists now say to restart the device, instead of a generic failure.

## Fixed

- **"Finding apps… 100%" that stayed:** on a first launch, Apps and the Cache Cleaner waited for the app database with a full bar on screen (6 s on an iPhone with iOS 18.5). They now say **Reading app names…** while they wait.
- **Empty screen in container lists:** on iOS 15 to 18, App Data, App Groups and Extension Data showed nothing until every row had its label. They now show **Reading containers… n of m** with a bar.

## Credit

hotd0g: Simon Münch (lostfnm), GPL-3.0-or-later. worse_query: Taj C (forcequit), GPL-3.0-or-later.

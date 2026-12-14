> **Requires:** iOS 16.0 or later. iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query when the signature has an App Group, and hotd0g otherwise; iOS 16/17/18 and iOS 27.3 beta 2+ use hotd0g.
> **hotd0g needs:** no special entitlement (tested on iPadOS 27.0.1 with free, development and Ad Hoc distribution signatures). On iOS 18 and iOS 27 it needs a FileProvider carrier; iOS 16/17 reach the folders without one. See [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).

# Worse Query Files 0.9.61

hotd0g needs less than 0.9.60 said: no Siri entitlement, and a signature without an App Group now falls back to hotd0g instead of failing the startup check. Choose Icon also takes your own images.

## New

- **Choose Icon from Photos or Files:** touch and hold an app → **Choose Icon…** now also offers **From Photos** and **From Files**, for apps the App Store doesn't have (sideloaded, removed, extensions). The image is cropped to its centered square and kept on the device as a 256 × 256 PNG; nothing is sent.

## Changed

- **No Siri entitlement needed:** a build with neither `com.apple.developer.siri` nor an App Group listed every app on iPadOS 27.0.1, signed with a free Apple ID certificate, a paid development profile, and an Ad Hoc distribution profile (the kind Feather and ESign use); adding Siri changed nothing. 0.9.60's notes said Siri was always required. The app's own "Needs a Siri-enabled signature" hints are removed in the next build.
- **No App Group: hotd0g instead:** on iOS 26/27 the startup check failed without an App Group, although the access code already used hotd0g then. It now tries hotd0g and shows App Group as skipped when hotd0g connects (unless **Access Route** is **worse_query only**).
- **Choose Icon has a Search button:** without results, a **Search the App Store** row runs the search, instead of only the keyboard's Search key.
- **Quieter Log:** hotd0g logs the first granted folder and then a count every 500, instead of one line per folder (1,430 of 1,462 lines on one iPad).

## Fixed

- **Chosen icons show at once:** an icon picked in Choose Icon (App Store, Photos or Files) only appeared after a relaunch, because the list redrew before the old icon was dropped from the cache. The same applied to App Store icons arriving in the background.
- **Crash Logs through hotd0g:** confirmed on iPadOS 27.0.1, where hotd0g reads `Library/Logs/CrashReporter` and the Cache Cleaner lists Crash Logs.

## Credit

hotd0g: Simon Münch (lostfnm), GPL-3.0-or-later. worse_query: Taj C (forcequit), GPL-3.0-or-later.

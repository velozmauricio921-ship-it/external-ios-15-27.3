> **Requires:** iOS 15.0 or later (Shortcuts actions: iOS 16). iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query when the signature has an App Group, and hotd0g otherwise; iOS 15 to 18 and iOS 27.3 beta 2+ use hotd0g.
> **hotd0g needs:** no special entitlement, but the signature must have an application-identifier (needed at least on iOS 16 and 17): with TrollStore or TrollStore Lite, install **WQFiles-trollstore.tipa**, not WQFiles.ipa. On iOS 18 and iOS 27 it needs a FileProvider carrier. See [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).


# Worse Query Files 0.9.71

Fixes hotd0g on iOS 15, which 0.9.70 broke.

## Fixed

- **iOS 15:** every folder was refused ("Other apps' folders" failed in the startup check), sideloaded and with TrollStore alike. iOS 15 answers hotd0g's requests without two fields that later versions send, and BAIJ STORE discarded the answer when they were missing. Tested on iPadOS 15.8.8, sideloaded and with TrollStore.
- **Access note:** it no longer says hotd0g reaches Library on iOS 18 and earlier; folders there are refused (#98).

Everything else is as in [0.9.70](https://github.com/kolbicz/WQFiles/releases/tag/v0.9.70): no more worn-out Siri Shortcuts service, a TrollStore build (WQFiles-trollstore.tipa), app names on iOS 16.4 to 18, the Spectrum theme, Favorites and Exclude by long press.

## Credit

Sandbox escapes: worse_query by forcequit ([@forcequitOS](https://x.com/forcequitOS)) and hotd0g by lost ([@lost_fnm](https://x.com/lost_fnm)), both GPL-3.0-or-later.

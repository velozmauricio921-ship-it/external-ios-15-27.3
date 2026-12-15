> **Requires:** iOS 15.0 or later (Shortcuts actions: iOS 16). iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query when the signature has an App Group, and hotd0g otherwise; iOS 15 to 18 and iOS 27.3 beta 2+ use hotd0g.
> **hotd0g needs:** no special entitlement, but the signature must have an application-identifier (needed at least on iOS 16 and 17): with TrollStore or TrollStore Lite, install **WQFiles-trollstore.tipa**, not WQFiles.ipa. On iOS 18 and iOS 27 it needs a FileProvider carrier. See [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).


# Worse Query Files 0.9.72

The Cache Cleaner works on iOS 15 again, a Home button on every folder screen, Go to Path remembers your paths, Exclude takes effect on the first tap, and many dialogs that stayed in English are now translated. New installations start with Flow.

## New

- **Home on every folder:** the house button is on every folder screen and goes to the Home start screen in one tap, also from the Apps, Clean and Backups tabs. On iPhone the tab bar is hidden while browsing, so this is the quick way out. On the Home tab's first folder, where Back led to the start screen too, Home replaces Back; swiping back still works.
- **Go to Path history:** Go to Path is now a sheet. Under the path field it lists the last 20 paths you opened there, newest first: tap one to open it again; remove one with its ×, a swipe or a long press.
- **Go to Path locations:** the same sheet lists the roots the sandbox escapes reach, to jump straight there: `/private/var/mobile/Containers`, `Media` and `Library` (Library on iOS 26 and later).

## Changed

- **New installations start with Flow:** the Flow Home layout, Favorites at the top and Reopen Last Folder off. Updates keep the settings you have.
- **Favorites in Flow:** they are cards that match Flow's Tools buttons, with a star and the folder name. VoiceOver reads their names.

## Fixed

- **iOS 15: Cache Cleaner and other changes failed (#102).** iOS 15 refuses the step-by-step folder walk BAIJ STORE uses to rule out symbolic links, so cleaning, deleting and saving ended in "Operation not permitted". BAIJ STORE now opens the folder in one call and checks that its real path is exactly the one requested. Tested on iPadOS 15.8.8: the Cache Cleaner freed 3.98 GB. iPadOS 27.0.1 is unchanged.
- **Exclude:** excluding an app sometimes seemed to do nothing until you tapped it a second time; Apps and the Cache Cleaner redrew with the old list. Now it takes effect at once.
- **Cache Cleaner:**
  - Including an excluded app again no longer re-selects caches you had unchecked by hand, so the next Clean can't delete what you kept.
  - Long-pressing a row restored from a damaged or older scan could crash the app; that row's menu is now refused, as cleaning already was.
  - A folder or file you added no longer shows as "(null)" when its app can't be identified.
- **Apps:** a pending **Restore Now** could be skipped when a backup refresh finished after a new scan had started.
- **Favorites:** a damaged saved favorite could crash the start screen; it's now skipped.
- **Themes:** exporting a theme with a long name containing emoji could produce a name that can't be saved.
- **Crash reports:** recording a crash could itself hang the app. The report now takes the registers straight from the crash instead of building a backtrace.

## Translations

- Now translated in every language:
  - the hotd0g **Access Route** and **Local Setup** dialogs
  - the Troubleshooting footer in Settings
  - restore failures
  - the playback failure reasons under "Cannot play"
  - the "iOS not supported" screen
  - the Home layout names **Flow** and **Minimal**
  - the new Go to Path **Locations** section
- File names and paths in dialogs are no longer translated by mistake. For example, a file called "Data" showed as "Dati" in Italian.

## Docs

- [How to sideload BAIJ STORE](https://github.com/kolbicz/WQFiles/blob/main/docs/sideloading.md) properly.

## Credit

Sandbox escapes: worse_query by forcequit ([@forcequitOS](https://x.com/forcequitOS)) and hotd0g by lost ([@lost_fnm](https://x.com/lost_fnm)), both GPL-3.0-or-later.

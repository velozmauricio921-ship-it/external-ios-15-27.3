> **Requires:** iOS 15.0 or later (Shortcuts actions: iOS 16). iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query when the signature has an App Group, and hotd0g otherwise; iOS 15 to 18 and iOS 27.3 beta 2+ use hotd0g.
> **hotd0g needs:** no special entitlement. On iOS 18 and iOS 27 it needs a FileProvider carrier; iOS 15/16/17 reach the folders without one. See [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).

# Worse Query Files 0.9.63

Clearer help when the Siri Shortcuts service behind hotd0g stops working, a selection toolbar that fits in every language, and a long list of fixes from a code review: restores, moves, cache cleaning, the editors and Wi-Fi Sharing.

## New

- **Favorites at the top:** in the new design, the Favorites heading has a menu with **Show at the Top**, which moves Favorites above Containers.
- **Wi-Fi Sharing lockout:** wrong passwords in a row lock the browser out for longer each time, and each address can hold at most 8 connections.

## Changed

- **hotd0g's "connection failed" says what to do:** error 4097 (and the EPERM refusal from iOS 15) mean the Siri Shortcuts service isn't running or is stuck, not that the signature is wrong. The startup check, the container lists, the hotd0g Local Setup timeout and the Log now say to restart the device, or on a jailbroken device to kill `siriactionsd` (for example with CocoaTop), which starts again on the next connection (#94). The old "refused this app" note about signatures is gone.
- **hotd0g fails fast:** when the service is lost mid-listing, the next folders fail at once instead of each waiting out three timeouts. The startup check logs whether the service answers.
- **Access Route applies at once:** changing it drops the cached grants and listings, so the new route is used without restarting BAIJ STORE.
- **Selection toolbar with icons:** Move, Rename, Compress and Delete are icons (folder, pencil, zipper, trash can), as in the Files app. With text, long translations such as Spanish pushed Delete off the screen. VoiceOver still reads their names.
- **Choose Icon doesn't open the keyboard:** the app name is already filled in and **Search the App Store** runs the search; dragging the list closes the keyboard. It used to cover From Photos and From Files with no way to close it.
- **Update banner names the newest release:** with an update already known, the start screen asks again (at most every five minutes), so it no longer shows the version it found last time.
- **Credits:** "Sandbox escapes: worse_query by @forcequitOS and hotd0g by @lost_fnm", tappable for both.
- **Import Files:** when a file you import has the name of something in the folder that BAIJ STORE can't read (a folder, or an unreadable file), the dialog offers **Keep Both** instead of overwriting it. Replacing a readable file works as before, and Import as Backup is unchanged.
- **Unsaved edits:** Home and tapping the current tab again ask about every screen being closed that has changes, not only the top one.
- **Faster:** after a backup, import or restore, Apps reads the backups again instead of rescanning every container; a folder is sorted once per listing instead of on every search keystroke.

## Fixed

- **"worse_query only" worked the wrong way round:** where hotd0g is the only route nothing opened, and where worse_query works it didn't keep hotd0g out.
- **Restore:** a backup without a checklist no longer empties a part it doesn't hold (Compare likewise). Pull to refresh and Pause Scan wait while a restore, backup, clear or import runs. If a restore fails, the message says the data was put back to its state from before the restore.
- **Moving a SQLite database:** a multi-select Move could leave the database at the destination without the rows still in its `-wal` file when that name already existed there. Now the files of a database move together or not at all.
- **Cache cleaning:** the Cache Cleaner leaves out BAIJ STORE' own folder and skips a folder whose identity wasn't recorded instead of emptying it by path; the Shortcuts cleaning actions only empty the folder they checked. Clear Data checks **Allow Deleting** again before each part.
- **Plist editor:** a binary plist with shared values could expand to gigabytes when opened; values are counted first.
- **SQLite:** text that isn't valid UTF-8 shows instead of disappearing; a database opened through `/var` can be saved, and a refused save leaves no backup behind.
- **Syntax highlighting:** files with many blank lines no longer slow it down; long runs can be cancelled and stop after 4 seconds.
- **Shortcuts:** Restore App Backup refuses a backup taken while the app was writing; List App Backups lists exactly what Restore App Backup accepts.
- **iOS 15/16:** empty folders and searches show their message again (No Matches for a search), and editors show Home next to their Back button on iOS 15. On iOS 15 the app database was searched again every 32 seconds.
- **Translations:** app and backup names, and folder and app names, were swapped in several languages; the note after "Freed …" sat mid-sentence in eight; the restore question in German, French, Polish and Turkish read as if the backup would be deleted.

## Credit

Sandbox escapes: worse_query by forcequit ([@forcequitOS](https://x.com/forcequitOS)) and hotd0g by lost ([@lost_fnm](https://x.com/lost_fnm)), both GPL-3.0-or-later.

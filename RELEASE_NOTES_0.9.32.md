> **Requires:** iOS 26.0 – 26.7.2, or iOS 27.0 up to 27.3 beta 1. **Not supported:** iOS 27.3 beta 2 and later, where Apple patched worse_query. Tested on iOS 27.0.1, 27.2.1, 27.3 beta 1 (confirmed by a user) and 26.7.1; see [Tested devices](https://github.com/kolbicz/WQFiles#tested-devices).
> **Needs:** a sideloading tool that keeps the App Group entitlement; see [Signing](https://github.com/kolbicz/WQFiles#signing-the-app-group) in the README.

# Worse Query Files 0.9.32

Back up an app's App Groups, release notes in the app, file actions that work while searching, and restore errors that name the file.

## New

- **Back up App Groups:** many apps keep most of their data in an App Group rather than in their own folder (WhatsApp keeps its chats and media there, see [#78](https://github.com/kolbicz/WQFiles/issues/78)). In **Apps**, tap an app → **App Groups… (n)** to see the groups it probably uses, with their sizes.
  - Each group has **Back Up Data**, **Restore Backup**, **Share Latest Backup (AirDrop…)**, **Open Data Folder** and **Copy Identifier**. **Back Up All** backs up every group of the app at once.
  - Group backups appear in **App Backups** under the group's identifier, with the same checks as app backups: a content hash, the file list, the "Backup was edited" warning, and a backup of the current data before every restore.
  - Restoring a group asks first and names the installed apps that probably use it, since they all see the change. Close those apps before restoring.
  - Group backups are separate from the app's own backup: back up both when you need everything.
  - iOS doesn't record which app owns a group, so groups are matched by name: groups named after the app, and other groups from the same developer. A group named unlike its app isn't listed; open it from the App Groups folder instead.
- **Release notes in the app:** **Settings** → **Release Notes** lists every version, newest first, and shows its notes without a connection ([#75](https://github.com/kolbicz/WQFiles/issues/75)). In the classic design the row is in the tools list on the start screen. The notes are in English.

## Fixed

- **Language in LiveContainer:** the language picked in **Settings** → **Language** had no effect when BAIJ STORE ran inside LiveContainer, so the app could stay in a language you couldn't change ([#77](https://github.com/kolbicz/WQFiles/issues/77)). BAIJ STORE now loads the picked language itself. Not yet confirmed in LiveContainer: if it still doesn't switch, please send the Log.
  - **System Default** still follows the language iOS starts the app in. If that is the wrong one in LiveContainer, pick a language from the list.
- **File actions while searching:** with the search field open in the file browser, **Share as ZIP**, **Share**, **Rename**, **Delete** and the other actions that open a sheet or ask first did nothing, and their messages weren't shown. They now work from search results, and closing a progress window no longer closes the search.
- **"Backup was edited" for older backups:** backups made before 0.9.31 have no file list, so the warning now says plainly that it can't name the changed files, instead of listing nothing.

## Changed

- **Clearer restore errors:** when a restore stops because its copy of the backup doesn't match the backup ("The copied tree could not be verified"), the message now names the first file that differs, and the Log lists up to 20 differences with sizes and permissions. If the backup itself changed during the restore, it says that instead. Nothing is changed in either case. If you see this, please send the Log.

## Known issue

- **Import as Backup → Folder** does nothing when BAIJ STORE was installed directly over USB with `ios-deploy` or `ideviceinstaller`: iOS then doesn't hand the picked folder back to the app ([#72](https://github.com/kolbicz/WQFiles/issues/72), found by truongtv22 on iOS 27.2.1). Install with AltStore, SideStore or another tool from [Signing](https://github.com/kolbicz/WQFiles#signing-the-app-group) instead, or zip the folder and pick the ZIP with **File**. See [Troubleshooting](https://github.com/kolbicz/WQFiles#troubleshooting).

## Credit

New design: GpGp700. Sandbox technique: [worse_query](https://github.com/forcequitOS/worse_query) by Taj C (forcequit). Container enumeration: [KAMUI](https://github.com/murk-sus/kamui-escape) by murk-sus. Resumable scans: hhh2210. Custom inspectors idea: deltaII. Translations: iosrxwy and FrogTool (Simplified Chinese), kinboy56 (Japanese), hfip (Arabic), hooray804 (Korean), Reinascape (Russian), romlayvn-93 (Vietnamese), buraakkcayir (Turkish review). Thanks to everyone who asked for App Group backups and sent screenshots and Logs. GPL-3.0-or-later.

SHA-256 of WQFiles.ipa: `00a1f4dbae9adcd63c358d1ed0d3db5b4b5150dcfbd8fd3481e0f85a2801e3a6`

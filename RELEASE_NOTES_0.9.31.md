> **Requires:** iOS 26.0 – 26.7.2, or iOS 27.0 up to 27.3 beta 1. **Not supported:** iOS 27.3 beta 2 and later, where Apple patched worse_query. Tested on iOS 27.0.1, 27.2.1, 27.3 beta 1 (confirmed by a user) and 26.7.1; see [Tested devices](https://github.com/kolbicz/WQFiles#tested-devices).
> **Needs:** a sideloading tool that keeps the App Group entitlement; see [Signing](https://github.com/kolbicz/WQFiles#signing-the-app-group) in the README.

# Worse Query Files 0.9.31

Change permissions in Get Info, Import as Backup works on iOS 27.2.1, and a clearer "Backup was edited" warning.

## New

- **Change permissions:** in the file browser, long-press an item → **Get Info** → tap **Permissions**. Turn **Read**, **Write** and **Execute** on or off for **Owner**, **Group** and **Everyone**, or tap the top row and type a value like `644` or `755`.
  - Taking read or write away from the owner (or execute, for a folder) asks first: the app the item belongs to, and BAIJ STORE itself, may no longer be able to use it.
  - Only the owner of an item can change its permissions, so most system files can't be changed; BAIJ STORE says so.
  - Links, app containers, the folders above them, and BAIJ STORE' backups are never changed. Where the file browser is read-only, the Permissions row is too.
- **"Backup was edited" names the files:** new app backups keep a list of their files. When a backup no longer matches what was saved, the warning names up to three files per folder that were changed, removed or added, and the Log lists all of them with their sizes. Backups made with earlier versions have no list, so the warning says that instead.

## Fixed

- **Import as Backup on iOS 27.2.1** ([#72](https://github.com/kolbicz/WQFiles/issues/72)): every import of an Apps Manager backup (and of any ZIP holding an app's container metadata file) failed with "Operation not permitted", because iOS refuses to create a file with that name. BAIJ STORE now unpacks it under another name and still uses it to check that the backup belongs to the app you tapped.
- **No message after an import** ([#72](https://github.com/kolbicz/WQFiles/issues/72)): when an import finished while the Files sheet was still closing, its result (success or error) was never shown, so nothing seemed to happen. The message now appears once the sheet has closed.

## Known issue

- **Import as Backup → Folder** still doesn't return the picked folder on some devices ([#72](https://github.com/kolbicz/WQFiles/issues/72)). Picking a ZIP or `.adbk` file with **File** works.

## Credit

New design: GpGp700. Sandbox technique: [worse_query](https://github.com/forcequitOS/worse_query) by Taj C (forcequit). Container enumeration: [KAMUI](https://github.com/murk-sus/kamui-escape) by murk-sus. Resumable scans: hhh2210. Custom inspectors idea: deltaII. Translations: iosrxwy and FrogTool (Simplified Chinese), kinboy56 (Japanese), hfip (Arabic), hooray804 (Korean), Reinascape (Russian), romlayvn-93 (Vietnamese), buraakkcayir (Turkish review). Thanks to truongtv22 for tracking down the Import as Backup failure on device and for the first fix ([#79](https://github.com/kolbicz/WQFiles/pull/79)), and to everyone who sent screenshots and Logs. GPL-3.0-or-later.

SHA-256 of WQFiles.ipa: `ea22834e373c020305f639b6ca683ddf45a813963a9f47652096b5f517d48db8`

> **Requires:** iOS 26.0 – 26.7.2, or iOS 27.0 up to 27.3 beta 1. **Not supported:** iOS 27.3 beta 2 and later, where Apple patched worse_query. Tested on iOS 27.0.1, 27.2.1, 27.3 beta 1 (confirmed by a user) and 26.7.1; see [Tested devices](https://github.com/kolbicz/WQFiles#tested-devices).
> **Needs:** a sideloading tool that keeps the App Group entitlement; see [Signing](https://github.com/kolbicz/WQFiles#signing-the-app-group) in the README.

# Worse Query Files 0.9.50

Folder sizes are back where 0.9.40 showed "size unavailable", 30 new languages, a separate switch for Shortcuts that read files, and restores that go through when you chose Restore Anyway.

> [!IMPORTANT]
> **Shortcuts that read files stop working until you turn on a new switch.** List Folder, Get File and List App Backups now need **Allow Shortcuts to Read Files** in Settings, which is off. Copy and Move need it too, together with **Allow Shortcuts to Change Files**. Shortcuts that only clean caches, back up or restore are not affected.

## New

- **30 new languages:** Bengali, Bulgarian, Catalan, Croatian, Czech, Danish, Dutch, Estonian, Filipino, Finnish, French, Greek, Hebrew, Hindi, Hungarian, Icelandic, Indonesian, Latvian, Lithuanian, Malay, Norwegian, Persian, Romanian, Serbian, Slovak, Slovenian, Swedish, Tamil, Ukrainian and Urdu, by Mr3242-Scripter ([#84](https://github.com/kolbicz/WQFiles/pull/84)). BAIJ STORE now comes in 44 languages; pick one in **Settings → Language**.
- **Shortcuts actions in your language:** the names, descriptions and summaries of BAIJ STORE' actions in the Shortcuts app are translated now. Before, they were always in English.
- **Allow Shortcuts to Read Files:** a new switch in Settings, off by default ([#85](https://github.com/kolbicz/WQFiles/issues/85)). Up to 0.9.40, any shortcut could list folders and get files from any app's data without asking. A shortcut that can read files can also send them anywhere, so turn it on only if you run shortcuts you trust.
- **Guide: clean caches with Shortcuts:** a [step-by-step guide](https://github.com/kolbicz/WQFiles/blob/main/docs/clean-caches-with-shortcuts.md) to a shortcut that cleans the caches of the apps you choose, with one tap or every night.

## Fixed

- **"Size unavailable" for some apps:** since 0.9.40, some apps (reported for Alipay) and folders showed no size. The faster way of measuring from 0.9.40 fails on some folders; BAIJ STORE now measures those the old way instead of giving up.
- **Folder sizes after a change:** after deleting, moving or saving in a folder, a measurement that was still running could put the old size back.
- **Restore Anyway could still fail:** if the app kept writing to a folder during the restore, the restore stopped even after you chose **Restore Anyway**. It now goes through, and so does putting your data back if the restore fails. The folder list is read again for each attempt, so a folder the app creates in the meantime no longer fails them all.
- **Compare with Current Data** missed folders that the backup doesn't have and the restore empties. They are listed as new now.
- **Shortcuts could change BAIJ STORE' own files:** changing actions now work only in BAIJ STORE' Documents, not in its other folders. A file moved into its `tmp` was removed at the next start, even with **Allow Deleting** off.
- **Unsaved changes:** tapping the selected tab while an editor had unsaved changes left without asking. It asks now.
- **Media playback** could close an unrelated file after a video or audio file failed to open.
- **Wi-Fi Sharing** pages use the language picked in BAIJ STORE and are laid out right to left in Arabic, Hebrew, Persian and Urdu.
- **Delete backups:** the message when deleting several backups reads correctly for any number, in every language.

## Changed

- **README:** the Tools section has an overview table and a part for each tool.

## Credit

New design: GpGp700. Sandbox technique: [worse_query](https://github.com/forcequitOS/worse_query) by Taj C (forcequit). Container enumeration: [KAMUI](https://github.com/murk-sus/kamui-escape) by murk-sus. Resumable scans: hhh2210. Custom inspectors idea: deltaII. Shortcuts read switch: Earth10514TW. Translations: Mr3242-Scripter (30 languages), iosrxwy and FrogTool (Simplified Chinese), kinboy56 (Japanese), hfip (Arabic), hooray804 (Korean), Reinascape (Russian), romlayvn-93 (Vietnamese), buraakkcayir (Turkish review). Thanks to everyone who reported the missing sizes. GPL-3.0-or-later.

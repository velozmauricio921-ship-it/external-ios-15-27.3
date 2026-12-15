> **Requires:** iOS 15.0 or later (Shortcuts actions: iOS 16). iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query when the signature has an App Group, and hotd0g otherwise; iOS 15 to 18 and iOS 27.3 beta 2+ use hotd0g.
> **hotd0g needs:** no special entitlement, but the signature must have an application-identifier (needed at least on iOS 16 and 17): with TrollStore or TrollStore Lite, install **WQFiles-trollstore.tipa**, not WQFiles.ipa. On iOS 18 and iOS 27 it needs a FileProvider carrier. See [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).

# Worse Query Files 0.9.70

hotd0g no longer wears out the Siri Shortcuts service, a build for TrollStore and TrollStore Lite, app names on more iOS versions, a new theme and Home layouts, and hints that name the real cause when the service cuts BAIJ STORE off.

> **Coming from 0.9.63 or older on iOS 15 to 18:** if folders stopped opening after a while (the startup check said the Siri Shortcuts service isn't answering), restart the device once after updating. The old build left the service stuck; this one doesn't.

## New

- **Spectrum theme and Home layouts:** Settings has the vivid Spectrum theme and a Home layout setting (Default, Flow, Minimal). Flow and Minimal also color System Data and System Groups and use the full width on iPad.
- **Favorites by long press:** long press a folder, container or app to add it to Favorites or remove it; long press a favorite to remove it.
- **Exclude apps:** long press an app in Apps or a row in the Cache Cleaner to leave it out of both. Settings → Excluded Apps lists them to bring back. Excluded rows are never selected for cleaning.
- **Delete Crash Logs on their own:** in the Cache Cleaner, a ⋯ button next to Select deletes only the Crash Logs (after showing their size) or opens them in the file browser.
- **TrollStore build:** each release has **WQFiles-trollstore.tipa** alongside WQFiles.ipa, for TrollStore and TrollStore Lite on any iOS version they run on (tested on iOS 16.4.1, 16.5, iPadOS 17.7.11 and iOS 18.0.1). It has an application-identifier, which hotd0g needs at least on iOS 16 and 17. TrollStore keeps the IPA's own entitlements, and WQFiles.ipa has none, so it can be signed anywhere.
- **The Log names the build:** the Log, the Settings footer and the version line show the commit next to the build number, for example "0.9.70 (136, 1a2b3c4)".

## Changed

- **hotd0g doesn't leak:** the Siri Shortcuts service (`siriactionsd`) kept the sandbox extension of every folder it opened for BAIJ STORE and never let it go. After about 240 folders iOS stopped it ("exhausted sandbox memory capacity") and every request failed until the device restarted. BAIJ STORE now sends folder requests without the extension, so a full scan of 1,000+ folders no longer wears it out. Tested on iOS 16.4.1, 16.5, 17.3.1, 17.7.11, 18.0.1, 18.5, 26.7.1 and iPadOS 27.0.1.
- **When hotd0g is cut off (error 4097), the hint names the cause:**
  - the signature has no application-identifier (TrollStore with WQFiles.ipa): install WQFiles-trollstore.tipa, on any iOS version;
  - the signature names an app iOS doesn't know (the application-identifier and the bundle ID differ): sign again so they match;
  - signed with Signulous: turn on **Match provisioning identifier** (#95);
  - iOS hasn't registered BAIJ STORE yet: restart, or run uicache on a jailbroken device.

  Only when none of these applies does it say to restart the device.
- **App names on more iOS versions:** the app database is read with known layouts for iOS 16.4, 17.3, 17.7 and 18.0–18.5, besides 26 and 27, so containers show app names and Apps shows what is installed. A layout that matches no app is no longer used; BAIJ STORE works the layout out from the database instead, as on unknown versions.
- **iOS 27.3 beta 2 and later:** the texts say hotd0g is used there, not that BAIJ STORE stops working.
- **hotd0g texts translated:** the startup check's and hotd0g's messages are in all 44 languages.
- **SQLite viewer:** after editing or deleting a row, the list stays where it was instead of jumping back to the first 100 rows.

## Fixed

- **iOS 16.5 and 17:** with the leak fix, preview builds could refuse every folder on some devices, even after a restart. The startup check keeps the extension it needs.
- **iPadOS 17.7:** Apps showed every app as unknown and containers had no names.
- **Theme:** the tab bar was transparent on Home.
- **Cache Cleaner:** the Log says why the Crash Logs are left out (not on this device, or refused); cleaning takes the rows confirmed in the alert; selected custom paths are described before deletion; container groups and progress are translated.
- **SQLite:** results of tables without row IDs are size-limited like the others; a table stopped by the 8 MB limit says "(first N)" with the rows it shows instead of "(first 0)".
- **Custom icons:** large images from Photos or Files are scaled down before cropping instead of using a lot of memory.

## Credit

Sandbox escapes: worse_query by forcequit ([@forcequitOS](https://x.com/forcequitOS)) and hotd0g by lost ([@lost_fnm](https://x.com/lost_fnm)), both GPL-3.0-or-later.

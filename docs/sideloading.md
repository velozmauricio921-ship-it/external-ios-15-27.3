# Sideload WQ Files properly

WQ Files reaches other apps' folders through one of two sandbox escapes, and
both depend on **how WQ Files was signed**. Most "it doesn't work" reports
came down to the signature, not to WQ Files or iOS. This guide shows which
tool to use on your iOS version, what each tool does to the signature, and
how to fix the problems that have come up so far.

> [!TIP]
> Not sure if your install is right? Open WQ Files, tap **Log**, and look at
> the first lines. [Check your install](#check-your-install) explains them.

## Which tool for your iOS version

| iOS version | Route | What the signature needs | Easiest tools |
|---|---|---|---|
| **iOS 26** and **iOS 27 up to 27.3 beta 1** | worse_query | an **App Group** | AltStore, SideStore, Impactor |
| **iOS 15 to 18** | hotd0g | the **application-identifier** must match the installed bundle ID | AltStore, SideStore, Impactor, Sideloadly, TrollStore (with the `.tipa`) |
| **iOS 27.3 beta 2 and later** | hotd0g (worse_query is patched) | same as iOS 15 to 18 | same as iOS 15 to 18 |

Without an App Group on iOS 26 and 27, WQ Files falls back to hotd0g, which
also works there but needs a [carrier folder](#hotd0g-carrier-ios-18-and-27)
and can't show System Data. So an App Group is still worth having.

## What WQ Files needs from the signature

Three things decide whether WQ Files can reach other apps:

1. **An App Group** (iOS 26/27, worse_query). WQ Files uses whichever group it
   receives, so the name doesn't matter. Tools that sign with your Apple ID
   create one for you; a certificate (`.p12`) with a **wildcard** profile
   can't contain one.
2. **An application-identifier that names the installed app** (hotd0g, all
   versions). The Siri Shortcuts service, which hotd0g goes through, looks up
   WQ Files by the bundle ID in `application-identifier` (`TEAMID.bundle.id`)
   and cuts the connection (error 4097) if no installed app has that ID. Some
   signers write a different ID there than the one they install WQ Files
   under. On iOS 16 and 17, a signature with **no** application-identifier
   is cut off too.
3. **A normal install.** Some install methods change how iOS treats the app
   (see [ios-deploy and ideviceinstaller](#ios-deploy-and-ideviceinstaller)).

No Siri entitlement and no `get-task-allow` is needed: hotd0g was tested with
free Apple ID certificates, paid development profiles and Ad Hoc profiles
(Feather and ESign sign this way).

## The tools

### AltStore and SideStore (recommended)

Sign with your Apple ID, free or paid. They create the App Group and keep the
application-identifier matched, so both routes work.

- Add the source in one tap from the [README](../README.md#install-with-altstore-sidestore-or-flekstore),
  or by hand: `https://raw.githubusercontent.com/kolbicz/WQFiles/main/source.json`.
  Updates then show up in the app.
- They add your team ID to the bundle ID and App Group
  (`cz.kolbi.wqfiles.ABCDE12345`, `group.cz.kolbi.wqfiles.ABCDE12345`). That's
  expected; WQ Files uses whatever it gets.
- With a **free Apple ID**, Apple's limits apply: the app expires after 7
  days unless the store refreshes it, and only 3 sideloaded apps can be
  active at a time.
- On iOS 16 and later, development-signed apps need **Developer Mode**
  (Settings → Privacy & Security → Developer Mode).
- Seen once: SideStore reported "Archive appears to be corrupt" on one device
  and installed fine on another ([#74](https://github.com/kolbicz/WQFiles/issues/74)).
  AltStore once said "The data couldn't be read because it isn't in the
  correct format" ([#2](https://github.com/kolbicz/WQFiles/issues/2)).
  Download the IPA again, or install it through the source instead of a file.

### Impactor (macOS, Windows, Linux)

[Impactor](https://github.com/claration/impactor) signs with your Apple ID
from a computer and creates the App Group. Confirmed with a paid developer
account. A good choice if you don't want a store app on the phone.

### Sideloadly

Works with a **paid** developer account (tested). With a **free** Apple ID it
may not add the App Group ([#33](https://github.com/kolbicz/WQFiles/issues/33)):
the Log then says "No App Group", and on iOS 26/27 WQ Files uses hotd0g
instead (that works; tested with a free certificate on iPadOS 27.0.1). For
worse_query, use AltStore, SideStore or Impactor.

### LiveContainer

Works. Inside LiveContainer, iOS reports WQ Files' App Group as a stand-in
folder in LiveContainer's own group; WQ Files detects that and uses the real
group folder (Log: `App group: LiveContainer stand-in …`,
[#65](https://github.com/kolbicz/WQFiles/issues/65)). Tested on iOS 18.7.8
with hotd0g ([#98](https://github.com/kolbicz/WQFiles/issues/98)).

### Feather, ESign, KSign and other certificate signers

These sign with a certificate (`.p12`) and a provisioning profile, often
bought from a certificate seller.

- **App Group:** the profile has to contain one. **Wildcard profiles**
  (App ID `*`), which most sellers provide, can't, so signing fails with an
  entitlement error or WQ Files reports "No App Group". WQ Files then uses
  hotd0g on iOS 26/27, which works but needs a carrier.
- **Entitlements:** some signers don't embed the entitlements properly. In
  one case WQ Files said "No App Group" with a paid certificate until the
  user switched to KSign ([#82](https://github.com/kolbicz/WQFiles/issues/82)).
- **application-identifier:** check that the signer keeps the bundle ID you
  install under. With a wildcard profile the application-identifier must
  still name the real bundle ID, not `*`; the Log shows what the Siri
  Shortcuts service sees (see [error 4097](#hotd0g-cant-connect-error-4097)).
- If iOS says "Untrusted Developer" (enterprise certificates), trust it once
  in Settings → General → VPN & Device Management.

### Signulous and similar signing services

**Signulous signs under an App ID of its own** (it looks like
`app.turnip9312.polarbear7586`) but keeps WQ Files' bundle ID by default. The
Siri Shortcuts service then finds no installed app with that ID and cuts
hotd0g off (error 4097). Turn on **Match provisioning identifier** and sign
again; that fixed it in [#95](https://github.com/kolbicz/WQFiles/issues/95)
and is the fix for [#99](https://github.com/kolbicz/WQFiles/issues/99). iOS
installs the re-signed app as a new app, so [export your data](#updating-without-losing-data)
first.

Other services that sign under their own App IDs behave the same way. Look
for an option that keeps the App ID and the bundle ID the same.

### TrollStore and TrollStore Lite

TrollStore keeps the IPA's entitlements exactly as they are, and **WQFiles.ipa
has no application-identifier** (so that it can be signed anywhere). On iOS
16 and 17 the Siri Shortcuts service cuts such an install off, so hotd0g
never connects.

**Install `WQFiles-trollstore.tipa`** from the [release](https://github.com/kolbicz/WQFiles/releases/latest)
instead. It is the same build with an application-identifier. Tested with
TrollStore on iPadOS 15.8.8 and iOS 16.4.1/16.5, and with TrollStore Lite on
iPadOS 17.7.11 and iOS 18.0.1. Installing it over WQFiles.ipa keeps your
data.

Right after a TrollStore install or a jailbreak, iOS may not have registered
WQ Files yet (Log: `LaunchServices record: no`). Restart, or run `uicache`
on a jailbroken device.

### Xcode or your own developer account

In the Apple Developer portal create an App Group (Identifiers → App Groups),
an explicit App ID with the **App Groups** capability and that group, and a
provisioning profile for the App ID. Sign `WQFiles.ipa` with that profile and
keep the App Group entitlement. To build from source, see
[Build and signing](../README.md#build-and-signing).

### ios-deploy and ideviceinstaller

Installing directly over USB with `ios-deploy` or `ideviceinstaller` works
for most things, but on iOS 27.2.1 iOS then didn't hand a picked **folder**
back to WQ Files: **Import as Backup… → Folder** and **Import Folder** did
nothing, while picking a file worked ([#72](https://github.com/kolbicz/WQFiles/issues/72)).
Install with one of the tools above, or zip the folder and pick the ZIP.

## Check your install

Open WQ Files, tap **Log** on the start screen (or **Settings → Log**). The
first lines tell you what it got:

```
App group: group.cz.kolbi.wqfiles.ABCDE12345 (entitled: …)
```

The App Group it received. "No App Group" means the signer dropped it
(iOS 26/27 then use hotd0g).

```
hotdog: the Siri Shortcuts service identifies WQ Files as "X" (from application-identifier …), installed as "Y"; LaunchServices record: yes
```

hotd0g's view of the signature. **X and Y must be the same** and the record
must be **yes**.

```
health: iOS 18.0.1: App Group=ok, Other apps' folders=ok, Sandbox access=ok, App names=ok, iOS version=ok
```

The startup check. **Other apps' folders=ok** is the one that matters.

The first line of every Log also shows the version and the build's commit,
for example `WQ Files 0.9.71 (137, d5a6681)`. Include the whole Log when you
open an issue.

## Problems we've seen, and the fix

### "No App Group"

The signer didn't add one or dropped it. On iOS 26/27 WQ Files uses hotd0g
instead, so it may still work. For worse_query, re-sign with AltStore,
SideStore or Impactor, or with a profile that contains an App Group
([#4](https://github.com/kolbicz/WQFiles/issues/4),
[#33](https://github.com/kolbicz/WQFiles/issues/33),
[#82](https://github.com/kolbicz/WQFiles/issues/82)).

### hotd0g can't connect (error 4097)

The Log shows `VoiceShortcuts XPC interrupted` several times, then
`NSCocoaErrorDomain (4097)`. The line before it says why:

| The Log says | Cause | Fix |
|---|---|---|
| `identifies WQ Files as "X" … installed as "Y"`, X ≠ Y (or X = `*`) | the signer wrote another ID into application-identifier | sign so that the IDs match; Signulous: **Match provisioning identifier** ([#95](https://github.com/kolbicz/WQFiles/issues/95), [#99](https://github.com/kolbicz/WQFiles/issues/99)) |
| `(from the signing identifier)` on iOS 16 or 17 | no application-identifier, typically WQFiles.ipa under TrollStore | install `WQFiles-trollstore.tipa` ([#94](https://github.com/kolbicz/WQFiles/issues/94)) |
| `LaunchServices record: no` | iOS hasn't registered WQ Files yet | restart; jailbroken: `uicache` |
| X = Y and `record: yes` | the service isn't running or is stuck | restart the device ([below](#every-folder-refused-after-a-while)) |

### Every folder refused after a while

Folders opened at first, then everything is refused, and the startup check
says the Siri Shortcuts service isn't answering or is refusing requests. WQ
Files 0.9.63 and older wore the service out during long scans (it kept a
sandbox extension for every folder and ran out after about 240). Update to
0.9.70 or later and **restart the device once**. On a jailbroken device,
killing `siriactionsd` (for example with CocoaTop) does the same.

If it keeps coming back on a jailbroken device, a tweak injected into
`siriactionsd` may be the cause: turn off injection for it with
[Choicy](https://github.com/opa334/Choicy) (Daemons → siriactionsd)
([#94](https://github.com/kolbicz/WQFiles/issues/94)).

### iOS 15: every folder refused in 0.9.70

A bug in 0.9.70 made hotd0g refuse every folder on iOS 15, however WQ Files
was installed. Update to 0.9.71.

### hotd0g carrier (iOS 18 and 27)

On iOS 18 and 27 hotd0g needs a FileProvider folder as a carrier. With iCloud
Drive on, it finds one itself. Otherwise open **Settings → Troubleshooting →
hotd0g Local Setup** and choose any folder under **On My iPhone** once. The
folder is only bookmarked, not read. iOS 15 to 17 don't need one.

### Every folder refused with `token cache recovery failed`

worse_query briefly swaps WQ Files' own `Library/Caches` in the App Group. If
another app signed with the **same App Group** changes that folder, WQ Files
refuses tokens rather than risk the contents. Don't sign other apps with
WQ Files' App Group. **Settings → Troubleshooting → Reset Access Cache** puts
the folder back.

### Picking a folder does nothing

See [ios-deploy and ideviceinstaller](#ios-deploy-and-ideviceinstaller).

### iOS 27.3 beta 2 and later

worse_query is patched there and WQ Files uses hotd0g automatically. It
hasn't been confirmed on 27.3 yet, and one report from the 27.3 RC shows the
service cutting WQ Files off ([#96](https://github.com/kolbicz/WQFiles/issues/96)).
If no folder opens, restart once and open an issue with the Log.

## Updating without losing data

- **Same tool, same Apple ID or certificate:** installing the new version over
  the old one keeps your data, backups and settings.
- **Another tool, another Apple ID, or a changed bundle ID** (for example
  re-signing in Signulous with Match provisioning identifier): iOS installs
  WQ Files as a **new app** with an empty container. Before switching,
  export what you keep in WQ Files (app backups are in
  `WQFiles/AppBackups`; share them out or copy them to On My iPhone).
- **TrollStore:** `WQFiles-trollstore.tipa` over `WQFiles.ipa`, or the other
  way round, keeps your data.

## What not to do

- **Don't inject dylibs or tweaks you can't read the source of** into
  WQ Files ([#13](https://github.com/kolbicz/WQFiles/issues/13)). WQ Files
  can read every other app's data, so anything running inside it can too.
- **Don't sign other apps with WQ Files' App Group**: see
  [token cache recovery failed](#every-folder-refused-with-token-cache-recovery-failed).
- **Don't add entitlements you don't need.** The Siri entitlement
  (`entitlements-hotd0g.plist`) hasn't been needed on any tested device.

## Still stuck?

[Open an issue](https://github.com/kolbicz/WQFiles/issues/new/choose) with:

- the whole **Log** (Log → share button),
- your device and iOS version,
- the tool you signed and installed with, and whether you used your own
  Apple ID, a certificate, or a signing service.

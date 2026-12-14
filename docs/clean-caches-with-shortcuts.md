# Clean caches with Shortcuts

This guide makes a shortcut that clears the caches of the apps you choose,
with one tap or automatically every night. It takes about five minutes.

WQ Files' **Clean App Caches** action empties one app's `Library/Caches` and
`tmp` folders, the same as the Cache Cleaner does for that app. Your data,
logins and settings are not touched. The shortcut below runs that action for
each app on a list.

> [!NOTE]
> The shortcut cleans only the apps on its list. It doesn't clean crash logs
> or the items you added to the Cache Cleaner yourself; use the Cache Cleaner
> in WQ Files for those.

## Step 1: Allow shortcuts to clean

In WQ Files, open **Settings** and turn on:

1. **Allow Shortcuts to Change Files** (off until you turn it on)
2. **Allow Deleting** (on unless you turned it off)

Without both, the action stops with a message that names the missing setting.

**Allow Shortcuts to Read Files** isn't needed for this shortcut: it only
cleans, it never reads files.

> [!WARNING]
> With **Allow Shortcuts to Change Files** on, any shortcut can use WQ Files'
> actions without asking each time. Only run shortcuts you made or trust.

## Step 2: Copy the bundle IDs of your apps

Shortcuts names apps by their bundle ID, such as `com.burbn.instagram`.

1. In WQ Files, open the **Cache Cleaner** (the **Clean** tab).
2. Long-press an app → **Copy Bundle ID**.
3. Paste it into a note. Repeat for every app you want cleaned, one bundle ID
   per line.

Apps with the biggest caches are usually the best ones to list: social
media, browsers, maps, streaming and chat apps.

## Step 3: Make the shortcut

1. Open the **Shortcuts** app and tap **+** for a new shortcut.
2. Tap the name at the top and call it, for example, **Clean Caches**.
3. Add a **Text** action (search for "Text"). Paste your bundle IDs into it,
   one per line:

   ```
   com.burbn.instagram
   com.zhiliaoapp.musically
   com.google.chrome.ios
   ```

4. Add **Split Text**. It should read *Split Text by New Lines*.
5. Add **Repeat with Each**. It should read *Repeat with each item in Split
   Text*.
6. Inside the repeat, add WQ Files' **Clean App Caches** (search for "Clean
   App Caches", or tap **Apps** → **WQ Files**). Tap the **App** field and
   choose **Repeat Item**.
7. Still inside the repeat, add **Add to Variable** with the variable name
   **Freed**. It adds each app's result (the bytes freed) to a list.
8. After **End Repeat**, add **Calculate Statistics**. Set it to *Sum* of
   **Freed**.
9. Add **Format File Size** with the **Statistics Result**.
10. Add **Show Notification** (or **Show Result**) with the text
    `Freed ` followed by the **Formatted File Size**.

The finished shortcut looks like this:

```
Text
  com.burbn.instagram
  com.zhiliaoapp.musically
  com.google.chrome.ios
Split Text by New Lines
Repeat with each item in Split Text
    Clean the caches of Repeat Item
    Add Clean App Caches to Freed
End Repeat
Calculate Sum of Freed
Format Statistics Result
Show notification "Freed Formatted File Size"
```

Tap **▶** to try it. WQ Files doesn't open; the notification says how much
space was freed.

Want only one app? Then skip steps 3 to 8: add **Clean App Caches** alone,
type the bundle ID into the **App** field, and show its result.

## Step 4 (optional): Run it automatically

1. In Shortcuts, open the **Automation** tab and tap **+** (or **New
   Automation**).
2. Choose **Time of Day**, for example 3:00 at night, **Daily**.
3. Choose **Run Immediately** and turn off **Notify When Run** if you don't
   want a notice each time.
4. Pick the **Clean Caches** shortcut.

Other triggers work too, such as **Charger** (when the phone is connected)
or **App** (when you close a certain app).

## If something goes wrong

- **"Allow Shortcuts to Change Files" or "Allow Deleting" is off:** turn it
  on in WQ Files' Settings (Step 1).
- **"not a valid bundle identifier" or "The app container no longer
  exists":** the bundle ID has a typo or the app was deleted. Copy it again from the Cache Cleaner, or remove that line. The
  shortcut stops at the first app that fails, so one wrong line stops the
  rest.
- **"Some items could not be removed":** the app had files open. Close the
  app (swipe it away in the app switcher) and run the shortcut again. Files
  an app holds open are kept, as in the Cache Cleaner.
- **The action waited and didn't run:** WQ Files was busy with a backup or
  restore for more than 20 seconds. Run the shortcut again later.
- **Nothing seems freed:** the app's cache was already empty, or the app
  keeps its cache somewhere else (some apps use an App Group). The Cache
  Cleaner shows what each app's cache holds.

Every run writes a line starting with `shortcut:` to the **Log** in WQ Files,
with the app and the result. Send the Log in an
[issue](https://github.com/kolbicz/WQFiles/issues) if a run fails and you
can't tell why.

The other WQ Files actions are listed in the
[README](../README.md#shortcuts).

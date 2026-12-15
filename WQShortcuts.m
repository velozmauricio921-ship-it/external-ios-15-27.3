//
//  WQShortcuts.m
//  BAIJ STORE
//
//  GPL-3.0-or-later.
//

#import "WQShortcuts.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQLocalization.h"
#import "WQUI.h"
#import <sys/stat.h>

@implementation WQShortcutResult
@end

static NSString *const kWQShortcutsChangePref = @"WQShortcutsMayChangeFiles";
static NSString *const kWQShortcutsReadPref = @"WQShortcutsMayReadFiles";
// Inside the "WQShare-" family, so the launch sweep covers these too.
static NSString *const kWQShortcutExportPrefix = @"WQShare-Shortcut-";

BOOL wq_shortcuts_may_change(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:kWQShortcutsChangePref];
}

void wq_set_shortcuts_may_change(BOOL allowed)
{
    [NSUserDefaults.standardUserDefaults setBool:allowed forKey:kWQShortcutsChangePref];
}

// Off by default (#85): reading runs without opening BAIJ STORE or asking, so an
// imported shortcut could otherwise read any app's data and send it on.
BOOL wq_shortcuts_may_read(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:kWQShortcutsReadPref];
}

void wq_set_shortcuts_may_read(BOOL allowed)
{
    [NSUserDefaults.standardUserDefaults setBool:allowed forKey:kWQShortcutsReadPref];
}

WQShortcutResult *wq_shortcut_failure(NSString *message)
{
    WQShortcutResult *result = [WQShortcutResult new];
    result.message = message.length ? message : WQLocalized(@"unknown error");
    return result;
}

static WQShortcutResult *wq_shortcut_done(NSString *path)
{
    WQShortcutResult *result = [WQShortcutResult new];
    result.ok = YES;
    result.path = path;
    return result;
}

WQShortcutResult *wq_shortcut_refusal(BOOL deleting)
{
    if (!wq_shortcuts_may_change())
        return wq_shortcut_failure(WQLocalized(@"Shortcuts may not change files. Turn on Allow Shortcuts to Change Files in the settings of BAIJ STORE."));
    if (deleting && !wq_deleting_allowed())
        return wq_shortcut_failure(WQLocalized(@"Turn on Allow Deleting on the start screen of BAIJ STORE to delete, clear or clean."));
    return nil;
}

// Shortcuts hands over text: an absolute path without "." or ".." parts and
// without a trailing slash, or nil.
static NSString *wq_shortcut_path(NSString *text)
{
    // Line breaks only (a text field or file can add one): a space at the
    // end can be part of a name.
    NSString *path = [text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    if (![path hasPrefix:@"/"] || path.length < 2) return nil;
    for (NSString *part in [[path substringFromIndex:1] componentsSeparatedByString:@"/"])
        if (!part.length || [part isEqualToString:@"."] || [part isEqualToString:@".."]) return nil;
    return path;
}

// BAIJ STORE' own container outside Documents: its temporary folder (which the
// launch sweep empties without a backup, so moving a file there deleted it
// while Allow Deleting was off), its preferences (where the Shortcuts
// switches live) and its inspectors. No action changes anything there, or
// takes anything from there. Documents stays open: the backups are in it.
static BOOL wq_shortcut_is_private(NSString *path)
{
    NSString *home = WQCanonicalVarPath(NSHomeDirectory().stringByResolvingSymlinksInPath);
    NSString *given = WQCanonicalVarPath(path);
    if (!home.length || !given.length) return NO;
    if ([given isEqualToString:home]) return YES;
    if (![given hasPrefix:[home stringByAppendingString:@"/"]]) return NO;
    NSString *documents = [home stringByAppendingPathComponent:@"Documents"];
    BOOL allowed = [given isEqualToString:documents] || [given hasPrefix:[documents stringByAppendingString:@"/"]];
    if (!allowed) wq_log(@"shortcut: %@ is inside BAIJ STORE' own container; refused", given);
    return !allowed;
}

static BOOL wq_shortcut_name_ok(NSString *name)
{
    return name.length && ![name containsString:@"/"] && ![name isEqualToString:@"."] && ![name isEqualToString:@".."] &&
        [name rangeOfString:@"\0"].location == NSNotFound;
}

// A name in `folder` that nothing uses yet: "Name", "Name 2", … (keeps the extension).
static NSString *wq_shortcut_free_name(NSString *folder, NSString *name)
{
    NSString *ext = name.pathExtension, *stem = name.stringByDeletingPathExtension;
    if (!stem.length) { stem = name; ext = @""; }
    for (NSUInteger n = 1; n < 10000; n++) {
        NSString *candidate = n == 1 ? name : [NSString stringWithFormat:@"%@ %lu", stem, (unsigned long)n];
        if (n > 1 && ext.length) candidate = [candidate stringByAppendingPathExtension:ext];
        struct stat st;
        if (!wq_stat([folder stringByAppendingPathComponent:candidate], &st)) return candidate;
    }
    return nil;
}

// Runs `work` on the app's serial I/O queue, like every file action in the
// app, so a shortcut and the app never change the same folder at once.
// A changing action that waited long behind the app's own work (a backup, a
// restore) is not run any more: Shortcuts has given up on it by then, and a
// delete or move must not happen after it was reported as failed. The
// settings are read again once it is its turn, so switching them off while
// it waits counts.
static const CFTimeInterval kWQShortcutMaxWait = 20;

WQShortcutResult *wq_shortcut_perform(NSString *what, WQShortcutGate gate, WQShortcutResult *(^work)(void))
{
    __block WQShortcutResult *result = nil;
    CFAbsoluteTime queued = CFAbsoluteTimeGetCurrent();
    dispatch_sync(wq_io(), ^{ @autoreleasepool {
        if (gate == WQShortcutGateRead) {
            if (!wq_shortcuts_may_read())
                result = wq_shortcut_failure(WQLocalized(@"Shortcuts may not read files. Turn on Allow Shortcuts to Read Files in the settings of BAIJ STORE."));
            if (result) return;
        } else {
            result = wq_shortcut_refusal(gate == WQShortcutGateDelete);
            if (!result && CFAbsoluteTimeGetCurrent() - queued > kWQShortcutMaxWait)
                result = wq_shortcut_failure(WQLocalized(@"BAIJ STORE was busy for too long, so the action was not run. Try again."));
            if (result) return;
        }
        result = work();
    } });
    wq_log(@"shortcut: %@: %@", what, result.ok ? @"OK" : (result.message ?: @"failed"));
    return result;
}

static WQShortcutResult *wq_shortcut_bad_name(void)
{
    return wq_shortcut_failure(WQLocalized(@"Invalid name"));
}

// Get File copies of this process that Shortcuts has long finished with
// (an automation can ask for many large files without BAIJ STORE ever being
// relaunched, and the launch sweep only runs then).
static void wq_shortcut_sweep_exports(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *tmp = NSTemporaryDirectory();
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-10 * 60];
    for (NSString *name in [fm contentsOfDirectoryAtPath:tmp error:nil] ?: @[]) {
        if (![name hasPrefix:kWQShortcutExportPrefix]) continue;
        NSString *dir = [tmp stringByAppendingPathComponent:name];
        NSDate *made = [fm attributesOfItemAtPath:dir error:nil][NSFileCreationDate];
        if (made && [made compare:cutoff] == NSOrderedAscending) [fm removeItemAtPath:dir error:nil];
    }
}

// Copy and Move take data out of the place it was in, also into a folder the
// Files app shows: with reading off, that was a way to read it anyway (#85).
// So they need both switches. Checked again on the I/O queue, like the gates
// in wq_shortcut_perform: a switch can be turned off while an action waits.
static WQShortcutResult *wq_shortcut_read_refusal(void)
{
    if (wq_shortcuts_may_read()) return nil;
    return wq_shortcut_failure(WQLocalized(@"Shortcuts may not read files. Turn on Allow Shortcuts to Read Files in the settings of BAIJ STORE."));
}

static WQShortcutResult *wq_shortcut_bad_path(void)
{
    return wq_shortcut_failure(WQLocalized(@"Invalid file path"));
}

WQShortcutResult *wq_shortcut_list(NSString *folderText)
{
    NSString *folder = wq_shortcut_path(folderText);
    if (!folder) return wq_shortcut_bad_path();
    return wq_shortcut_perform([@"list " stringByAppendingString:folder], WQShortcutGateRead, ^WQShortcutResult *{
        NSString *error = nil;
        NSArray<NSString *> *names = wq_list(folder, &error);
        if (!names) return wq_shortcut_failure(error);
        NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:names.count];
        for (NSString *name in [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
            [paths addObject:[folder stringByAppendingPathComponent:name]];
        WQShortcutResult *result = wq_shortcut_done(folder);
        result.paths = paths;
        return result;
    });
}

WQShortcutResult *wq_shortcut_export(NSString *pathText)
{
    NSString *path = wq_shortcut_path(pathText);
    if (!path) return wq_shortcut_bad_path();
    return wq_shortcut_perform([@"get " stringByAppendingString:path], WQShortcutGateRead, ^WQShortcutResult *{
        struct stat st;
        if (!wq_stat(path, &st)) return wq_shortcut_failure(WQLocalized(@"Not found."));
        if (!S_ISREG(st.st_mode)) return wq_shortcut_failure(WQLocalized(@"BAIJ STORE can't open this file."));
        // Earlier copies go after ten minutes; what a quit leaves is swept at
        // launch once it is an hour old (wq_share_sweep_stale_exports).
        wq_shortcut_sweep_exports();
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[kWQShortcutExportPrefix stringByAppendingString:NSUUID.UUID.UUIDString]];
        if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil])
            return wq_shortcut_failure(nil);
        NSString *local = [dir stringByAppendingPathComponent:path.lastPathComponent];
        NSString *error = nil;
        if (!wq_copy_to_local(path, local, &error)) {
            [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
            return wq_shortcut_failure(error);
        }
        return wq_shortcut_done(local);
    });
}

WQShortcutResult *wq_shortcut_copy(NSString *pathText, NSString *folderText)
{
    WQShortcutResult *refusal = wq_shortcut_refusal(NO) ?: wq_shortcut_read_refusal();
    if (refusal) return refusal;
    NSString *path = wq_shortcut_path(pathText), *folder = wq_shortcut_path(folderText);
    if (!path || !folder || wq_shortcut_is_private(path) || wq_shortcut_is_private(folder)) return wq_shortcut_bad_path();
    return wq_shortcut_perform([NSString stringWithFormat:@"copy %@ to %@", path, folder], WQShortcutGateChange, ^WQShortcutResult *{
        WQShortcutResult *noReading = wq_shortcut_read_refusal();
        if (noReading) return noReading;
        struct stat st;
        if (!wq_stat(path, &st)) return wq_shortcut_failure(WQLocalized(@"Not found."));
        // A same-named item there is kept; the copy gets "Name 2".
        NSString *name = wq_shortcut_free_name(folder, path.lastPathComponent);
        if (!name) return wq_shortcut_failure(WQLocalized(@"No free name in this folder"));
        NSString *destination = [folder stringByAppendingPathComponent:name];
        NSString *error = nil;
        BOOL ok = S_ISDIR(st.st_mode) ? wq_copy_tree_new(path, destination, nil, &error)
                                      : wq_create_file_from(destination, path, &error);
        return ok ? wq_shortcut_done(destination) : wq_shortcut_failure(error);
    });
}

WQShortcutResult *wq_shortcut_move(NSString *pathText, NSString *folderText)
{
    WQShortcutResult *refusal = wq_shortcut_refusal(NO) ?: wq_shortcut_read_refusal();
    if (refusal) return refusal;
    NSString *path = wq_shortcut_path(pathText), *folder = wq_shortcut_path(folderText);
    if (!path || !folder || wq_shortcut_is_private(path) || wq_shortcut_is_private(folder)) return wq_shortcut_bad_path();
    return wq_shortcut_perform([NSString stringWithFormat:@"move %@ to %@", path, folder], WQShortcutGateChange, ^WQShortcutResult *{
        WQShortcutResult *noReading = wq_shortcut_read_refusal();
        if (noReading) return noReading;
        NSString *error = nil;
        // Never replaces an item of the same name there.
        if (!wq_move(path, folder, &error)) return wq_shortcut_failure(error);
        return wq_shortcut_done([folder stringByAppendingPathComponent:path.lastPathComponent]);
    });
}

WQShortcutResult *wq_shortcut_rename(NSString *pathText, NSString *newName)
{
    WQShortcutResult *refusal = wq_shortcut_refusal(NO);
    if (refusal) return refusal;
    NSString *path = wq_shortcut_path(pathText);
    if (!path || wq_shortcut_is_private(path)) return wq_shortcut_bad_path();
    if (!wq_shortcut_name_ok(newName)) return wq_shortcut_bad_name();
    return wq_shortcut_perform([NSString stringWithFormat:@"rename %@ to %@", path, newName], WQShortcutGateChange, ^WQShortcutResult *{
        NSString *error = nil;
        if (!wq_rename(path, newName, &error)) return wq_shortcut_failure(error);
        return wq_shortcut_done([path.stringByDeletingLastPathComponent stringByAppendingPathComponent:newName]);
    });
}

WQShortcutResult *wq_shortcut_new_folder(NSString *folderText, NSString *name)
{
    WQShortcutResult *refusal = wq_shortcut_refusal(NO);
    if (refusal) return refusal;
    NSString *folder = wq_shortcut_path(folderText);
    if (!folder || wq_shortcut_is_private(folder)) return wq_shortcut_bad_path();
    if (!wq_shortcut_name_ok(name)) return wq_shortcut_bad_name();
    return wq_shortcut_perform([NSString stringWithFormat:@"new folder %@ in %@", name, folder], WQShortcutGateChange, ^WQShortcutResult *{
        NSString *created = [folder stringByAppendingPathComponent:name];
        NSString *error = nil;
        return wq_create_dir(created, &error) ? wq_shortcut_done(created) : wq_shortcut_failure(error);
    });
}

WQShortcutResult *wq_shortcut_save(NSString *localFile, NSString *folderText, NSString *name, BOOL replace)
{
    WQShortcutResult *refusal = wq_shortcut_refusal(NO);
    if (refusal) return refusal;
    NSString *folder = wq_shortcut_path(folderText);
    if (!folder || !localFile.length || wq_shortcut_is_private(folder)) return wq_shortcut_bad_path();
    if (!wq_shortcut_name_ok(name)) return wq_shortcut_bad_name();
    return wq_shortcut_perform([NSString stringWithFormat:@"save %@ in %@%@", name, folder, replace ? @" (replacing)" : @""], WQShortcutGateChange, ^WQShortcutResult *{
        NSString *wanted = [folder stringByAppendingPathComponent:name];
        struct stat st;
        NSString *error = nil;
        if (replace && wq_stat(wanted, &st)) {
            if (!S_ISREG(st.st_mode)) return wq_shortcut_failure(WQLocalized(@"BAIJ STORE can't open this file."));
            // The file from before is kept in Backups first, as when the app replaces one.
            return wq_write_from_file(wanted, localFile, &error) ? wq_shortcut_done(wanted) : wq_shortcut_failure(error);
        }
        NSString *free = wq_shortcut_free_name(folder, name);
        if (!free) return wq_shortcut_failure(WQLocalized(@"No free name in this folder"));
        NSString *destination = [folder stringByAppendingPathComponent:free];
        return wq_create_file_from(destination, localFile, &error) ? wq_shortcut_done(destination) : wq_shortcut_failure(error);
    });
}

WQShortcutResult *wq_shortcut_delete(NSString *pathText)
{
    WQShortcutResult *refusal = wq_shortcut_refusal(YES);
    if (refusal) return refusal;
    NSString *path = wq_shortcut_path(pathText);
    if (!path || wq_shortcut_is_private(path)) return wq_shortcut_bad_path();
    return wq_shortcut_perform([@"delete " stringByAppendingString:path], WQShortcutGateDelete, ^WQShortcutResult *{
        struct stat st;
        if (!wq_stat(path, &st)) return wq_shortcut_failure(WQLocalized(@"Not found."));
        NSString *error = nil;
        // Folders: container roots and the folders above them are refused,
        // and every file is backed up first (one unit in Recently Deleted).
        BOOL ok = S_ISDIR(st.st_mode) ? wq_delete_tree(path, nil, nil, NULL, NULL, &error) : wq_delete(path, &error);
        return ok ? wq_shortcut_done(path) : wq_shortcut_failure(error);
    });
}

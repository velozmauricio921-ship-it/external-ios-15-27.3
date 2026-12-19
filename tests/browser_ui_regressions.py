#!/usr/bin/env python3
"""Static regression checks for UIKit-only browser and sharing paths."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
main = (ROOT / "main.m").read_text(encoding="utf-8")
sharing = (ROOT / "WQSharing.m").read_text(encoding="utf-8")
ui = (ROOT / "WQUI.m").read_text(encoding="utf-8")
header = (ROOT / "WQSharing.h").read_text(encoding="utf-8")
web = (ROOT / "WQWebServer.m").read_text(encoding="utf-8")
patches = (ROOT / "WQPatch.m").read_text(encoding="utf-8")
auth_gate = (ROOT / "WQAuthGate.m").read_text(encoding="utf-8")
build_script = (ROOT / "build.sh").read_text(encoding="utf-8")


def require(text: str, needle: str, label: str) -> None:
    if needle not in text:
        raise AssertionError(f"missing {label}: {needle}")


def forbid(text: str, needle: str, label: str) -> None:
    if needle in text:
        raise AssertionError(f"stale {label}: {needle}")


require(main, "BOOL _scanNeedsRefresh;", "scan refresh state")
require(main, "int main(int argc, char *argv[])", "application entry point")
require(main, "@implementation WQDirViewController", "directory browser implementation")
require(main, "BOOL wq_is_favorite(NSString *path)", "favorite lookup implementation")
require(main, "void wq_set_favorite(NSString *path, NSString *_Nullable title, BOOL readOnly, BOOL add)",
    "favorite mutation implementation")
require(main, "wq_baij_store_auth_setup(self, window);", "KeyAuth gate is installed for each scene")
require(main, "window.rootViewController = gate;", "login gate precedes the app UI")
require(main, "strongDelegate.window.rootViewController = wq_make_root_view_controller();", "successful login opens the app")
auth_callback = main.split("gate.onAuthenticated = ^", 1)[1].split("gate.onAuthenticationExpired", 1)[0]
if auth_callback.index("if (!wq_auth_has_valid_session())") > auth_callback.index("strongDelegate.window.rootViewController = wq_make_root_view_controller();"):
    raise AssertionError("the scene must recheck the KeyAuth session before opening the app")
forbid(auth_callback, "wq_open_patches_after_login", "automatic navigation to Patches after login")
design_rebuild = main.split("static void wq_apply_design(void)", 1)[1].split("#pragma mark - Full scan", 1)[0]
require(design_rebuild, "if (!wq_auth_has_valid_session())", "design changes cannot reopen the app without a valid KeyAuth session")
tabs = main.split("@implementation WQPrismTabController", 1)[1].split("#pragma mark - Classic start screen", 1)[0]
require(tabs, 'WQPatchViewController *aim = [[WQPatchViewController alloc] initWithSubcategory:@"Aim"];', "Aim has its own patch catalogue")
require(tabs, 'WQPatchViewController *holos = [[WQPatchViewController alloc] initWithSubcategory:@"Holos"];', "Holos has its own patch catalogue")
require(tabs, 'WQPatchViewController *texturas = [[WQPatchViewController alloc] initWithSubcategory:@"Texturas"];', "Texturas has its own patch catalogue")
require(tabs, 'initWithTitle:@"Texturas"', "Texturas remains a category label")
require(tabs, 'initWithTitle:@"External"', "the primary bottom tab is labeled External")
require(tabs, 'image:[UIImage systemImageNamed:@"scope"] tag:0', "Aim is the primary bottom tab")
require(tabs, "self.viewControllers = @[aimNav, holosNav, texturasNav, cleanNav, homeNav];", "Holos and Texturas follow Aim")
require(tabs, "self.selectedIndex = 0;", "the app starts on Patches")
require(tabs, 'WQLocalizedNullable(@"Home")', "the former Home tab remains localized as Registro")
require(main, "strongDelegate.window.rootViewController = strongGate;", "expired login returns to the gate")
require(main, "wq_install_preloaded_patches();", "bundled patches import at app launch")
require(main, "wq_prepare_backup_storage();", "legacy backups migrate before app launch")
require(patches, "scheduledTimerWithTimeInterval:60", "server patches refresh while catalog is open")
require(patches, "[_serverSyncTimer invalidate];", "server patches refresh stops when catalog closes")
require(patches, "wq_patch_reconcile_server_packages(serverPackages, serverIDs)", "server package list reconciles removed imports")
require(patches, "wq_patch_subcategory_for_name", "legacy packages receive a category")
require(patches, 'patch[@"subcategory"] isEqualToString:_subcategory', "patch tabs filter by category")
require(patches, "wq_patch_store_subcategory_if_missing(folder, _subcategory)", "DM imports retain their selected category")
require(patches, "gWQPatchServerSyncInFlight", "category tabs share one server sync")
require(patches, "NSString *restoreError = wq_patch_restore(patch);", "a removed server patch is restored before local deletion")
require(patches, "patch[@\"serverPackageID\"]", "server deletion never matches local-only patches")
require(patches, "if (!packageID.length || [availableIDs containsObject:packageID]) continue;",
    "server-owned patches reconcile even if the defaults index is missing")
require(patches, "if (candidates.count != 1) continue;", "legacy server imports are matched only when their name is unique")
require(patches, "metadata[@\"serverPackageID\"] = packageID;", "legacy server imports acquire ownership before reconciliation")
require(patches, 'metadata[@"subcategory"] = subcategory;', "server category edits update already-imported patch metadata")
patch_apply = patches.split("static NSString *wq_patch_apply(", 1)[1].split("static NSString *wq_patch_restore(", 1)[0]
patch_restore = patches.split("static NSString *wq_patch_restore(", 1)[1].split("static NSSet<NSString *> *wq_patch_reconcile_server_packages", 1)[0]
for operation, body in (("apply", patch_apply), ("restore", patch_restore)):
    require(body, "wq_write_from_file_with_backup(destination,", f"patch {operation} captures a transaction backup")
    require(body, "&transactionBackup, &error)", f"patch {operation} receives its transaction backup unit")
    require(body, "wq_patch_discard_write_backup(transactionBackup, patch[@\"name\"]);",
        f"patch {operation} deletes the redundant backup after success")
require(patches, '#import <ImageIO/ImageIO.h>', "Patches can decode the supplied GIF")
require(patches, "CGImageSourceCreateWithURL", "Patches decodes the animated banner")
require(patches, 'URLForResource:@"PatchesBanner" withExtension:@"gif"', "Patches header loads the provided GIF")
require(patches, 'api/v1/packages/banner', "Patches downloads the GIF for the authenticated IPA profile")
require(patches, 'api/v1/packages/card-background', "Patches downloads the per-profile patch-card GIF")
require(patches, 'WQAuthProfileID', "the cached banner is keyed to the IPA profile")
require(patches, 'wq_patch_profile_gif_cache_path(@"PatchBanners")', "the remote banner stays in its private cache")
require(patches, 'wq_patch_profile_gif_cache_path(@"PatchCardBackgrounds")', "the card GIF uses a separate private cache")
require(patches, "[weakSelf syncServerCardBackground];", "patch cards refresh their profile GIF")
require(patches, 'categoryTitle.text = _subcategory.uppercaseString;', "category hero title is prominent over the main GIF")
require(patches, "UIImage animatedImageWithImages:frames duration:duration", "Patches renders the GIF animation")
require(patches, 'URLForResource:@"PatchCardBackground" withExtension:@"gif"', "patch cards load the supplied background GIF")
require(patches, "return (NSInteger)_patches.count;", "each patch uses a full-width table row")
require(patches, "[transparentAppearance configureWithTransparentBackground]", "banner can extend beneath the navigation bar")
require(patches, "self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;",
    "banner controls its top inset below the status bar")
require(patches, "bannerFrame.heightAnchor constraintEqualToConstant:190", "hero banner fills the enlarged upper region")
require(patches, "bannerFrame.leadingAnchor constraintEqualToAnchor:header.leadingAnchor", "banner spans edge to edge")
require(patches, "content.topAnchor constraintEqualToAnchor:bannerFrame.bottomAnchor constant:12",
    "brand content stays separated below the banner")
require(patches, 'UIImageView *brandIcon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"AppIcon1024"]];',
    "BAIJ STORE logo remains beside the brand title")
require(patches, 'self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;',
    "large Patches title is removed")
require(patches, 'addButton.menu = _addMenu;', "the plus menu moves into the BAIJ STORE header")
require(patches, "if (!UIAccessibilityIsReduceMotionEnabled())", "GIF animation respects Reduce Motion")
require(build_script, 'cp "$ROOT/icons/AppIcon1024.png" "$APP/AppIcon1024.png"',
    "build packages the BAIJ STORE icon as a loadable image resource")
require(build_script, 'PATCHES_BANNER_SOURCE="$ROOT/Resources/PatchesBanner.gif"',
    "build prefers the optimized Patches GIF")
require(build_script, 'PATCHES_BANNER_SOURCE="$ROOT/icons/src/IMG_7378.gif"',
    "build falls back to the source GIF in icons/src")
require(build_script, 'cp "$PATCHES_BANNER_SOURCE" "$APP/PatchesBanner.gif"',
    "build packages the Patches GIF")
require(build_script, 'PATCH_CARD_BACKGROUND_SOURCE="$ROOT/icons/src/segundo.gif"', "build uses segundo.gif as the patch-card background")
require(build_script, 'cp "$PATCH_CARD_BACKGROUND_SOURCE" "$APP/PatchCardBackground.gif"', "build packages the patch-card GIF")
require(build_script, "-framework ImageIO", "build links the GIF decoder framework")
require(build_script, 'cmp -s "$ROOT/icons/AppIcon1024.png" "$app_path/AppIcon1024.png"',
    "build validates the packaged BAIJ STORE icon resource")
require(build_script, 'cmp -s "$PATCHES_BANNER_SOURCE" "$app_path/PatchesBanner.gif"',
    "build validates the packaged Patches GIF")
require(build_script, 'cmp -s "$ROOT/icons/src/segundo.gif" "$app_path/PatchCardBackground.gif"',
    "build validates the packaged patch-card GIF")
require(patches, 'UIImageView *bolt = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"bolt.fill"]];',
    "patch cards retain the lightning symbol")
forbid(patches, 'systemImageNamed:@"key.horizontal.fill"', "key symbol in Patches branding")
require(auth_gate, 'UIImageView *keyIcon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"AppIcon1024"]];',
    "license field uses the BAIJ STORE icon asset")
forbid(auth_gate, 'systemImageNamed:@"key.fill"', "generic key mark in the license field")
forbid(auth_gate, 'systemImageNamed:@"key.horizontal.fill"', "generic key fallback in the login logo")
require(auth_gate, "if (!wq_auth_has_valid_session()) return nil;", "license expiry is bound to the active HWID session")
complete_auth = auth_gate.split("- (void)completeAuthenticationForLicense:", 1)[1].split("- (void)beginSessionMonitoring", 1)[0]
require(complete_auth, "!wq_auth_session_is_valid(cleanLicense) || !wq_auth_access_token().length",
    "login completion refuses invalid sessions and missing KeyAuth tokens")
require(patches, 'NSDate *keyExpiryDate = wq_auth_license_expiry_date();', "Device Status reads the confirmed license expiry")
require(patches, '@[@"hourglass", @"Key", keyTimeRemaining', "Device Status shows compact remaining license time")
apps_source = (ROOT / "WQApps.m").read_text(encoding="utf-8")
forbid(apps_source, "pickBackupToShare", "external backup sharing from Apps")
forbid(apps_source, "wq_share_folder", "external backup sharing from Apps")
forbid(main, "WQ Files", "old in-app product name")
forbid(main, "WQ FILES", "old uppercase product name")
forbid(main, '@"About"', "removed About setting")
forbid(main, '@"Check for Updates"', "removed update setting")
require(main, "return section == 0 ? 10 : section == 1 ? 6", "Prism settings row counts")
home_interface = main.split("- (void)buildInterface\n{", 1)[1].split("- (void)buildHomeSections", 1)[0]
for hidden_section in ("_homeSections", "_favoritesHeader", "_favoritesRail", "_systemSection"):
    require(home_interface, f"{hidden_section}.hidden = YES;", f"Home hides {hidden_section}")
require(main, "if (section == 2) return 11;", "classic settings row count")
require(main, "row == 7 ? 5 : row > 3 ? row - 1 : row", "classic settings row mapping")
require(main, "_scanNeedsRefresh || _lastReloadFinished <= 0", "restart after canceled scan or stale metadata")
require(main, "self->_scanStatus = nil;", "canceled scan status cleanup")
require(main, "self->_scanInFlight = NO;", "scan completion state cleanup")
require(main, "self->_error = (names || childPaths != nil) ? nil", "empty enumeration success")
require(main, "item.isRegular = S_ISREG(st.st_mode);", "regular-file metadata")
require(main, "Only regular files can be viewed.", "special-file view refusal")
require(main, "wq_backup_original_path(item.path)", "typed backup path derivation")
require(main, "initWithPath:wq_backup_root() title:WQLocalizedNullable(@\"File Backups\")", "Backups root navigation")
require(main, "if (!_version)", "nil editor version refusal")
forbid(main, "childPaths.count) ? nil : error", "count-based enumeration success check")
health_present = main.split("- (void)presentPendingHealthFailure", 1)[1].split("// Each set of warnings", 1)[0]
require(health_present, "if (![self healthFailureCanPresent])", "startup failure waits for an idle start screen")
forbid(health_present, "while (host.presentedViewController)", "startup failure presented over open actions")
forbid(main, "wq_backup_root().stringByDeletingLastPathComponent title:@\"Backups\"", "parent-path Backups navigation")
forbid(main, "item.isDir = S_ISDIR(target.st_mode);", "symlink target directory override")
require(main, "BAIJ STORE does not follow symbolic links", "symlink UI contract")
require(main, "latest.bundleID ?: latest.label", "copy identifier uses the identifier")
require(main, "@\"App Backups\"", "App Backups shortcut")
require(main, "wq_delete_backup", "explicit backup management deletion")
require(main, "wq_backup_unit_deletable", "backup units are selectable")
require(main, "@\"Select Backups\"", "backup multi-selection mode")
require(main, "deleteSelectedBackups", "multi-backup deletion action")
require(main, "Selected: %lu. This permanently removes the selection",
        "plural-neutral backup deletion warning")
directory_reload = main.split("- (void)userRefresh\n", 1)[1].split("NSUInteger generation", 1)[0]
if directory_reload.index("[_sizeCancellation cancel]") >= directory_reload.index("wq_folder_size_forget(_path)"):
    raise AssertionError("folder size refresh must cancel before invalidating its cache")
size_store = main.split("static void wq_folder_size_store", 1)[1].split("static void wq_folder_size_forget", 1)[0]
require(size_store, "@synchronized (cache) {\n        if (cancellation.isCancelled) return;",
        "cancelled folder measurements cannot repopulate the cache")
require(web, "NSString *language = WQLanguageInUse();", "browser uses the app's selected language")
require(web, 'lang=\\"%@\\" dir=\\"%@\\"', "browser uses the selected language's text direction")
require(main, "@\"Delete Backup…\"", "single backup deletion action")
shortcuts = (ROOT / "WQShortcuts.m").read_text(encoding="utf-8")
apps = (ROOT / "WQApps.m").read_text(encoding="utf-8")
# Every changing Shortcuts action refuses BAIJ STORE' own container outside
# Documents: a file moved into its tmp was deleted by the launch sweep.
for action in ("copy", "move", "rename", "new_folder", "save", "delete"):
    body = shortcuts.split(f"WQShortcutResult *wq_shortcut_{action}(", 1)[1].split("\nWQShortcutResult *", 1)[0]
    if "wq_shortcut_is_private(" not in body:
        raise AssertionError(f"Shortcuts {action} must refuse BAIJ STORE' own container")
# Copy and Move can take a file out of an app's data: they need the read
# switch as well, before queueing and again on the I/O queue.
for action in ("copy", "move"):
    body = shortcuts.split(f"WQShortcutResult *wq_shortcut_{action}(", 1)[1].split("\nWQShortcutResult *", 1)[0]
    if body.count("wq_shortcut_read_refusal()") != 2:
        raise AssertionError(f"Shortcuts {action} must check Allow Shortcuts to Read Files twice")
access = (ROOT / "WQAccess.m").read_text(encoding="utf-8")
require(access, 'NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory', "backup roots use private app storage")
require(access, 'stringByAppendingPathComponent:@"Backups"', "file backups use the private Backups root")
require(access, 'stringByAppendingPathComponent:@"AppBackups"', "app backups use the private AppBackups root")
require(access, "wq_migrate_backup_root(legacyFiles, privateFiles", "legacy file backups migrate")
require(access, "wq_migrate_backup_root(legacyApps, privateApps", "legacy app backups migrate")
require(access, "return gWQBackupRoot;", "file backup root follows private migration")
require(access, "return gWQAppBackupRoot;", "app backup root follows private migration")
forbid(main, "also visible in the Files app", "backup visibility claim")
forbid((ROOT / "WQApps.m").read_text(encoding="utf-8"), "are visible in the Files app", "app backup visibility claim")
forbid((ROOT / "README.md").read_text(encoding="utf-8"), "reachable in the Files app", "backup visibility documentation")
forbid((ROOT / "README.md").read_text(encoding="utf-8"), "also in the Files app", "app backup visibility documentation")
cache = (ROOT / "WQCache.m").read_text(encoding="utf-8")
# "worse_query only" counts only where worse_query can work; the reverse
# condition left folders unopenable where hotd0g is the only route.
require(access, "wq_hotdog_supports(key) && (!worsened || route != WQAccessRouteWorseQueryOnly);",
        "wq_grant applies the route preference only where worse_query works")
cache_scan = cache.split("for (NSString *c in containers) {", 1)[1].split("WQCacheMeasureDirectory", 1)[0]
if "isEqualToString:ownHome]) continue;" not in cache_scan:
    raise AssertionError("the Cache Cleaner must leave BAIJ STORE' own container out")
restore_action = apps.split("WQShortcutResult *wq_shortcut_restore_backup(", 1)[1].split("\nWQShortcutResult *", 1)[0]
if "manifest[kBackupTakenWhileChanging] isEqual:@YES" not in restore_action:
    raise AssertionError("Shortcuts restore must refuse a copy taken while the app was writing")
# Before iOS 17 the empty state shares the table's background view with the
# new design's backdrop: it must go through the helper that keeps both.
for name, text in (("main.m", main), ("WQApps.m", apps)):
    if "tableView.backgroundView = " in text:
        raise AssertionError(f"{name} sets a table background view directly; use wq_set_table_empty_state")
require(main, "BOOL ownBack = left.count == 1 && left.firstObject.tag == kWQBackActionItemTag;",
        "iOS 15: Home is added next to an editor's own Back button")
hotdog = (ROOT / "WQHotdog.m").read_text(encoding="utf-8")
launch_services = (ROOT / "WQLaunchServices.m").read_text(encoding="utf-8")
# The app no longer polls GitHub or displays an update banner.
forbid(main, "wq_check_for_update", "GitHub update polling")
forbid(main, "WQUpdateAvailable", "cached update banner state")
forbid(main, "BAIJ STORE %@ is available", "update banner")
forbid(main, "Check for Updates", "update setting")
# hotd0g: a lost or silent service ends the connection instead of costing a
# timeout per folder, and a stale connection cannot clear the current one.
require(hotdog, "id<WQHDVoiceShortcuts> proxy = [connection remoteObjectProxyWithErrorHandler:", "each resolve has its own error handler")
require(hotdog, "gHDLastConnectFailure = CFAbsoluteTimeGetCurrent();\n        // 4097", "a failed resolve drops the connection")
require(hotdog, "if ((__bridge const void *)gConnection == identity) {", "invalidation only clears its own connection")
require(hotdog, "wq_hd_hold_extra(wq_hd_consume_scope(scope), @\"Mobile Documents bootstrap\");", "the bootstrap extension is not leaked")
require(hotdog, "now - gHDLastCarrierAttempt < kWQHDCarrierSearchRetry", "the automatic carrier search is not repeated every few seconds")
require(access, "for (NSNumber *handle in gGrants.allValues) wq_release_handle(handle.longLongValue);", "changing the route drops cached grants")
require(main, ": !wq_worse_query_available() && wq_hotdog_service_refused() ? WQLocalized(", "the restart hint only shows where hotd0g is in use")
require(launch_services, "if (searched) *searched = bestPath != nil || searchedDaemons;", "a store search that found nothing is not repeated at once")
# A backup without a checklist never said which parts the app had: restoring
# it must not empty the part it lacks.
require(apps, "BOOL purgeMissing = manifest != nil && WQAppsSupportRestorePurgesMissingPart(manifest[@\"Reason\"]);",
        "a legacy backup does not empty a part it lacks")
require(apps, "if (_mutating) { [self.refreshControl endRefreshing]; return; }", "pull to refresh waits for a running restore")
require(apps, "_busy = _scanning || _mutating;", "a scan cannot unlock the list under a running restore")
webserver = (ROOT / "WQWebServer.m").read_text(encoding="utf-8")
require(webserver, "BAIJ STORE · %@", "Wi-Fi sharing brand")
forbid(webserver, "WQ FILES", "old Wi-Fi sharing brand")
require(webserver, "NSTimeInterval lockout = WQWebAuthLockout(++_authFailures);", "wrong Wi-Fi passwords lead to a lockout")
require(webserver, "if (attempt && blockedFor > 0) {", "a locked-out sign-in is refused before the password is looked at")
for name in ("WQSQLiteViewer.m", "WQSQLiteSave.m"):
    text = (ROOT / name).read_text(encoding="utf-8")
    if "@(sqlite3_errmsg" in text or "@((const char *)" in text:
        raise AssertionError(f"{name}: SQLite text must go through WQSQLiteString (nil for non-UTF-8 bytes)")
require((ROOT / "WQPlistEditor.m").read_text(encoding="utf-8"), "if (shared && !WQPCountNodes(shared, &budget)) {",
        "the plist editor counts values before making the editable copy")
require((ROOT / "WQInspector.m").read_text(encoding="utf-8"), "wq_inspector_plain(plist, 0, &budget)", "inspectors get a bounded copy of a plist")
require(ui, "wq_alert_not_shown(title, message,", "a message that cannot be shown goes to the Log")
require(main, "- (void)placeFavorites", "Favorites can be placed at the top of the start screen")
require(main, "CGFloat bottom = wq_content_bottom_inset(self);", "the bottom inset follows the tab bar")
# Second batch of review fixes.
require(access, "wq_grants_make_room();\n            gGrants[key] = @(handle);", "a grant is only evicted when a new one is stored")
if access.count("wq_grants_make_room();") < 2:
    raise AssertionError("every stored grant makes room first")
require(access, "if (!ok && wq_error_is_refusal(copyError) && wq_grant(src) &&", "a failed copy is retried only after a refusal")
require(access, "if (count.regular + count.other + folders >= limit) { limited = YES; break; }", "folders count toward the tree count limit")
require(access, "if (fchflags(parent, parentStat.st_flags) != 0)", "a folder's lock flags are put back after a purge")
require(access, "rc = fchmod(item, wanted);", "permissions are changed through the checked descriptor")
require(access, "NSMutableData *scratch = [NSMutableData dataWithLength:kWQMeasureBufferSize];", "one measure buffer per walk")
require(apps, "else [self refreshBackups];", "a backup-only action does not rescan every container")
require(apps, "if ([backup[@\"reason\"] isEqual:kBackupReasonBeforeRestore]) continue;", "List App Backups leaves out before-restore copies")
if "wq_backup_listing(backup);\n    BOOL group" in apps:
    raise AssertionError("Compare must read the backup's files, not its recorded list")
require(main, "if (!_sortedAll || sortedBy != _sortedBy) {", "a folder is sorted once, not per search keystroke")
require(main, "dispatch_async(countQueue, ^{", "the Delete count does not run on the shared I/O queue")
syntax = (ROOT / "WQSyntax.m").read_text(encoding="utf-8")
if "^\\\\s*" in syntax:
    raise AssertionError("WQSyntax.m: a line-start rule with \\s* runs over line breaks (quadratic on blank lines)")
require(syntax, "options:NSMatchingReportProgress", "highlighting can be cancelled between matches")
sqlite_save = (ROOT / "WQSQLiteSave.m").read_text(encoding="utf-8")
require(sqlite_save, "original = WQCanonicalVarPath(original);", "a database reached through /var can be saved")
require(webserver, "[_addresses countForObject:address] >= kWQWebMaxPerAddress", "one address cannot take every connection")
require(webserver, "gone = WQWebClientGone(fd);", "a ZIP stops when the browser has left")
# Fixes from the code review of December 12.
require(main, "NSUInteger failed = wq_move_batch(paths, identities, dest, &first);", "multi-select Move goes through wq_move_batch")
if "wq_move_set_member_expecting" in main + access or "wholeSet" in access:
    raise AssertionError("no move may skip the pending -wal check for a selected SQLite set")
if "wq_purge_contents_cancellable(record.path" in cache:
    raise AssertionError("the Cache Cleaner must not empty a target by path alone")
for action in ("clean_caches", "clean_all_caches"):
    if f"wq_shortcut_{action}(" in apps:
        body = apps.split(f"WQShortcutResult *wq_shortcut_{action}(", 1)[1].split("\nWQShortcutResult *", 1)[0]
        if "wq_purge_contents(" in body:
            raise AssertionError(f"Shortcuts {action} must empty the folder it looked at, not a path")
clear = apps.split("- (void)clear:(WQAppItem *)app", 1)[1].split("- (void)confirmClear:", 1)[0]
if clear.count("wq_deleting_allowed()") < 3:
    raise AssertionError("Clear Data re-reads Allow Deleting on the queue and before each part")
if "wq_write_from_file(dest, source, error)" in main:
    raise AssertionError("single-file import must not replace a file whose version is unknown")
require(main, "- (UIViewController<WQUnsavedEditing> *)wq_editorToAskBeforeHomeSkipping:(NSHashTable *)asked",
        "Home and tab reselect ask every screen with unsaved changes, not only the top one")
runner = (ROOT / "tests/run_access_safety_tests.sh").read_text(encoding="utf-8")
require(runner, 'grep -E "^compile_run $test( |\\$)" tests/run_all_tests.sh', "the standalone runner takes its sources from the main suite")
require(main, "shouldSelectViewController:(UIViewController *)viewController",
        "re-tapping a tab asks before leaving an editor with unsaved changes")
require(main, "self.delegate = self;\n    self.tabBar.tintColor", "the tab controller is its own delegate")
require(apps, "installed = wq_install_part(src, dst, YES, &error);",
        "a confirmed restore installs over a part that does not hold still")
require(apps, "BOOL lenient = [safetyManifest[kBackupTakenWhileChanging] isEqual:@YES];",
        "rollback from a copy taken while the app wrote does not require it to hold still")
require(apps, "if (manifest != nil && WQAppsSupportRestorePurgesMissingPart(manifest[@\"Reason\"])) {\n        for (NSString *part in WQAppsSupportBackupParts(bundleID)) {\n            if ([parts containsObject:part]) continue;",
        "compare lists what a restore removes from a part the backup lacks")
require((ROOT / "WQAccess.m").read_text(encoding="utf-8"), "BOOL moved = !error && wq_move_expecting(path, destDir, identity, &error);",
        "Move Here revalidates the picked identity")
require(main, "wq_delete_tree_expecting(path, wq_identity_at(identities, i)", "folder delete revalidates the selected identity")
require(main, "wq_rename_expecting(item.path, name, item.identity", "rename revalidates the listed identity")
favorites = main.split("static NSArray<NSDictionary *> *wq_favorites(void)", 1)[1].split("static NSUInteger wq_favorite_index", 1)[0]
require(favorites, '[entry[@"path"] isKindOfClass:NSString.class]', "stored favorites are type-checked")
require(main, "links or special files (pipes, sockets) are removed without a backup", "delete confirmation discloses unbacked entries")
forbid(main, "wq_tree_count(path, 1000000, &files, &bytes)", "delete count that lumps links with backed-up files")
text_save = main.split("- (void)toggleEdit:", 1)[1].split("- (void)share:", 1)[0]
require(text_save, "wq_write_if_unchanged_get_version", "descriptor-verified text save result")
forbid(text_save, "wq_file_version(", "post-write pathname version adoption")

require(header, "void wq_share_cancel(UIViewController *host);", "share cancellation API")
cache = (ROOT / "WQCache.m").read_text(encoding="utf-8")
require(cache, "_cleanRequiresRescan", "clean requires rescan after a validation failure")
forbid(cache, "_scanLimited", "unused cache scan-limited state")
require(cache, "item.selected = !item.limited", "limited cache rows are not selected")
require(cache, "if (item.crashLogs)", "crash-log context menu branch")
cache_menu = cache.split("contextMenuConfigurationForRowAtIndexPath", 1)[1].split("UIContextMenuConfiguration configurationWithIdentifier", 1)[0]
require(cache_menu, "item.targets.count == 0", "cache menu refuses a row without targets")
require(cache_menu, "item.targets.count != 2", "cache menu refuses an app row with incomplete targets")
cache_excluded = cache.split("- (void)excludedAppsChanged", 1)[1].split("- (void)rebuildVisibleItems", 1)[0]
require(cache_excluded, "_handDeselected containsObject:WQCacheSelectionKey(it)", "re-included app keeps a manual deselection")
require(cache, "NSUInteger appCount = 0;", "cache header excludes crash logs from app count")
require(cache, "self.refreshControl = [UIRefreshControl new];", "cache refresh control")
require(cache, "WQScanTaskChangedNotification", "cache reconnects to application-owned scan state")
forbid(cache, "_lastScanFinished > 600.0", "automatic discard and rescan on appearance")
require(cache, "_cleanCancellation", "cache clean cancellation")
require(cache, "action:@selector(stopClean)", "cache clean stop button")
cache_buttons = cache.split("- (void)updateButtons", 1)[1].split("    if (_scanning || _scanTask.userPaused) {", 1)[0]
require(cache_buttons, "if (_cleaning)", "cache Stop button checked before the scanning state")
cache_refresh = cache.split("- (void)userRefresh", 1)[1].split("- (void)scan\n", 1)[0]
require(cache_refresh, "_refreshAfterClean = YES;", "pull to refresh is queued while cleaning")
cache_scan = cache.split("- (void)scan\n", 1)[1].split("[_scanCancellation cancel];", 1)[0]
require(cache_scan, "if (_cleaning)", "no cache scan starts while cleaning")
require(cache, "[self rescanAfterClean:YES];", "one serialized refresh after cleaning")
require(cache, "Close running apps first.", "cache clean warning")
require(sharing, "__weak UIViewController *weakHost", "weak sharing host")
require(sharing, "preparation.cancelled", "abandoned folder preparation")
require(sharing, "wq_remove_export(outDir)", "abandoned export cleanup")
require(sharing, "Only regular files can be shared.", "special-file share refusal")
require(ui, "presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed", "validated alert host")
require(sharing, "Share in progress", "share in-flight guard")
require(sharing, "wq_clear_in_flight", "share in-flight cleanup")
require(sharing, "wq_alert_action(@\"Cancel\"", "folder share cancel action")
clear_preparation = sharing.split("static void wq_clear_preparation", 1)[1].split("static BOOL wq_present_share", 1)[0]
require(clear_preparation, "if (!host) return;", "nil weak host association guard")


# Excluding an app took a second tap: the cache of excluded ids was cleared by
# a notification observer that could run after the Apps list or the Cache
# Cleaner had already rebuilt their rows from the same notification.
excluded_setter = ui.split("void wq_set_app_excluded(", 1)[1].split("\n}\n", 1)[0]
require(excluded_setter, "gExcludedIDs = nil;", "exclude cache cleared where the list is written")
if excluded_setter.index("gExcludedIDs = nil;") > excluded_setter.index("postNotificationName:WQExcludedAppsChangedNotification"):
    raise AssertionError("exclude cache must be cleared before WQExcludedAppsChangedNotification is posted")
if excluded_setter.index("wq_excluded_apps()") < excluded_setter.index("@synchronized (WQExcludedAppsChangedNotification)"):
    raise AssertionError("the excluded-apps read-modify-write must be inside the lock")
forbid(ui, "usingBlock:^(NSNotification *__unused n) { generation++; }", "exclude cache cleared by a notification observer")

print("browser UI regression checks: PASS")

# App backups never come out empty because access wasn't there yet, and an
# empty backup is never restored (it would empty the app's data).
apps = (ROOT / "WQApps.m").read_text(encoding="utf-8")
require(apps, "NSArray<NSString *> *top = wq_list(container, &listError);", "backup lists the container before choosing parts")
forbid(apps, "errno == ENOENT) continue;   // the app has none", "part skipped on an ENOENT that may be a missing token")
require(apps, "if (!parts.count) {", "empty backups are refused on restore")
apps_refresh = apps.split("- (void)refreshBackups", 1)[1].split("- (void)setBusy:", 1)[0]
require(apps_refresh, "if (generation != self->_scanGeneration || self->_scanning) {\n                self->_refreshingBackups = NO;", "backup refresh clears its flag on an early return")

//
//  WQUI.h
//  BAIJ STORE shared UI helpers
//

#import <UIKit/UIKit.h>
#import "WQLocalization.h"

NS_ASSUME_NONNULL_BEGIN

static inline UIBarButtonItemStyle wq_primary_button_style(void)
{
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) return UIBarButtonItemStyleProminent;
#endif
    return UIBarButtonItemStylePlain;
}

dispatch_queue_t wq_io(void);
void wq_alert(UIViewController *host, NSString *title, NSString *_Nullable message);
// Runs `handler` instead of going back (to ask about unsaved changes first).
// iOS 16+: the navigation item's backAction. iOS 15: a Back button in its
// place that runs the same handler (the swipe-back gesture isn't covered).
void wq_set_back_action(UIViewController *controller, void (^handler)(void));
// The controller to present from: an active search (UISearchController shown
// over the host because the host defines the presentation context) counts as
// part of the host's screen, so present from it; otherwise the host itself.
UIViewController *wq_presentation_host(UIViewController *host);
// Settings → Allow Deleting (on by default). When off, every delete, clear and
// clean action is hidden or refused.
BOOL wq_deleting_allowed(void);
void wq_set_deleting_allowed(BOOL allowed);
// Settings → Keep Data Before Restore (on by default). When off, the safety
// backup an app restore makes first is deleted once the restore succeeded.
BOOL wq_keep_before_restore(void);
void wq_set_keep_before_restore(BOOL keep);
// YES (after telling the user) when deleting is turned off.
BOOL wq_refuse_if_deleting_off(UIViewController *host);
// title/message/action titles are localization keys. Pass already-localized
// text and raw data (names, keys, error strings) as WQVerbatim(text) so it is
// shown exactly and never looked up a second time.
UIAlertController *wq_alert_controller(NSString *_Nullable title, NSString *_Nullable message, UIAlertControllerStyle style);

// Simple centered empty-state view for iOS 16, where
// UIContentUnavailableConfiguration is unavailable. The iOS 17+ code path
// uses the system configuration instead.
UIView *wq_empty_state_view(NSString *_Nullable symbol, NSString *_Nullable title, NSString *_Nullable subtitle);
// Before iOS 17 (no UIContentUnavailableConfiguration): shows the empty state
// in the table's background view, or clears it with a nil title. In the new
// design that view is also where the backdrop lives, which stays.
// iOS 15 has no backAction: wq_set_back_action puts its own Back button on
// the left, marked with this tag so the Home button can be added next to it.
static const NSInteger kWQBackActionItemTag = 0x4241434b;   // "BACK"
// How much a scrolling screen has to leave free at its bottom so the last
// item clears the tab bar: the part of the bar that the safe area doesn't
// already account for, plus a little air. A bar at the top (iPad) or no bar
// (classic design) needs only the air; a fixed inset left a wide empty band.
CGFloat wq_content_bottom_inset(UIViewController *vc);
void wq_set_table_empty_state(UITableView *table, NSString *_Nullable symbol, NSString *_Nullable title, NSString *_Nullable subtitle);
UIAlertAction *wq_alert_action(NSString *title, UIAlertActionStyle style, void (^_Nullable handler)(UIAlertAction *));
NSString *wq_size_text(unsigned long long size);
// "BAIJ STORE <version> (<build>)".
NSString *wq_app_version_line(void);
NSString *wq_app_build_tag(void);
// Height of the strip wq_device_header draws (16 pt of space follow it).
extern const CGFloat kWQDeviceStripHeight;
UIView *wq_device_header(CGFloat width);
// On an iPad at full width the tab bar floats at the top, over the place
// where a navigation prompt is drawn: text put there can't be read.
BOOL wq_tab_bar_covers_prompt(UIViewController *vc);
// "iPhone 17 Pro Max (iPhone18,2) · iOS 27.0.1 (24A446)"
NSString *wq_device_line(void);
UIImage *_Nullable wq_app_icon(NSString *_Nullable bundleID);
// Settings → App Store Icons (off by default): other apps' icons can't be read
// with worse_query, so wq_app_icon can fetch them from Apple's App Store
// lookup (sends the bundle ids and the region). Lists showing app icons
// reload on WQStoreIconsChangedNotification (userInfo "ids": bundle ids that
// got an icon; missing when everything changed).
extern NSString *const WQStoreIconsChangedNotification;
BOOL wq_store_icons_enabled(void);
void wq_set_store_icons_enabled(BOOL enabled);
// Choose Icon… (long-press an app): an App Store app's icon the user picked
// for a sideloaded app, shown instead of any other icon (nil image: back to
// the usual icon). Works with App Store Icons off too; posts
// WQStoreIconsChangedNotification once the change is on disk, then calls
// completion on the main thread (saved NO: nothing changed).
BOOL wq_has_chosen_icon(NSString *bundleID);
void wq_set_chosen_icon(NSString *bundleID, UIImage *_Nullable image, void (^_Nullable completion)(BOOL saved));
// App Store search by name (the region's store, then those of the user's
// languages); results as WQStoreIconsSearchResults, nil when no store answered.
// Completions run on the main thread.
void wq_store_search(NSString *term, void (^completion)(NSArray<NSDictionary *> *_Nullable results));
UIImage *_Nullable wq_decode_icon_thumbnail(NSData *_Nullable data);
void wq_store_download_icon(NSURL *artwork, void (^completion)(UIImage *_Nullable image));
// Redraws the visible rows (not while editing, so a selection survives).
void wq_reload_visible_rows(UITableView *tableView);
// Excluded apps: left out of Apps and the Cache Cleaner (never selected or
// cleaned there). Touch and hold an app → Exclude; Settings → Excluded Apps
// lists them to include again. Entries are {bundleID, name}.
extern NSNotificationName const WQExcludedAppsChangedNotification;
BOOL wq_app_excluded(NSString *_Nullable bundleID);
void wq_set_app_excluded(NSString *bundleID, NSString *_Nullable name, BOOL excluded);
NSArray<NSDictionary<NSString *, NSString *> *> *wq_excluded_apps(void);
UIViewController *wq_excluded_apps_controller(void);
// Home → Favorites (main.m). Paths are stored canonical (WQCanonicalVarPath).
BOOL wq_is_favorite(NSString *path);
void wq_set_favorite(NSString *path, NSString *_Nullable title, BOOL readOnly, BOOL add);
// WQ Prism: a soft layered backdrop shared by the redesigned screens.
UIView *wq_prism_background_view(void);
void wq_prism_install_background(UIViewController *vc);
// Settings → New Design: WQ Prism (default) or the classic list design.
BOOL wq_prism_enabled(void);
void wq_set_prism_enabled(BOOL enabled);
// Settings → Plain Background (issue #56): the WQ Prism screens on a plain
// system background instead of the colored glows. Switching it updates every
// backdrop at once.
BOOL wq_prism_plain_background(void);
void wq_set_prism_plain_background(BOOL plain);
// Settings → Background Color: tints the glows (or, with Plain Background, the
// whole backdrop) with one picked color; nil restores the default colors.
UIColor *_Nullable wq_prism_background_color(void);
void wq_set_prism_background_color(UIColor *_Nullable color);
// The backdrop's colors for dark or light mode, as the settings ask: a base
// gradient and up to four glows (none for Plain Background). Shared by the
// app's backdrop and the Wi-Fi sharing web page.
@interface WQPrismPalette : NSObject
@property (nonatomic, strong) UIColor *baseTop, *baseBottom;
@property (nonatomic, copy) NSArray<UIColor *> *glows;
@end
WQPrismPalette *wq_prism_palette(BOOL dark);



// Read-only scan orchestration runs separately from mutations. Directory-sized
// measurement steps rejoin wq_io(), so foreground requests can run between them.
// Registered at launch: scans pause when BAIJ STORE goes to the background,
// unless keepRunning() says a full scan still has background time.
void wq_scan_lifecycle_install(BOOL (*_Nullable keepRunning)(void));
void wq_scan_pause_for_background(void);
dispatch_queue_t wq_scan_queue(void);
void wq_scan_read(void (^work)(void));
// Marks a tab while its scan runs or waits for another scan: a gray "…" or "◷"
// badge on iPhone; on iPad the floating tab bar always draws badges red, so the
// title gets an animated braille spinner (⠋⠙⠹…) or a clock (◷) instead.
typedef NS_ENUM(NSInteger, WQTabBusy) { WQTabBusyNone, WQTabBusyRunning, WQTabBusyWaiting };
@class WQScanTask;
BOOL wq_scan_task_waiting(WQScanTask *task);
// Section header with the status text and, while fraction >= 0, a progress bar.
@interface WQProgressHeaderView : UITableViewHeaderFooterView
- (void)setText:(nullable NSString *)text fraction:(float)fraction;
@end
void wq_set_tab_busy(UIViewController *tabRoot, NSString *title, WQTabBusy state);

NS_ASSUME_NONNULL_END

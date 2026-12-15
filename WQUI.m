//
//  WQUI.m
//  BAIJ STORE shared UI helpers
//  GPL-3.0-or-later.
//

#import "WQUI.h"
#import "WQScanTask.h"
#import "WQTheme.h"
#import "WQAccess.h"
#import "WQLaunchServices.h"
#import "WQStoreIconsSupport.h"
#import <fcntl.h>
#import <ImageIO/ImageIO.h>
#import <objc/message.h>
#import <sys/sysctl.h>
#import <sys/utsname.h>
#import "WQCore.h"

WQ_DEFINE_LOCK(wq_icon_notes_lock)

// "iPhone 17 Pro Max (iPhone18,2)\niOS 27.0.1 (24A446)"
NSString *wq_device_line(void)
{
    struct utsname u;
    NSString *machine = (uname(&u) == 0) ? @(u.machine) : @"unknown";
    char build[64] = {0};
    size_t len = sizeof(build);
    NSString *buildStr = (sysctlbyname("kern.osversion", build, &len, NULL, 0) == 0) ? @(build) : nil;
    NSDictionary *names = @{
        @"iPhone17,1": @"iPhone 16 Pro", @"iPhone17,2": @"iPhone 16 Pro Max",
        @"iPhone17,3": @"iPhone 16", @"iPhone17,4": @"iPhone 16 Plus", @"iPhone17,5": @"iPhone 16e",
        @"iPhone18,1": @"iPhone 17 Pro", @"iPhone18,2": @"iPhone 17 Pro Max",
        @"iPhone18,3": @"iPhone 17", @"iPhone18,4": @"iPhone Air",
    };
    NSString *marketing = names[machine];
    NSString *model = marketing ? [NSString stringWithFormat:@"%@ (%@)", marketing, machine] : machine;
    NSString *ver = UIDevice.currentDevice.systemVersion;
    return buildStr ? [NSString stringWithFormat:@"%@ · iOS %@ (%@)", model, ver, buildStr]
                    : [NSString stringWithFormat:@"%@ · iOS %@", model, ver];
}

// "66", or "66, 0634f4c" with the commit the build comes from (build.sh
// writes it; "+" after it marks local changes): previews share one build number.
NSString *wq_app_build_tag(void)
{
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *build = info[@"CFBundleVersion"] ?: @"?";
    NSString *commit = info[@"WQBuildCommit"];
    return [commit isKindOfClass:NSString.class] && commit.length ? [NSString stringWithFormat:@"%@, %@", build, commit] : build;
}

// "BAIJ STORE 0.9.4 (66, 0634f4c)": in the strip, so screenshots show the build.
NSString *wq_app_version_line(void)
{
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    return [NSString stringWithFormat:@"BAIJ STORE %@ (%@)", info[@"CFBundleShortVersionString"] ?: @"?", wq_app_build_tag()];
}

const CGFloat kWQDeviceStripHeight = 46;

// A small centered strip with the BAIJ STORE version and the device/iOS line,
// for a table header.
BOOL wq_tab_bar_covers_prompt(UIViewController *vc)
{
    return vc.tabBarController != nil &&
           vc.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad &&
           vc.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular;
}

UIView *wq_device_header(CGFloat width)
{
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, kWQDeviceStripHeight + 16)];
    UILabel *header = [UILabel new];
    header.numberOfLines = 2;
    header.textAlignment = NSTextAlignmentCenter;
    header.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    header.textColor = UIColor.secondaryLabelColor;
    header.backgroundColor = wq_prism_enabled() ? [UIColor clearColor] : UIColor.secondarySystemBackgroundColor;
    header.adjustsFontSizeToFitWidth = YES;   // keeps both lines on narrow screens
    header.minimumScaleFactor = 0.8;
    header.text = [NSString stringWithFormat:@"%@\n%@", wq_app_version_line(), wq_device_line()];
    header.frame = CGRectMake(0, 0, width, kWQDeviceStripHeight);
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [box addSubview:header];  // 16 pt of clear space below the strip
    return box;
}

// Private: app icon by bundle id (in UIKit; guarded with respondsToSelector).
@interface UIImage (WQPrivate)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bid format:(int)fmt scale:(CGFloat)scale;
@end

// Small grey fingerprint of an icon, to recognise iOS's blank placeholder.
static NSData *wq_icon_fingerprint(UIImage *img)
{
    const size_t s = 12;
    uint8_t px[12 * 12 * 4] = {0};
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, s, s, 8, s * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;
    if (img.CGImage) CGContextDrawImage(ctx, CGRectMake(0, 0, s, s), img.CGImage);
    CGContextRelease(ctx);
    return [NSData dataWithBytes:px length:sizeof(px)];
}

static UIImage *wq_raw_icon(NSString *bundleID)
{
    if (![UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) return nil;
    CGFloat scale = 2.0; // Safe fallback for background preparation without UI context.
    if (NSThread.isMainThread) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:UIWindowScene.class] && scene.activationState == UISceneActivationStateForegroundActive) {
                scale = ((UIWindowScene *)scene).screen.scale;
                break;
            }
        }
    }
    return [UIImage _applicationIconImageForBundleIdentifier:bundleID format:2 scale:scale];
}

// YES when two fingerprints are near-identical (small rendering differences).
static BOOL wq_icon_fingerprints_match(NSData *a, NSData *b)
{
    if (!a || !b || a.length != b.length) return NO;
    const uint8_t *x = a.bytes, *y = b.bytes;
    unsigned long diff = 0;
    for (NSUInteger i = 0; i < a.length; i++) diff += (unsigned long)abs((int)x[i] - (int)y[i]);
    return diff / a.length < 8;
}

// iOS's placeholder is a flat grey square with a faint grid: no colour and
// almost no contrast. Real icons, even grey ones like Settings, have strong
// contrast (measured: placeholder sd 8–9, Settings 33–42).
static BOOL wq_icon_fingerprint_looks_blank(NSData *fp)
{
    const uint8_t *p = fp.bytes;
    double sum = 0, squares = 0;
    NSUInteger n = 0;
    for (NSUInteger i = 0; i + 3 < fp.length; i += 4) {
        if (p[i + 3] < 200) continue;   // rounded corners
        int r = p[i], g = p[i + 1], b = p[i + 2];
        if (MAX(r, MAX(g, b)) - MIN(r, MIN(g, b)) > 6) return NO;   // coloured
        double l = 0.299 * r + 0.587 * g + 0.114 * b;
        sum += l;
        squares += l * l;
        n++;
    }
    if (n < 40) return NO;
    double mean = sum / (double)n;
    return sqrt(MAX(0.0, squares / (double)n - mean * mean)) < 16;
}

// The real icon for bundleID, or nil when iOS only has its placeholder.
// iOS draws the placeholder light or dark depending on the appearance at the
// time, so every variant seen is remembered: a blank-looking icon that matches
// none is compared with the placeholder iOS draws right now.
static UIImage *wq_real_icon(NSString *bundleID)
{
    // Not dispatch_once: off the main thread UIKit's icon call waits for the
    // main thread, so a background icon warm-up inside a once-block while a
    // table cell on the main thread waited for the same block deadlocked
    // (frozen UI, then a watchdog kill). UIKit is only called outside the
    // lock; the lock only guards the list.
    static NSMutableArray<NSData *> *placeholders;
    static NSObject *guard;
    static dispatch_once_t guardOnce;   // only allocates, never calls UIKit
    dispatch_once(&guardOnce, ^{ guard = [NSObject new]; placeholders = [NSMutableArray new]; });
    UIImage *raw = wq_raw_icon(bundleID);
    if (!raw || !raw.CGImage) return nil;
    NSData *fp = wq_icon_fingerprint(raw);
    if (!fp) return raw;
    NSArray<NSData *> *known;
    @synchronized (guard) { known = [placeholders copy]; }
    for (NSData *placeholder in known) if (wq_icon_fingerprints_match(fp, placeholder)) return nil;
    if (known.count && !wq_icon_fingerprint_looks_blank(fp)) return raw;
    NSData *current = wq_icon_fingerprint(wq_raw_icon(@"cz.kolbi.wqfiles.no-such-app"));
    if (!current) return raw;
    @synchronized (guard) {
        BOOL seen = NO;
        for (NSData *placeholder in placeholders) if (wq_icon_fingerprints_match(current, placeholder)) { seen = YES; break; }
        if (!seen && placeholders.count < 8) [placeholders addObject:current];
    }
    return wq_icon_fingerprints_match(fp, current) ? nil : raw;
}

// LaunchServices stores a copy of every icon for SpringBoard. On releases
// where UIKit only hands out the placeholder, -[LSApplicationProxy
// iconDataForVariant:] can still return the rendered icon data. It is private
// and absent/refused on some releases, so every call is optional and guarded;
// nil simply falls through to the bundle/App Store paths.
static UIImage *wq_ls_proxy_icon(NSString *bundleID)
{
    static NSUInteger notes;
    Class cls = NSClassFromString(@"LSApplicationProxy");
    SEL factory = NSSelectorFromString(@"applicationProxyForIdentifier:");
    if (!cls || ![cls respondsToSelector:factory]) return nil;
    id proxy = ((id (*)(id, SEL, id))objc_msgSend)(cls, factory, bundleID);
    if (!proxy) return nil;
    SEL plain = NSSelectorFromString(@"iconDataForVariant:");
    SEL withOptions = NSSelectorFromString(@"iconDataForVariant:withOptions:");
    for (NSNumber *variant in @[@2, @1, @0]) {
        id data = nil;
        @try {
            if ([proxy respondsToSelector:plain])
                data = ((id (*)(id, SEL, int))objc_msgSend)(proxy, plain, variant.intValue);
            else if ([proxy respondsToSelector:withOptions])
                data = ((id (*)(id, SEL, int, id))objc_msgSend)(proxy, withOptions, variant.intValue, nil);
        } @catch (NSException *__unused ex) {
            return nil;
        }
        if (![data isKindOfClass:NSData.class] || [data length] < 64) continue;
        UIImage *image = [UIImage imageWithData:data];
        if (!image.CGImage) continue;
        @synchronized (wq_icon_notes_lock()) {
            if (notes < 4) {
                notes++;
                wq_log(@"icon: %@: LaunchServices iconData v%@ (%lu bytes)", bundleID, variant, (unsigned long)[data length]);
            }
        }
        return image;
    }
    return nil;
}

// The icon from the app's own bundle, for when iOS only hands out its
// placeholder (iOS 26 refuses this app's icon requests). Reads the primary
// icon names from Info.plist and loads the matching PNG files.
// The first few outcomes go to the Log, to see why icons are missing.
static void wq_icon_note(NSString *bundleID, NSString *what)
{
    static NSUInteger notes;
    @synchronized (wq_icon_notes_lock()) {
        if (notes >= 8) return;
        notes++;
    }
    wq_log(@"icon: %@: %@", bundleID, what);
}

static UIImage *wq_bundle_icon(NSString *bundleID)
{
    NSString *path = wq_bundle_path_for_id(bundleID);
    if (!path.length) { wq_icon_note(bundleID, @"no bundle path in the app database"); return nil; }
    NSString *plistPath = [path stringByAppendingPathComponent:@"Info.plist"];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
    if (!info && wq_grant(path)) info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
    if (![info isKindOfClass:NSDictionary.class]) {
        int fd = open(plistPath.fileSystemRepresentation, O_RDONLY);
        int err = fd < 0 ? errno : 0;
        if (fd >= 0) close(fd);
        wq_icon_note(bundleID, [NSString stringWithFormat:@"can't read %@ (%s)", plistPath, err ? strerror(err) : "not a plist"]);
        return nil;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSString *key in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
        NSDictionary *primary = [info[key] isKindOfClass:NSDictionary.class] ? info[key][@"CFBundlePrimaryIcon"] : nil;
        if (![primary isKindOfClass:NSDictionary.class]) continue;
        if ([primary[@"CFBundleIconName"] isKindOfClass:NSString.class]) [names addObject:primary[@"CFBundleIconName"]];
        NSArray *files = [primary[@"CFBundleIconFiles"] isKindOfClass:NSArray.class] ? primary[@"CFBundleIconFiles"] : @[];
        for (id file in files.reverseObjectEnumerator) if ([file isKindOfClass:NSString.class]) [names addObject:file];
    }
    if ([info[@"CFBundleIconFile"] isKindOfClass:NSString.class]) [names addObject:info[@"CFBundleIconFile"]];
    [names addObjectsFromArray:@[@"AppIcon60x60", @"AppIcon"]];
    // Only the PNG files apps ship next to their asset catalog. Loading from
    // the catalog (UIImage imageNamed:inBundle:) aborts inside UIKit when an
    // entry exists but can't be rendered (crash on 27.0.1, build 21).
    for (NSString *name in names) {
        NSString *base = name.stringByDeletingPathExtension;
        for (NSString *suffix in @[@"@3x.png", @"@2x.png", @"@2x~ipad.png", @"~ipad.png", @".png"]) {
            UIImage *image = [UIImage imageWithContentsOfFile:[path stringByAppendingPathComponent:[base stringByAppendingString:suffix]]];
            if (image.CGImage) {
                wq_icon_note(bundleID, [NSString stringWithFormat:@"loaded %@%@ from the app", base, suffix]);
                return image;
            }
        }
    }
    wq_icon_note(bundleID, [NSString stringWithFormat:@"no icon PNG in %@ (tried %@)", path.lastPathComponent,
                            [names componentsJoinedByString:@", "]]);
    return nil;
}

static UIImage *wq_round_icon(UIImage *raw)
{
    CGFloat s = 40;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s)];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *__unused ctx) {
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, s, s) cornerRadius:s * 0.225] addClip];
        [raw drawInRect:CGRectMake(0, 0, s, s)];
    }];
}

// Symbol tile for system services and extensions that have no icon at all,
// picked from keywords in Apple bundle ids. Other apps' icons can't be read
// (worse_query doesn't reach them), and keywords misfire on their ids
// (com.facebook.Facebook -> "book"), so they all get the neutral gear.
static UIImage *wq_service_tile(NSString *bundleID)
{
    static NSArray<NSArray *> *rules;
    static NSCache *tiles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tiles = [NSCache new];
        UIColor *blue = UIColor.systemBlueColor, *green = UIColor.systemGreenColor, *red = UIColor.systemRedColor,
                *orange = UIColor.systemOrangeColor, *purple = UIColor.systemPurpleColor, *indigo = UIColor.systemIndigoColor,
                *teal = UIColor.systemTealColor, *pink = UIColor.systemPinkColor, *gray = UIColor.systemGrayColor;
        // keywords (lower case, any match), symbol, colour
        rules = @[
            @[@[@"emoji"], @"face.smiling.inverse", orange],
            @[@[@"keyboard", @"inputui", @"textinput", @"dictation"], @"keyboard.fill", gray],
            @[@[@"airdrop", @"sharing", @"sharesheet"], @"antenna.radiowaves.left.and.right", blue],
            @[@[@"widget", @"chrono"], @"square.grid.2x2.fill", blue],
            @[@[@"screenshot", @"screencapture", @"screenrecord"], @"camera.viewfinder", indigo],
            @[@[@"poster", @"wallpaper"], @"photo.on.rectangle.angled", purple],
            @[@[@"siri", @"assistant"], @"waveform", indigo],
            @[@[@"camera"], @"camera.fill", gray],
            @[@[@"photo"], @"photo.fill", orange],
            @[@[@"music", @"audio", @"shazam", @"musicrecognition"], @"music.note", pink],
            @[@[@"headphone", @"airpods", @"bluetooth"], @"headphones", gray],
            @[@[@"hearing"], @"ear.fill", blue],
            @[@[@"weather"], @"cloud.sun.fill", teal],
            @[@[@"location", @"maps", @"navigation"], @"location.fill", blue],
            @[@[@"health", @"fitness", @"workout"], @"heart.fill", red],
            @[@[@"pay", @"wallet", @"passbook", @"cash", @"finance"], @"creditcard.fill", green],
            @[@[@"mail"], @"envelope.fill", blue],
            @[@[@"message", @"sms", @"imessage"], @"message.fill", green],
            @[@[@"facetime", @"video"], @"video.fill", green],
            @[@[@"phone", @"call", @"telephony"], @"phone.fill", green],
            @[@[@"notification", @"usernotification", @"bulletin"], @"bell.fill", red],
            @[@[@"shortcut", @"workflow", @"intent"], @"square.on.square", indigo],
            @[@[@"safari", @"web"], @"safari.fill", blue],
            @[@[@"news", @"stocks"], @"newspaper.fill", red],
            @[@[@"calendar", @"event"], @"calendar", red],
            @[@[@"note", @"paper"], @"note.text", orange],
            @[@[@"reminder"], @"checklist", blue],
            @[@[@"game"], @"gamecontroller.fill", purple],
            @[@[@"auth", @"account", @"appsso", @"password", @"keychain", @"tcc", @"privacy"], @"lock.fill", gray],
            @[@[@"print"], @"printer.fill", gray],
            @[@[@"clarity", @"accessib"], @"accessibility", blue],
            @[@[@"home"], @"house.fill", orange],
            @[@[@"findmy", @"fmd", @"fmip"], @"location.circle.fill", green],
            @[@[@"carplay", @"carradio", @"cartrip", @"car."], @"car.fill", gray],
            @[@[@"tvremote", @"tvsetup", @"com.apple.tv"], @"tv.fill", gray],
            @[@[@"book"], @"book.fill", orange],
            @[@[@"podcast"], @"mic.fill", purple],
            @[@[@"spotlight", @"search"], @"magnifyingglass", gray],
            @[@[@"diagnostic", @"logging", @"crash", @"analytics"], @"stethoscope", gray],
            @[@[@"font"], @"textformat", gray],
            @[@[@"translate"], @"character.bubble.fill", blue],
            @[@[@"file", @"document", @"cloud"], @"folder.fill", blue],
            @[@[@"setup", @"buddy", @"onboarding"], @"gearshape.2.fill", gray],
        ];
    });
    NSString *key = bundleID.lowercaseString;
    NSString *symbol = @"gearshape.fill";
    UIColor *color = UIColor.systemGrayColor;
    BOOL apple = [key hasPrefix:@"com.apple."] || [key hasPrefix:@"group.com.apple."] || [key hasPrefix:@"systemgroup.com.apple."];
    for (NSArray *rule in apple ? rules : @[]) {
        BOOL hit = NO;
        for (NSString *word in rule[0]) if ([key containsString:word]) { hit = YES; break; }
        if (hit) { symbol = rule[1]; color = rule[2]; break; }
    }
    NSString *cacheKey = [symbol stringByAppendingString:color.description];
    UIImage *tile = [tiles objectForKey:cacheKey];
    if (tile) return tile;
    CGFloat s = 40;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s)];
    UIColor *fill = [color resolvedColorWithTraitCollection:[UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleLight]];
    tile = [r imageWithActions:^(UIGraphicsImageRendererContext *__unused ctx) {
        [fill setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, s, s) cornerRadius:s * 0.225] fill];
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightSemibold];
        UIImage *g = [[UIImage systemImageNamed:symbol withConfiguration:cfg] ?: [UIImage systemImageNamed:@"gearshape.fill" withConfiguration:cfg]
                      imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        [g drawInRect:CGRectMake((s - g.size.width) / 2, (s - g.size.height) / 2, g.size.width, g.size.height)];
    }];
    [tiles setObject:tile forKey:cacheKey];
    return tile;
}

#pragma mark - App Store icons

// Settings → App Store Icons (off by default; see WQStoreIconsSupport.h).
// Icons are fetched in batches off the main thread, kept as 120 px PNGs in
// Application Support/StoreIcons, and announced with
// WQStoreIconsChangedNotification (userInfo "ids": the bundle ids that got an
// icon, none when everything changed). Apps without an entry are asked again
// after a week at the earliest.
NSString *const WQStoreIconsChangedNotification = @"WQStoreIconsChangedNotification";

static dispatch_queue_t wq_store_state(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("wqfiles.storeicons.state", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static dispatch_queue_t wq_store_fetch_queue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("wqfiles.storeicons.fetch", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSCache<NSString *, UIImage *> *wq_store_images(void)
{
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 400; });
    return cache;
}

static NSString *wq_store_dir(void)
{
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [support stringByAppendingPathComponent:@"StoreIcons"];
}

static NSString *wq_store_file(NSString *bundleID)
{
    return [wq_store_dir() stringByAppendingPathComponent:[bundleID stringByAppendingPathExtension:@"png"]];
}

// v2: misses from before the language-store fallback (0.9.50) are dropped.
static NSString *wq_store_misses_file(void) { return [wq_store_dir() stringByAppendingPathComponent:@"misses-v2.plist"]; }

// State, only touched on wq_store_state().
static NSMutableOrderedSet<NSString *> *gStorePending;
static NSMutableSet<NSString *> *gStoreBusy;
static NSMutableDictionary<NSString *, NSDate *> *gStoreMisses;
static BOOL gStoreFlushScheduled, gStorePreloaded;

BOOL wq_store_icons_enabled(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:WQStoreIconsPref];
}

static NSCache<NSString *, UIImage *> *wq_icon_cache(void);

static void wq_store_announce(NSArray<NSString *> *_Nullable ids)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        // Drop the old icons before anyone hears of the change: a list that
        // observes the notification reloads its rows at once, and the order
        // observers run in isn't ours to choose. (A cache observer registered
        // after the Apps list kept the old icon on screen until a relaunch.)
        NSCache *cache = wq_icon_cache();
        if (ids) for (NSString *bid in ids) [cache removeObjectForKey:bid];
        else [cache removeAllObjects];
        [NSNotificationCenter.defaultCenter postNotificationName:WQStoreIconsChangedNotification object:nil
                                                        userInfo:ids ? @{ @"ids": ids } : nil];
    });
}

void wq_set_store_icons_enabled(BOOL enabled)
{
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:WQStoreIconsPref];
    dispatch_async(wq_store_state(), ^{
        [gStorePending removeAllObjects];
        gStorePreloaded = NO;
        gStoreMisses = nil;
        if (!enabled) {
            [wq_store_images() removeAllObjects];
            [NSFileManager.defaultManager removeItemAtPath:wq_store_dir() error:NULL];
        }
        wq_store_announce(nil);
    });
}

static UIImage *_Nullable wq_store_load_file(NSString *bundleID)
{
    NSData *data = [NSData dataWithContentsOfFile:wq_store_file(bundleID)];
    if (data.length == 0 || data.length > WQStoreIconsMaxIconBytes) return nil;
    UIImage *image = [UIImage imageWithData:data scale:1];
    return image.CGImage ? image : nil;
}

// Once per launch: every icon on disk into memory, so lists drawn on the main
// thread (which never reads files) show them too.
static void wq_store_preload(void)
{
    if (gStorePreloaded) return;
    gStorePreloaded = YES;
    dispatch_async(wq_store_fetch_queue(), ^{
        NSMutableArray<NSString *> *loaded = [NSMutableArray new];
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:wq_store_dir() error:NULL]) {
            if (![name.pathExtension isEqualToString:@"png"]) continue;
            NSString *bid = name.stringByDeletingPathExtension;
            if (!WQStoreIconsEligible(bid) || [wq_store_images() objectForKey:bid]) continue;
            UIImage *image = wq_store_load_file(bid);
            if (image) { [wq_store_images() setObject:image forKey:bid]; [loaded addObject:bid]; }
        }
        if (loaded.count) wq_store_announce(loaded);
    });
}

// Collects one response and stops it as soon as it is not a 200 or grows
// past its limit, so an oversized answer is never buffered whole.
@interface WQStoreFetch : NSObject <NSURLSessionDataDelegate>
@end

@implementation WQStoreFetch {
    NSMutableDictionary<NSNumber *, NSMutableData *> *_bodies;
    NSMutableDictionary<NSNumber *, NSNumber *> *_limits;
    NSMutableDictionary<NSNumber *, void (^)(NSData *)> *_done;
}

- (instancetype)init
{
    if ((self = [super init])) { _bodies = [NSMutableDictionary new]; _limits = [NSMutableDictionary new]; _done = [NSMutableDictionary new]; }
    return self;
}

- (void)start:(NSURLSessionDataTask *)task limit:(NSUInteger)limit done:(void (^)(NSData *))done
{
    @synchronized (self) {
        _bodies[@(task.taskIdentifier)] = [NSMutableData new];
        _limits[@(task.taskIdentifier)] = @(limit);
        _done[@(task.taskIdentifier)] = done;
    }
    [task resume];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
    NSUInteger limit;
    @synchronized (self) { limit = _limits[@(task.taskIdentifier)].unsignedIntegerValue; }
    BOOL fits = response.expectedContentLength < 0 || (unsigned long long)response.expectedContentLength <= limit;
    completionHandler(status == 200 && fits ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data
{
    BOOL over = NO;
    @synchronized (self) {
        NSMutableData *body = _bodies[@(task.taskIdentifier)];
        if (body.length + data.length > _limits[@(task.taskIdentifier)].unsignedIntegerValue) {
            over = YES;
            [_bodies removeObjectForKey:@(task.taskIdentifier)];
        } else {
            [body appendData:data];
        }
    }
    if (over) [task cancel];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    NSData *body;
    void (^done)(NSData *);
    @synchronized (self) {
        body = error ? nil : _bodies[@(task.taskIdentifier)];
        done = _done[@(task.taskIdentifier)];
        [_bodies removeObjectForKey:@(task.taskIdentifier)];
        [_limits removeObjectForKey:@(task.taskIdentifier)];
        [_done removeObjectForKey:@(task.taskIdentifier)];
    }
    if (done) done(body);
}
@end

static NSData *_Nullable wq_store_get(NSURL *url, NSUInteger limit)
{
    static NSURLSession *session;
    static WQStoreFetch *fetch;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = 20;
        config.timeoutIntervalForResource = 60;
        config.HTTPCookieStorage = nil;
        config.HTTPShouldSetCookies = NO;
        config.URLCache = nil;
        fetch = [WQStoreFetch new];
        session = [NSURLSession sessionWithConfiguration:config delegate:fetch delegateQueue:nil];
    });
    __block NSData *result = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [fetch start:[session dataTaskWithURL:url] limit:limit done:^(NSData *data) {
        result = data;
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return result;
}

// An App Store icon, decoded at no more than 512 pixels a side whatever the
// image claims to be.
UIImage *_Nullable wq_decode_icon_thumbnail(NSData *_Nullable data)
{
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *options = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                               (id)kCGImageSourceThumbnailMaxPixelSize: @512,
                               (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                               (id)kCGImageSourceShouldCacheImmediately: @YES };
    CGImageRef cg = CGImageSourceGetCount(source) ? CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options) : NULL;
    CFRelease(source);
    if (!cg) return nil;
    UIImage *image = [UIImage imageWithCGImage:cg scale:1 orientation:UIImageOrientationUp];
    CGImageRelease(cg);
    return image;
}

// One lookup round: ids -> icons saved; returns the ids without an entry.
static NSArray<NSString *> *wq_store_fetch_batch(NSArray<NSString *> *ids, NSString *country, NSMutableArray<NSString *> *saved)
{
    NSURL *lookup = WQStoreIconsLookupURL(ids, country);
    NSData *json = lookup ? wq_store_get(lookup, WQStoreIconsMaxResponseBytes) : nil;
    if (!json) return nil;   // network or server trouble: nothing is marked missing
    NSDictionary<NSString *, NSURL *> *art = WQStoreIconsArtwork(json, ids);
    if (!art) return nil;   // not a lookup answer (a portal page, an error body): nothing is marked missing
    NSMutableArray<NSString *> *missing = [NSMutableArray new];
    for (NSString *bid in ids) {
        NSURL *url = art[bid];
        if (!url) { [missing addObject:bid]; continue; }
        if (!wq_store_icons_enabled()) continue;   // switched off meanwhile: no more requests
        NSData *png = wq_store_get(url, WQStoreIconsMaxIconBytes);
        UIImage *image = wq_decode_icon_thumbnail(png);
        if (!image.CGImage) continue;   // try again next launch
        NSData *stored = UIImagePNGRepresentation(image);
        if (stored.length && stored.length <= WQStoreIconsMaxIconBytes && [stored writeToFile:wq_store_file(bid) atomically:YES]) {
            [wq_store_images() setObject:image forKey:bid];
            [saved addObject:bid];
        }
    }
    return missing;
}

static void wq_store_flush(void)
{
    gStoreFlushScheduled = NO;
    if (!wq_store_icons_enabled() || !gStorePending.count) return;
    NSArray<NSString *> *all = [gStorePending.array copy];   // .array is a live view of the set
    [gStorePending removeAllObjects];
    [gStoreBusy addObjectsFromArray:all];
    NSString *region = [NSLocale.currentLocale objectForKey:NSLocaleCountryCode];
    NSString *country = WQStoreIconsCountry(region);
    NSArray<NSString *> *fallbacks = WQStoreIconsFallbackCountries(region, NSLocale.preferredLanguages);
    dispatch_async(wq_store_fetch_queue(), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *dir = [NSURL fileURLWithPath:wq_store_dir() isDirectory:YES];
        [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
        NSMutableArray<NSString *> *missed = [NSMutableArray new];
        NSUInteger asked = 0, found = 0;
        for (NSUInteger i = 0; i < all.count && wq_store_icons_enabled(); i += WQStoreIconsBatch) {
            NSArray<NSString *> *batch = [all subarrayWithRange:NSMakeRange(i, MIN((NSUInteger)WQStoreIconsBatch, all.count - i))];
            NSMutableArray<NSString *> *saved = [NSMutableArray new];
            NSArray<NSString *> *missing = wq_store_fetch_batch(batch, country, saved);
            // Not in this region's store: try the stores of the user's
            // languages (China-only apps from a US region), then the US store.
            for (NSString *store in fallbacks) {
                if (!missing.count || !wq_store_icons_enabled()) break;
                missing = wq_store_fetch_batch(missing, store, saved);
            }
            if (!wq_store_icons_enabled()) missing = nil;   // unknown, not "not in the App Store"
            asked += batch.count;
            found += saved.count;
            if (missing) [missed addObjectsFromArray:missing];
            if (saved.count) wq_store_announce(saved);
        }
        wq_log(@"store icons: %lu asked (%@, then %@), %lu found, %lu not in the App Store",
               (unsigned long)asked, country, [fallbacks componentsJoinedByString:@", "] ?: @"-",
               (unsigned long)found, (unsigned long)missed.count);
        dispatch_async(wq_store_state(), ^{
            [gStoreBusy minusSet:[NSSet setWithArray:all]];
            if (!missed.count) return;
            NSDate *now = NSDate.date;
            for (NSString *bid in missed) gStoreMisses[bid] = now;
            NSMutableDictionary *plist = [NSMutableDictionary new];
            [gStoreMisses enumerateKeysAndObjectsUsingBlock:^(NSString *bid, NSDate *when, BOOL *__unused stop) {
                if (-when.timeIntervalSinceNow < WQStoreIconsMissRetry) plist[bid] = when;
            }];
            [plist writeToFile:wq_store_misses_file() atomically:YES];
        });
    });
}

static void wq_store_request(NSString *bundleID)
{
    dispatch_async(wq_store_state(), ^{
        if (!gStorePending) {
            gStorePending = [NSMutableOrderedSet new];
            gStoreBusy = [NSMutableSet new];
        }
        if (!gStoreMisses) {
            [NSFileManager.defaultManager removeItemAtPath:[wq_store_dir() stringByAppendingPathComponent:@"misses.plist"] error:NULL];
            NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:wq_store_misses_file()];
            gStoreMisses = [NSMutableDictionary new];
            [plist enumerateKeysAndObjectsUsingBlock:^(id bid, id when, BOOL *__unused stop) {
                if ([bid isKindOfClass:NSString.class] && [when isKindOfClass:NSDate.class]) gStoreMisses[bid] = when;
            }];
        }
        NSDate *missed = gStoreMisses[bundleID];
        if (missed && -missed.timeIntervalSinceNow < WQStoreIconsMissRetry) return;
        if ([gStoreBusy containsObject:bundleID] || [wq_store_images() objectForKey:bundleID]) return;
        if ([NSFileManager.defaultManager fileExistsAtPath:wq_store_file(bundleID)]) return;
        [gStorePending addObject:bundleID];
        if (gStoreFlushScheduled) return;
        gStoreFlushScheduled = YES;
        // Collect a whole list pass into few requests.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), wq_store_state(), ^{ wq_store_flush(); });
    });
}

// The App Store icon for bundleID when the setting is on: from memory, or (off
// the main thread) from disk; a miss off the main thread asks the App Store.
static UIImage *_Nullable wq_store_icon(NSString *bundleID, BOOL background)
{
    if (!wq_store_icons_enabled() || !WQStoreIconsEligible(bundleID)) return nil;
    UIImage *image = [wq_store_images() objectForKey:bundleID];
    if (image) return image;
    dispatch_async(wq_store_state(), ^{ wq_store_preload(); });
    if (!background) return nil;
    image = wq_store_load_file(bundleID);
    if (image) { [wq_store_images() setObject:image forKey:bundleID]; return image; }
    wq_store_request(bundleID);
    return nil;
}

// Choose Icon… (long-press an app): an App Store icon the user picked for an
// app, by bundle id. Kept apart from StoreIcons so switching App Store Icons
// off doesn't remove it, and it wins over every other icon.
static NSString *wq_chosen_dir(void)
{
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [support stringByAppendingPathComponent:@"ChosenIcons"];
}

static NSString *wq_chosen_file(NSString *bundleID)
{
    return [wq_chosen_dir() stringByAppendingPathComponent:[bundleID stringByAppendingPathExtension:@"png"]];
}

// Its own serial queue (not the one downloading App Store icons, which can
// be busy for a while): the first load and every change run on it in order,
// so a change is never undone by a load that read the folder before it.
static dispatch_queue_t wq_chosen_queue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("wqfiles.chosenicons", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

// Bundle id -> icon, as on disk. Nil until the first load finished. Replaced,
// never mutated, under the lock.
static NSDictionary<NSString *, UIImage *> *gChosenIcons;
static BOOL gChosenLoading;
static NSObject *wq_chosen_lock(void)
{
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

static void wq_chosen_load(void)   // under the lock
{
    if (gChosenIcons || gChosenLoading) return;
    gChosenLoading = YES;
    dispatch_async(wq_chosen_queue(), ^{
        NSMutableDictionary<NSString *, UIImage *> *loaded = [NSMutableDictionary new];
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:wq_chosen_dir() error:NULL]) {
            if (![name.pathExtension isEqualToString:@"png"]) continue;
            NSString *bid = name.stringByDeletingPathExtension;
            if (!WQAppsSupportBundleIDValid(bid)) continue;
            NSData *data = [NSData dataWithContentsOfFile:[wq_chosen_dir() stringByAppendingPathComponent:name]];
            UIImage *image = data.length && data.length <= WQStoreIconsMaxIconBytes ? [UIImage imageWithData:data scale:1] : nil;
            if (image.CGImage) loaded[bid] = image;
        }
        NSArray<NSString *> *ids = loaded.allKeys;
        @synchronized (wq_chosen_lock()) {
            gChosenLoading = NO;
            gChosenIcons = [loaded copy];
        }
        if (ids.count) wq_store_announce(ids);
    });
}

static UIImage *_Nullable wq_chosen_icon(NSString *bundleID)
{
    @synchronized (wq_chosen_lock()) {
        if (!gChosenIcons) { wq_chosen_load(); return nil; }   // the announcement redraws the rows
        return gChosenIcons[bundleID];
    }
}

BOOL wq_has_chosen_icon(NSString *bundleID)
{
    return bundleID.length && wq_chosen_icon(bundleID) != nil;
}

void wq_set_chosen_icon(NSString *bundleID, UIImage *_Nullable image, void (^_Nullable completion)(BOOL saved))
{
    void (^finish)(BOOL) = ^(BOOL ok) { if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(ok); }); };
    if (!WQAppsSupportBundleIDValid(bundleID)) { finish(NO); return; }
    @synchronized (wq_chosen_lock()) { wq_chosen_load(); }   // queued first: it reads the folder before this change
    dispatch_async(wq_chosen_queue(), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *file = wq_chosen_file(bundleID);
        BOOL ok;
        if (image) {
            NSData *png = image.CGImage ? UIImagePNGRepresentation(image) : nil;
            NSURL *dir = [NSURL fileURLWithPath:wq_chosen_dir() isDirectory:YES];
            ok = png.length && png.length <= WQStoreIconsMaxIconBytes &&
                 [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL] &&
                 [png writeToFile:file options:NSDataWritingAtomic error:NULL];
            if (ok) [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
        } else {
            NSError *removeError = nil;
            ok = [fm removeItemAtPath:file error:&removeError] || ![fm fileExistsAtPath:file];
        }
        wq_log(@"choose icon: %@ %@: %@", image ? @"set" : @"reset", bundleID, ok ? @"OK" : @"failed");
        if (ok) {
            @synchronized (wq_chosen_lock()) {
                NSMutableDictionary *next = [gChosenIcons mutableCopy] ?: [NSMutableDictionary new];
                if (image) next[bundleID] = image; else [next removeObjectForKey:bundleID];
                gChosenIcons = [next copy];
            }
            wq_store_announce(@[bundleID]);
        }
        finish(ok);
    });
}

void wq_store_search(NSString *term, void (^completion)(NSArray<NSDictionary *> *_Nullable results))
{
    NSString *region = [NSLocale.currentLocale objectForKey:NSLocaleCountryCode];
    // The region's store first, then the stores of the user's languages
    // (a China-only app from a US region); not the US fallback of the lookup.
    NSMutableArray<NSString *> *stores = [NSMutableArray arrayWithObject:WQStoreIconsCountry(region)];
    for (NSString *store in WQStoreIconsFallbackCountries(region, NSLocale.preferredLanguages))
        if (![store isEqualToString:@"us"]) [stores addObject:store];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSDictionary *> *results = nil;
        NSMutableSet<NSString *> *seen = [NSMutableSet new];
        for (NSString *store in stores) {
            NSURL *url = WQStoreIconsSearchURL(term, store);
            NSData *json = url ? wq_store_get(url, WQStoreIconsMaxResponseBytes) : nil;
            NSArray<NSDictionary *> *found = WQStoreIconsSearchResults(json, seen);
            if (!found) continue;   // no answer from this store
            if (!results) results = [NSMutableArray new];
            [results addObjectsFromArray:found];
        }
        wq_log(@"choose icon: searched %@, %lu results", [stores componentsJoinedByString:@", "], (unsigned long)results.count);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(results); });
    });
}

void wq_store_download_icon(NSURL *artwork, void (^completion)(UIImage *_Nullable image))
{
    NSURL *url = WQStoreIconsArtworkURL(artwork.absoluteString);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *png = url ? wq_store_get(url, WQStoreIconsMaxIconBytes) : nil;
        UIImage *image = wq_decode_icon_thumbnail(png);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(image.CGImage ? image : nil); });
    });
}

void wq_reload_visible_rows(UITableView *tableView)
{
    if (!tableView.window || tableView.isEditing) return;
    NSArray<NSIndexPath *> *rows = tableView.indexPathsForVisibleRows;
    if (!rows.count) return;
    // Reloading rows throws when the list no longer has the rows the table
    // last showed (a filter or rescan changed it meanwhile): reload it all.
    id<UITableViewDataSource> source = tableView.dataSource;
    NSInteger sections = [source respondsToSelector:@selector(numberOfSectionsInTableView:)]
        ? [source numberOfSectionsInTableView:tableView] : 1;
    BOOL same = sections == tableView.numberOfSections;
    for (NSInteger s = 0; same && s < sections; s++)
        same = [source tableView:tableView numberOfRowsInSection:s] == [tableView numberOfRowsInSection:s];
    if (!same) { [tableView reloadData]; return; }
    [tableView reloadRowsAtIndexPaths:rows withRowAnimation:UITableViewRowAnimationNone];
}

// Rounded app icon for a bundle id, cached. Falls back to the closest parent
// app's icon (extensions: com.foo.app.widget -> com.foo.app), then to a
// neutral service tile. Nil only without a bundle id.
static UIImage *wq_app_icon_found(NSString *bundleID, BOOL *found);

UIImage *wq_app_icon(NSString *bundleID) { return wq_app_icon_found(bundleID, NULL); }

// Bundle id -> the rounded icon (or tile) shown in lists. wq_store_announce
// empties the entries that changed before it tells the lists.
static NSCache<NSString *, UIImage *> *wq_icon_cache(void)
{
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    return cache;
}

// *found: a real icon (not the neutral tile) is now in the cache.
static UIImage *wq_app_icon_found(NSString *bundleID, BOOL *found)
{
    if (found) *found = NO;
    if (!bundleID.length) return nil;
    NSCache *cache = wq_icon_cache();
    UIImage *cached = [cache objectForKey:bundleID];
    if (cached) return cached;
    // The bundle fallback reads files and may ask for access: never on the
    // main thread. Lists warm the cache from their background passes; a
    // main-thread miss gets the tile without caching it.
    BOOL background = !NSThread.isMainThread;
    // App Group ids ("group.net.whatsapp.WhatsApp.shared") aren't bundles:
    // look up the app id inside them (net.whatsapp.WhatsApp.shared, then its
    // parents) instead of the group id and its "group.net…" parents.
    NSString *appID = bundleID;
    for (NSString *prefix in @[@"group.", @"systemgroup."]) {
        if ([bundleID hasPrefix:prefix] && bundleID.length > prefix.length) {
            appID = [bundleID substringFromIndex:prefix.length];
            break;
        }
    }
    UIImage *chosen = wq_chosen_icon(bundleID);
    UIImage *system = chosen ? nil : wq_real_icon(appID);
    if (system && background) wq_icon_note(bundleID, @"iOS returned an icon");
    UIImage *lsProxy = (background && !chosen && !system) ? wq_ls_proxy_icon(appID) : nil;
    UIImage *raw = chosen ?: system ?: lsProxy ?: (background ? wq_bundle_icon(appID) : nil);
    NSArray *parts = [appID componentsSeparatedByString:@"."];
    for (NSInteger n = (NSInteger)parts.count - 1; !raw && n >= 3; n--)
    {
        NSString *parent = [[parts subarrayWithRange:NSMakeRange(0, (NSUInteger)n)] componentsJoinedByString:@"."];
        raw = wq_real_icon(parent) ?: (background ? (wq_ls_proxy_icon(parent) ?: wq_bundle_icon(parent)) : nil);
    }
    if (!raw && [appID isEqualToString:bundleID]) raw = wq_store_icon(bundleID, background);
    UIImage *icon = raw ? wq_round_icon(raw) : wq_service_tile(bundleID);
    if (raw || background) [cache setObject:icon forKey:bundleID];
    if (found) *found = raw != nil;
    // A main-thread miss (the cache was emptied by the App Store Icons
    // switch, or the list never warmed this id): look the icon up in the
    // background once, so the row isn't stuck with the tile and the next
    // cell doesn't repeat the lookups here.
    if (!raw && !background) {
        static NSMutableSet<NSString *> *warming;   // main thread only
        if (!warming) warming = [NSMutableSet new];
        if (![warming containsObject:bundleID]) {
            [warming addObject:bundleID];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                BOOL changed = NO;
                wq_app_icon_found(bundleID, &changed);
                dispatch_async(dispatch_get_main_queue(), ^{
                    [warming removeObject:bundleID];
                    if (changed)
                        [NSNotificationCenter.defaultCenter postNotificationName:WQStoreIconsChangedNotification object:nil
                                                                        userInfo:@{ @"ids": @[bundleID], @"warmed": @YES }];
                });
            });
        }
    }
    return icon;
}

dispatch_queue_t wq_io(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("wqfiles.io", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

dispatch_queue_t wq_scan_queue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // User-initiated: someone is waiting for the list. Utility (0.9.11)
        // put scans on the efficiency cores with throttled disk I/O.
        queue = dispatch_queue_create("wqfiles.scans", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    });
    return queue;
}

static BOOL (*gScanKeepsRunning)(void);

void wq_scan_pause_for_background(void)
{
    wq_scan_set_paused(YES);
    [WQScanTask setPaused:YES];
}

void wq_scan_lifecycle_install(BOOL (*keepRunning)(void))
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gScanKeepsRunning = keepRunning;
        // Scans pause in the background, except while a full scan still has
        // its background time; that time's expiry pauses them instead.
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *__unused note) {
            if (gScanKeepsRunning && gScanKeepsRunning()) return;
            wq_scan_pause_for_background();
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *__unused note) {
            wq_scan_set_paused(NO);
            [WQScanTask setPaused:NO];
        }];
    });
}

void wq_scan_read(void (^work)(void))
{
    dispatch_sync(wq_io(), work);
}

static NSString *const kWQDeletingDisabledPref = @"WQDeletingDisabled";

BOOL wq_deleting_allowed(void)
{
    return ![NSUserDefaults.standardUserDefaults boolForKey:kWQDeletingDisabledPref];
}

void wq_set_deleting_allowed(BOOL allowed)
{
    [NSUserDefaults.standardUserDefaults setBool:!allowed forKey:kWQDeletingDisabledPref];
}

static NSString *const kWQDiscardBeforeRestorePref = @"WQDiscardBeforeRestore";

BOOL wq_keep_before_restore(void)
{
    return ![NSUserDefaults.standardUserDefaults boolForKey:kWQDiscardBeforeRestorePref];
}

void wq_set_keep_before_restore(BOOL keep)
{
    [NSUserDefaults.standardUserDefaults setBool:!keep forKey:kWQDiscardBeforeRestorePref];
}

BOOL wq_refuse_if_deleting_off(UIViewController *host)
{
    if (wq_deleting_allowed()) return NO;
    UIAlertController *alert = wq_alert_controller(@"Deleting is turned off",
        @"Turn on Allow Deleting on the start screen of BAIJ STORE to delete, clear or clean.", UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"OK", UIAlertActionStyleDefault, nil)];
    [host presentViewController:alert animated:YES completion:nil];
    return YES;
}

UIView *wq_empty_state_view(NSString *symbol, NSString *title, NSString *subtitle)
{
    UIView *container = [UIView new];
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    if (symbol.length) {
        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
        icon.tintColor = UIColor.secondaryLabelColor;
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightRegular];
        [views addObject:icon];
    }
    if (title.length) {
        UILabel *label = [UILabel new];
        label.text = title;
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        label.adjustsFontForContentSizeCategory = YES;
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 0;
        [views addObject:label];
    }
    if (subtitle.length) {
        UILabel *label = [UILabel new];
        label.text = subtitle;
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        label.adjustsFontForContentSizeCategory = YES;
        label.textColor = UIColor.secondaryLabelColor;
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 0;
        [views addObject:label];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerYAnchor constraintEqualToAnchor:container.centerYAnchor],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:container.leadingAnchor constant:24],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:container.trailingAnchor constant:-24],
        [stack.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:320],
    ]];
    return container;
}

CGFloat wq_content_bottom_inset(UIViewController *vc)
{
    static const CGFloat kAir = 16;
    UITabBar *bar = vc.tabBarController.tabBar;
    if (!bar || bar.hidden || !bar.window || !vc.isViewLoaded) return kAir;
    CGRect frame = [bar convertRect:bar.bounds toView:vc.view];
    if (CGRectGetMidY(frame) < CGRectGetMidY(vc.view.bounds)) return kAir;   // floats at the top
    CGFloat covered = CGRectGetMaxY(vc.view.bounds) - CGRectGetMinY(frame);
    return MAX((CGFloat)0, covered - vc.view.safeAreaInsets.bottom) + kAir;
}

void wq_set_table_empty_state(UITableView *table, NSString *symbol, NSString *title, NSString *subtitle)
{
    static const NSInteger kEmptyTag = 0x454d5054;   // "EMPT"
    UIView *empty = title.length ? wq_empty_state_view(symbol, title, subtitle) : nil;
    empty.tag = kEmptyTag;
    if (!wq_prism_enabled()) {
        table.backgroundView = empty;
        return;
    }
    // The backdrop is the background view; the empty state goes on top of it.
    UIView *backdrop = table.backgroundView;
    if (!backdrop || backdrop.tag == kEmptyTag) {
        backdrop = wq_prism_background_view();
        table.backgroundColor = UIColor.clearColor;
        table.backgroundView = backdrop;
    }
    [[backdrop viewWithTag:kEmptyTag] removeFromSuperview];
    if (!empty) return;
    empty.frame = backdrop.bounds;
    empty.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [backdrop addSubview:empty];
}

UIAlertController *wq_alert_controller(NSString *title, NSString *message, UIAlertControllerStyle style)
{
    return [UIAlertController alertControllerWithTitle:WQLocalizedNullable(title)
                                               message:WQLocalizedNullable(message)
                                        preferredStyle:style];
}

UIAlertAction *wq_alert_action(NSString *title, UIAlertActionStyle style, void (^handler)(UIAlertAction *))
{
    return [UIAlertAction actionWithTitle:WQLocalized(title) style:style handler:handler];
}

UIViewController *wq_presentation_host(UIViewController *host)
{
    UIViewController *presented = host.presentedViewController;
    if ([presented isKindOfClass:UISearchController.class] && !presented.isBeingDismissed) return presented;
    return host;
}

// A message for a screen the user has left, or that has something else up,
// is not shown. It used to vanish; now the Log has it ("Items not deleted:
// 4 of 300" after leaving the folder was otherwise never seen anywhere).
static void wq_alert_not_shown(NSString *title, NSString *message, NSString *why)
{
    wq_log(@"message not shown (%@): %@%@%@", why, WQLocalizedNullable(title) ?: @"",
           title.length && message.length ? @": " : @"", WQLocalizedNullable(message) ?: @"");
}

static void wq_alert_attempt(UIViewController *host, NSString *title, NSString *message, int retries)
{
    if (!host || !host.isViewLoaded || !host.view.window) { wq_alert_not_shown(title, message, @"its screen is gone"); return; }
    UIWindowScene *scene = host.view.window.windowScene;
    if (scene && scene.activationState != UISceneActivationStateForegroundActive) { wq_alert_not_shown(title, message, @"the app is not in front"); return; }
    UINavigationController *nav = host.navigationController;
    if (nav && nav.topViewController != host) { wq_alert_not_shown(title, message, @"its screen is not in front"); return; }
    // With the search field active, present over the search (otherwise the
    // message was dropped because the host already presents it).
    UIViewController *presenter = wq_presentation_host(host);
    if (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed) {
        wq_alert_not_shown(title, message, @"another message is up");
        return;
    }
    UIViewController *presented = presenter.presentedViewController;
    if (presented) {
        // A result can arrive while a sheet is still closing (an import that
        // fails right after the Files sheet returns, issue #72). Presenting
        // now is refused and the message would be lost: try again once the
        // dismissal has finished, with every check above run again.
        if (retries <= 0) return;
        void (^again)(void) = ^{ wq_alert_attempt(host, title, message, retries - 1); };
        id<UIViewControllerTransitionCoordinator> coordinator = presented.transitionCoordinator;
        if (coordinator)
            [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> __unused context) {
                dispatch_async(dispatch_get_main_queue(), again);
            }];
        else
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), again);
        return;
    }
    UIAlertController *alert = wq_alert_controller(title, message, UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"OK", UIAlertActionStyleDefault, nil)];
    [presenter presentViewController:alert animated:YES completion:nil];
}

void wq_set_back_action(UIViewController *controller, void (^handler)(void))
{
    void (^run)(void) = [handler copy];
    if (@available(iOS 16.0, *)) {
        controller.navigationItem.backAction = [UIAction actionWithHandler:^(UIAction *__unused a) { run(); }];
        return;
    }
    UIBarButtonItem *back = [[UIBarButtonItem alloc] initWithPrimaryAction:
        [UIAction actionWithTitle:WQLocalizedNullable(@"Back") image:[UIImage systemImageNamed:@"chevron.backward"]
                       identifier:nil handler:^(UIAction *__unused a) { run(); }]];
    back.tag = kWQBackActionItemTag;
    controller.navigationItem.leftBarButtonItem = back;
}

void wq_alert(UIViewController *host, NSString *title, NSString *message)
{
    wq_alert_attempt(host, title, message, 3);
}

NSString *wq_size_text(unsigned long long size)
{
    if (size == 0) return @"0 KB";
    return [NSByteCountFormatter stringFromByteCount:(long long)size countStyle:NSByteCountFormatterCountStyleFile];
}

static NSString *const kWQPrismBackgroundChanged = @"WQPrismBackgroundChanged";
static NSString *const kWQPlainBackgroundPref = @"WQPlainBackground";

BOOL wq_prism_plain_background(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:kWQPlainBackgroundPref];
}

void wq_set_prism_plain_background(BOOL plain)
{
    [NSUserDefaults.standardUserDefaults setBool:plain forKey:kWQPlainBackgroundPref];
    [NSNotificationCenter.defaultCenter postNotificationName:kWQPrismBackgroundChanged object:nil];
}

static NSString *const kWQBackgroundColorPref = @"WQBackgroundColor";   // @[r, g, b] in sRGB

UIColor *wq_prism_background_color(void)
{
    NSArray *rgb = [NSUserDefaults.standardUserDefaults arrayForKey:kWQBackgroundColorPref];
    if (rgb.count != 3) return nil;
    for (id v in rgb) if (![v isKindOfClass:NSNumber.class]) return nil;
    return [UIColor colorWithRed:[rgb[0] doubleValue] green:[rgb[1] doubleValue] blue:[rgb[2] doubleValue] alpha:1];
}

void wq_set_prism_background_color(UIColor *color)
{
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (color && [color getRed:&r green:&g blue:&b alpha:&a])
        [NSUserDefaults.standardUserDefaults setObject:@[@(MIN(1, MAX(0, r))), @(MIN(1, MAX(0, g))), @(MIN(1, MAX(0, b)))]
                                                forKey:kWQBackgroundColorPref];
    else
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQBackgroundColorPref];
    [NSNotificationCenter.defaultCenter postNotificationName:kWQPrismBackgroundChanged object:nil];
}

// The picked color's hue and saturation with a brightness that keeps text
// readable: deep in dark mode, pale in light mode.
static UIColor *wq_tinted(UIColor *color, BOOL dark, CGFloat level, CGFloat alpha)
{
    CGFloat h = 0, s = 0, v = 0, a = 0;
    [color getHue:&h saturation:&s brightness:&v alpha:&a];
    return dark ? [UIColor colorWithHue:h saturation:s * 0.75 brightness:MIN(v, 1.0) * level alpha:alpha]
                : [UIColor colorWithHue:h saturation:s * level brightness:1.0 alpha:alpha];
}

@implementation WQPrismPalette
@end

WQPrismPalette *wq_prism_palette(BOOL dark)
{
    WQPrismPalette *p = [WQPrismPalette new];
    BOOL plain = wq_prism_plain_background();
    // An imported theme (Settings → Theme) brings its own colors.
    WQTheme *theme = wq_active_theme();
    if (theme) {
        WQThemeAppearance *a = [theme appearanceDark:dark];
        if (plain) {
            p.baseTop = p.baseBottom = a.plain ?: a.baseTop;
            p.glows = @[];
        } else {
            p.baseTop = a.baseTop;
            p.baseBottom = a.baseBottom;
            p.glows = a.glows;
        }
        return p;
    }
    UIColor *custom = [wq_active_theme_id() isEqualToString:WQThemeCustomColor] ? wq_prism_background_color() : nil;
    if (plain) {
        // Plain black (dark) or white (light) like the classic design, or the
        // picked color kept dark or pale enough for text.
        UIColor *color = custom ? wq_tinted(custom, dark, dark ? 0.32 : 0.14, 1)
                                : (dark ? UIColor.blackColor : UIColor.whiteColor);
        p.baseTop = p.baseBottom = color;
        p.glows = @[];
        return p;
    }
    if (custom) {
        // Glows in the picked hue and two neighbours, on a base tinted the same way.
        CGFloat h = 0, s = 0, v = 0, a = 0;
        [custom getHue:&h saturation:&s brightness:&v alpha:&a];
        CGFloat hues[4] = {h, fmod(h + 0.06, 1), fmod(h + 0.94, 1), fmod(h + 0.12, 1)};
        CGFloat alphas[4] = {dark ? 0.62 : 0.48, dark ? 0.48 : 0.38, dark ? 0.32 : 0.30, 0.24};
        p.baseTop = wq_tinted(custom, dark, dark ? 0.08 : 0.06, 1);
        p.baseBottom = wq_tinted(custom, dark, dark ? 0.16 : 0.12, 1);
        NSMutableArray<UIColor *> *glows = [NSMutableArray new];
        for (NSUInteger i = 0; i < 4; i++)
            [glows addObject:dark ? [UIColor colorWithHue:hues[i] saturation:MAX(s, 0.15) * 0.85 brightness:MAX(v, 0.35) * 0.95 alpha:alphas[i]]
                                  : [UIColor colorWithHue:hues[i] saturation:MAX(s, 0.15) * 0.45 brightness:1.0 alpha:alphas[i]]];
        p.glows = glows;
        return p;
    }
    if (dark) {
        p.baseTop = [UIColor colorWithRed:0.024 green:0.033 blue:0.062 alpha:1];
        p.baseBottom = [UIColor colorWithRed:0.043 green:0.063 blue:0.125 alpha:1];
        p.glows = @[[UIColor colorWithRed:0.30 green:0.42 blue:0.95 alpha:0.62], [UIColor colorWithRed:0.55 green:0.36 blue:0.95 alpha:0.48],
                    [UIColor colorWithRed:0.12 green:0.76 blue:0.66 alpha:0.32], [UIColor colorWithRed:0.95 green:0.34 blue:0.60 alpha:0.22]];
    } else {
        p.baseTop = [UIColor colorWithRed:0.92 green:0.95 blue:1.0 alpha:1];
        p.baseBottom = [UIColor colorWithRed:0.86 green:0.91 blue:1.0 alpha:1];
        p.glows = @[[UIColor colorWithRed:0.56 green:0.69 blue:1.0 alpha:0.48], [UIColor colorWithRed:0.78 green:0.65 blue:1.0 alpha:0.38],
                    [UIColor colorWithRed:0.52 green:0.92 blue:0.84 alpha:0.30], [UIColor colorWithRed:1.0 green:0.72 blue:0.84 alpha:0.24]];
    }
    return p;
}

// WQ Prism: a soft layered backdrop shared by the redesigned screens.
@interface WQPrismBackgroundView : UIView
@end

@implementation WQPrismBackgroundView {
    CAGradientLayer *_base;
    NSArray<CAGradientLayer *> *_glows;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.clipsToBounds = YES;
        _base = [CAGradientLayer layer];
        _base.startPoint = CGPointMake(0.5, 0.0);
        _base.endPoint = CGPointMake(0.5, 1.0);
        [self.layer addSublayer:_base];
        NSMutableArray *glows = [NSMutableArray new];
        for (NSInteger i = 0; i < 4; i++) {
            CAGradientLayer *g = [CAGradientLayer layer];
            g.type = kCAGradientLayerRadial;
            g.startPoint = CGPointMake(0.5, 0.5);
            g.endPoint = CGPointMake(1.0, 1.0);
            [self.layer addSublayer:g];
            [glows addObject:g];
        }
        _glows = glows;
        [self updateColors];
        if (@available(iOS 17.0, *))
            [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(updateColors)];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateColors)
                                                   name:kWQPrismBackgroundChanged object:nil];
    }
    return self;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous
{
    [super traitCollectionDidChange:previous];
    if (!previous) return;
    if (previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle) [self updateColors];
}

- (void)updateColors
{
    WQPrismPalette *p = wq_prism_palette(self.traitCollection.userInterfaceStyle != UIUserInterfaceStyleLight);
    for (NSUInteger i = 0; i < _glows.count; i++) {
        _glows[i].hidden = p.glows.count <= i;
        if (p.glows.count > i) _glows[i].colors = @[(id)p.glows[i].CGColor, (id)UIColor.clearColor.CGColor];
    }
    _base.colors = @[(id)p.baseTop.CGColor, (id)p.baseBottom.CGColor];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    _base.frame = self.bounds;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    _glows[0].frame = CGRectMake(-w * 0.34, -h * 0.08, w * 0.92, w * 0.92);
    _glows[1].frame = CGRectMake(w * 0.42, -h * 0.10, w * 0.82, w * 0.82);
    _glows[2].frame = CGRectMake(w * 0.26, h * 0.56, w * 0.94, w * 0.94);
    _glows[3].frame = CGRectMake(-w * 0.30, h * 0.70, w * 0.72, w * 0.72);
}

@end

UIView *wq_prism_background_view(void)
{
    return [[WQPrismBackgroundView alloc] initWithFrame:CGRectZero];
}

void wq_prism_install_background(UIViewController *vc)
{
    if (!wq_prism_enabled() || !vc.isViewLoaded) return;
    if ([vc.view viewWithTag:0x57515042]) return;
    if ([vc.view isKindOfClass:UITableView.class]) {
        UITableView *table = (UITableView *)vc.view;
        table.backgroundColor = [UIColor clearColor];
        table.backgroundView = wq_prism_background_view();
        return;
    }
    UIView *bg = wq_prism_background_view();
    bg.tag = 0x57515042;
    bg.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view insertSubview:bg atIndex:0];
    [NSLayoutConstraint activateConstraints:@[
        [bg.topAnchor constraintEqualToAnchor:vc.view.topAnchor],
        [bg.bottomAnchor constraintEqualToAnchor:vc.view.bottomAnchor],
        [bg.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor],
        [bg.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor],
    ]];
    vc.view.backgroundColor = [UIColor clearColor];
}


static NSString *const kWQClassicDesignPref = @"WQClassicDesign";

BOOL wq_prism_enabled(void)
{
    return ![NSUserDefaults.standardUserDefaults boolForKey:kWQClassicDesignPref];
}

void wq_set_prism_enabled(BOOL enabled)
{
    [NSUserDefaults.standardUserDefaults setBool:!enabled forKey:kWQClassicDesignPref];
}

// iPad: busy tab items with their plain titles; one timer animates them all
// and stops when none is busy.
static NSMapTable<UITabBarItem *, NSString *> *gBusyTabs;   // running → spinner
static NSHashTable<UITabBarItem *> *gWaitingTabs;              // queued → clock
static NSTimer *gBusyTabTimer;

static void wq_busy_tabs_tick(void)
{
    static NSArray<NSString *> *frames;
    static NSUInteger frame;
    if (!frames) frames = @[@"⠋", @"⠙", @"⠹", @"⠸", @"⠼", @"⠴", @"⠦", @"⠧", @"⠇", @"⠏"];
    frame = (frame + 1) % frames.count;
    for (UITabBarItem *item in gBusyTabs)
        if (![gWaitingTabs containsObject:item]) item.title = [NSString stringWithFormat:@"%@ %@", [gBusyTabs objectForKey:item], frames[frame]];
}

BOOL wq_scan_task_waiting(WQScanTask *task)
{
    // A started task publishes progress once its worker runs; until then it waits
    // behind another scan on the shared queue (or is paused).
    return task.running && (task.paused || !task.status.length
        || [task.status isEqualToString:@"Scan queued; previous results kept"]
        || [task.status isEqualToString:WQLocalized(@"Scan queued; previous results kept")]);
}

void wq_set_tab_busy(UIViewController *tabRoot, NSString *title, WQTabBusy state)
{
    UITabBarItem *item = tabRoot.tabBarItem;
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) {
        item.badgeColor = UIColor.systemGrayColor;  // busy, not a warning
        item.badgeValue = state == WQTabBusyRunning ? @"…" : state == WQTabBusyWaiting ? @"◷" : nil;
        return;
    }
    item.badgeValue = nil;
    if (!gBusyTabs) {
        gBusyTabs = [NSMapTable weakToStrongObjectsMapTable];
        gWaitingTabs = [NSHashTable weakObjectsHashTable];
    }
    if (state == WQTabBusyWaiting) {
        [gBusyTabs removeObjectForKey:item];
        [gWaitingTabs addObject:item];
        item.title = [title stringByAppendingString:@" ◷"];
    } else if (state == WQTabBusyRunning) {
        BOOL known = [gBusyTabs objectForKey:item] != nil;
        [gWaitingTabs removeObject:item];
        [gBusyTabs setObject:title forKey:item];
        if (!known) wq_busy_tabs_tick();
    } else {
        [gWaitingTabs removeObject:item];
        [gBusyTabs removeObjectForKey:item];
        item.title = title;
    }
    if (gBusyTabs.count && !gBusyTabTimer) {
        gBusyTabTimer = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer * __unused t) { wq_busy_tabs_tick(); }];
        [NSRunLoop.mainRunLoop addTimer:gBusyTabTimer forMode:NSRunLoopCommonModes];
    } else if (!gBusyTabs.count && gBusyTabTimer) {
        [gBusyTabTimer invalidate];
        gBusyTabTimer = nil;
    }
}

@implementation WQProgressHeaderView {
    UILabel *_label;
    UIProgressView *_bar;
}

- (instancetype)initWithReuseIdentifier:(NSString *)reuseIdentifier
{
    if ((self = [super initWithReuseIdentifier:reuseIdentifier])) {
        _label = [UILabel new];
        _label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _label.adjustsFontForContentSizeCategory = YES;
        _label.textColor = UIColor.secondaryLabelColor;
        _label.numberOfLines = 0;
        _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_label, _bar]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        UILayoutGuide *m = self.contentView.layoutMarginsGuide;
        NSLayoutConstraint *bottom = [stack.bottomAnchor constraintEqualToAnchor:m.bottomAnchor];
        bottom.priority = UILayoutPriorityDefaultHigh;
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:m.topAnchor],
            bottom,
        ]];
    }
    return self;
}

- (void)setText:(NSString *)text fraction:(float)fraction
{
    _label.text = text;
    _bar.hidden = fraction < 0;
    if (fraction >= 0) [_bar setProgress:MIN(1.0f, fraction) animated:NO];
}

@end

#pragma mark - Excluded apps

NSNotificationName const WQExcludedAppsChangedNotification = @"WQExcludedAppsChanged";
static NSString *const kWQExcludedAppsPref = @"WQExcludedApps";

NSArray<NSDictionary<NSString *, NSString *> *> *wq_excluded_apps(void)
{
    NSMutableArray *apps = [NSMutableArray new];
    for (id entry in [NSUserDefaults.standardUserDefaults arrayForKey:kWQExcludedAppsPref])
        if ([entry isKindOfClass:NSDictionary.class] && [entry[@"bundleID"] isKindOfClass:NSString.class]) [apps addObject:entry];
    return apps;
}

// Read on every row: the ids are cached until the list changes. The cache is
// cleared where the list is written, before WQExcludedAppsChangedNotification
// goes out: the Apps list and the Cache Cleaner rebuild their rows from that
// notification, and an observer that cleared the cache could run after them,
// so the first Exclude redrew with the old list and seemed to do nothing.
static NSSet<NSString *> *gExcludedIDs;

BOOL wq_app_excluded(NSString *bundleID)
{
    if (!bundleID.length) return NO;
    @synchronized (WQExcludedAppsChangedNotification) {
        if (!gExcludedIDs) {
            NSMutableSet *set = [NSMutableSet new];
            for (NSDictionary *entry in wq_excluded_apps()) [set addObject:entry[@"bundleID"]];
            gExcludedIDs = set;
        }
        return [gExcludedIDs containsObject:bundleID];
    }
}

void wq_set_app_excluded(NSString *bundleID, NSString *name, BOOL excluded)
{
    if (!bundleID.length) return;
    // The read, the change and the write are one step: two callers that
    // interleaved them could lose one exclusion.
    @synchronized (WQExcludedAppsChangedNotification) {
        NSMutableArray *apps = [wq_excluded_apps() mutableCopy];
        NSIndexSet *existing = [apps indexesOfObjectsPassingTest:^BOOL(NSDictionary *entry, NSUInteger __unused i, BOOL *__unused stop) {
            return [entry[@"bundleID"] isEqualToString:bundleID];
        }];
        [apps removeObjectsAtIndexes:existing];
        if (excluded) [apps addObject:@{@"bundleID": bundleID, @"name": name.length ? name : bundleID}];
        [NSUserDefaults.standardUserDefaults setObject:apps forKey:kWQExcludedAppsPref];
        gExcludedIDs = nil;   // before the notification: its observers read the new list
    }
    wq_log(@"apps: %@ %@", bundleID, excluded ? @"excluded" : @"included again");
    [NSNotificationCenter.defaultCenter postNotificationName:WQExcludedAppsChangedNotification object:nil];
}

@interface WQExcludedAppsViewController : UITableViewController
@end

@implementation WQExcludedAppsViewController {
    NSArray<NSDictionary<NSString *, NSString *> *> *_apps;
}

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) self.title = WQLocalizedNullable(@"Excluded Apps");
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [self reload];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:WQExcludedAppsChangedNotification object:nil];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)reload
{
    _apps = [wq_excluded_apps() sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] ?: @"" localizedCaseInsensitiveCompare:b[@"name"] ?: @""];
    }];
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)_apps.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return WQLocalized(_apps.count
        ? @"Excluded apps don't appear in Apps or the Cache Cleaner, so they are never cleaned. Tap an app or swipe it to include it again."
        : @"No excluded apps. To leave an app out of Apps and the Cache Cleaner, touch and hold it there and choose Exclude.");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"excluded"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"excluded"];
    NSDictionary<NSString *, NSString *> *app = _apps[(NSUInteger)indexPath.row];
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.text = WQVerbatim(app[@"name"] ?: app[@"bundleID"]);
    c.secondaryText = WQVerbatim(app[@"bundleID"]);
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    c.image = wq_app_icon(app[@"bundleID"]) ?: [UIImage systemImageNamed:@"app.dashed"];
    c.imageProperties.maximumSize = CGSizeMake(32, 32);
    c.imageProperties.cornerRadius = 7;
    cell.contentConfiguration = c;
    UIImageView *plus = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"plus.circle"]];
    plus.tintColor = UIColor.systemGreenColor;
    cell.accessoryView = plus;
    return cell;
}

- (void)includeAtIndexPath:(NSIndexPath *)indexPath
{
    if ((NSUInteger)indexPath.row >= _apps.count) return;
    NSDictionary<NSString *, NSString *> *app = _apps[(NSUInteger)indexPath.row];
    wq_set_app_excluded(app[@"bundleID"], nil, NO);
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self includeAtIndexPath:indexPath];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UIContextualAction *include = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
        title:WQLocalized(@"Include") handler:^(UIContextualAction *__unused a, UIView *__unused v, void (^done)(BOOL)) {
        done(YES);
        [self includeAtIndexPath:indexPath];
    }];
    include.backgroundColor = UIColor.systemGreenColor;
    return [UISwipeActionsConfiguration configurationWithActions:@[include]];
}

@end

UIViewController *wq_excluded_apps_controller(void)
{
    return [WQExcludedAppsViewController new];
}

//
//  main.m
//  WQ Files
//
//  Proof-of-concept file browser for iOS 27 that reaches other containers
//  through the worse_query sandbox escape by Taj C (forcequit),
//  https://github.com/forcequitOS/worse_query, GPL-3.0-or-later.
//  This app is GPL-3.0-or-later as well (see LICENSE).
//

#import <ImageIO/ImageIO.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sys/sysctl.h>
#import <sys/utsname.h>
#import "WQTextSupport.h"
#import "WQAccess.h"
#import "WQHotdog.h"
#import "WQShortcuts.h"
#import "WQLaunchServices.h"
#import "WQUI.h"
#import "WQScanJournal.h"
#import "WQSharing.h"
#import "WQDir.h"
#import "WQApps.h"
#import "WQCache.h"
#import "WQCacheSafety.h"
#import "WQCore.h"
#import "WQAccessSafety.h"
#import <CommonCrypto/CommonDigest.h>
#import "WQPlistEditor.h"
#import "WQPlistEditorSupport.h"
#import "WQHexViewer.h"
#import "WQSQLiteViewer.h"
#import "WQHealth.h"
#import "WQPatch.h"
#import "WQSQLiteSave.h"
#import "WQTrash.h"
#import "WQArchive.h"
#import "WQWebServer.h"
#import "WQTheme.h"
#import "WQSyntax.h"
#import "WQMediaStream.h"
#import "WQInspector.h"
#import "WQCrash.h"
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <sys/mount.h>

static BOOL wq_looks_like_uuid(NSString *name)
{
    return name.length == 36 && [[NSUUID alloc] initWithUUIDString:name] != nil;
}

static BOOL wq_regular_file_for_ui(NSString *path)
{
    struct stat st;
    if (!wq_stat(path, &st)) return NO;
    // Symbolic links are deliberately not followed: the file APIs use
    // O_NOFOLLOW and the UI must offer the same contract.
    return S_ISREG(st.st_mode);
}

#pragma mark - Item

@interface WQItem : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *bundleID;  // for the app icon
@property (nonatomic) BOOL isDir;
@property (nonatomic) BOOL isLink;
@property (nonatomic) BOOL isRegular;
@property (nonatomic) unsigned long long size;
@property (nonatomic) mode_t mode;
@property (nonatomic) uid_t uid;
// Owner and mode keep this app out (issue #57): the row is dimmed and a tap
// explains why instead of opening it.
@property (nonatomic) BOOL unreadable;
@property (nonatomic, strong) NSDate *modified;
@property (nonatomic, strong) NSDate *created;
@property (nonatomic) NSInteger childCount;   // folders, with Show Item Counts on; -1 unknown
// Folders, with Show Folder Sizes on: bytes below it, -1 until measured;
// limited when some of it couldn't be read (shown as "at least").
@property (nonatomic) long long folderSize;
@property (nonatomic) BOOL folderSizeLimited;
// Device, inode and type when listed: delete/rename/move act only on this object.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSNumber *> *identity;
@end

@implementation WQItem
- (instancetype)init
{
    if ((self = [super init])) { _childCount = -1; _folderSize = -1; }
    return self;
}
@end

// Settings → Show Item Counts (off by default): lists every subfolder, which
// is slow in other apps' containers.
static NSString *const kWQShowItemCountsPref = @"WQShowItemCounts";
// Reopen Last Folder (issue #41): off for new installations (wq_apply_new_install_defaults),
// on for those who had it before. Check for Updates: on by default.
static NSString *const kWQReopenOffPref = @"WQReopenLastFolderOff";
static NSString *const kWQLastFolderPref = @"WQLastFolder";
static NSString *const kWQUpdateCheckOffPref = @"WQUpdateCheckOff";
static NSString *const kWQUpdateCheckedPref = @"WQUpdateCheckedAt";
static BOOL wq_show_item_counts(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:kWQShowItemCountsPref];
}

// Settings → Show Folder Sizes (off by default): measures every folder in a
// list in the background, rows on screen first. Sizes are kept for ten
// minutes, so going back and forth doesn't measure again.
static NSString *const kWQShowFolderSizesPref = @"WQShowFolderSizes";
static const NSTimeInterval kWQFolderSizeMaxAge = 600;
static NSString *const kWQFolderSizesFooter = @"Show Folder Sizes: shows how much space each folder takes, measured in the background with the folders on screen first. Every file below each folder is read for this, so large folders and App Data take a while. Sizes are kept for ten minutes; pull down to measure again.";
static NSString *const kWQShortcutsFooter = @"Allow Shortcuts to Read Files and to Change Files: WQ Files adds actions to the Shortcuts app. They run without opening WQ Files and without asking. Read Files lets shortcuts and automations list folders and backups and get files from any app's data. Change Files lets them copy, move, rename, save and delete files, clean an app's caches, and back up and restore apps; deleting and cleaning also need Allow Deleting. Turn them on only if you run shortcuts you trust: a shortcut that can read files can also send them anywhere.";

// The two switch rows (reading, changing), the same in both Settings designs.
static void wq_configure_shortcuts_row(UITableViewCell *cell, UIListContentConfiguration *c, BOOL reading)
{
    c.text = WQLocalized(reading ? @"Allow Shortcuts to Read Files" : @"Allow Shortcuts to Change Files");
    c.image = [UIImage systemImageNamed:reading ? @"square.stack.3d.up" : @"square.2.layers.3d"];
    UISwitch *toggle = [UISwitch new];
    toggle.on = reading ? wq_shortcuts_may_read() : wq_shortcuts_may_change();
    [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
        BOOL on = ((UISwitch *)action.sender).isOn;
        if (reading) wq_set_shortcuts_may_read(on);
        else wq_set_shortcuts_may_change(on);
    }] forControlEvents:UIControlEventValueChanged];
    cell.contentConfiguration = c;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = toggle;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
}

static NSString *const kWQStoreIconsFooter = @"App Store Icons: other apps' icons can't be read with worse_query. When on, WQ Files asks Apple's App Store for them, which sends the ids of your apps to Apple, along with your region and preferred languages. For a sideloaded app, touch and hold it and use Choose Icon.";
static BOOL wq_show_folder_sizes(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:kWQShowFolderSizesPref];
}
static NSMutableDictionary<NSString *, NSArray *> *wq_folder_size_cache(void)
{
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    return cache;
}
static BOOL wq_folder_size_cached(NSString *path, unsigned long long *bytes, BOOL *limited)
{
    NSMutableDictionary *cache = wq_folder_size_cache();
    @synchronized (cache) {
        NSArray *entry = cache[path];
        if (!entry || NSDate.date.timeIntervalSinceReferenceDate - [entry[2] doubleValue] > kWQFolderSizeMaxAge) return NO;
        *bytes = [entry[0] unsignedLongLongValue];
        *limited = [entry[1] boolValue];
        return YES;
    }
}
static void wq_folder_size_store(NSString *path, unsigned long long bytes, BOOL limited,
                                 WQScanCancellation *cancellation)
{
    NSMutableDictionary *cache = wq_folder_size_cache();
    @synchronized (cache) {
        if (cancellation.isCancelled) return;
        if (cache.count > 5000) [cache removeAllObjects];
        cache[path] = @[@(bytes), @(limited), @(NSDate.date.timeIntervalSinceReferenceDate)];
    }
}
// A folder's contents changed here (delete, move, save): its size and its
// parents' sizes are measured again next time.
static void wq_folder_size_forget(NSString *path)
{
    NSMutableDictionary *cache = wq_folder_size_cache();
    @synchronized (cache) {
        for (NSString *key in cache.allKeys)
            if ([path isEqualToString:key] || [path hasPrefix:[key stringByAppendingString:@"/"]] ||
                [key hasPrefix:[path stringByAppendingString:@"/"]]) [cache removeObjectForKey:key];
    }
}

// Rows on screen, read by the size measuring queue to measure those first.
@interface WQVisibleFolders : NSObject
@property (atomic, copy) NSSet<NSString *> *paths;
@end
@implementation WQVisibleFolders
@end

#pragma mark - File viewer

typedef NS_ENUM(NSInteger, WQOpenMode) { WQOpenAuto, WQOpenPlist, WQOpenText, WQOpenHex, WQOpenSQLite, WQOpenMedia };
// Opens a file in the fitting viewer (Auto: chosen from its first bytes).
static void wq_open_file(UINavigationController *nav, NSString *path, BOOL readOnly, WQOpenMode mode);
static void wq_add_recent(NSString *rawPath, NSString *title, BOOL directory, BOOL readOnly);

typedef NS_ENUM(NSInteger, WQViewKind) { WQViewText, WQViewPlist, WQViewImage, WQViewHex };

static const NSUInteger kViewLimit = 4 * 1024 * 1024;
static const NSUInteger kHexLimit = 64 * 1024;

// Parsing and image creation happen on the I/O queue; the main thread only
// installs the prepared display.
@interface WQFileDisplay : NSObject
@property (nonatomic) BOOL truncated;
@property (nonatomic, strong) NSString *plistText;
@property (nonatomic) NSPropertyListFormat plistFormat;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, strong) NSString *text;
@property (nonatomic, strong) NSString *hexText;
@end
@implementation WQFileDisplay
@end

static NSString *wq_file_hex_dump(NSData *data, BOOL truncated)
{
    NSUInteger len = MIN(data.length, kHexLimit);
    const uint8_t *b = data.bytes;
    NSMutableString *out = [NSMutableString stringWithCapacity:len * 4];
    for (NSUInteger off = 0; off < len; off += 16) {
        [out appendFormat:@"%08lx  ", (unsigned long)off];
        NSMutableString *ascii = [NSMutableString new];
        for (NSUInteger i = 0; i < 16; i++) {
            if (off + i < len) {
                uint8_t c = b[off + i];
                [out appendFormat:@"%02x ", c];
                [ascii appendFormat:@"%c", (c >= 0x20 && c < 0x7f) ? c : '.'];
            } else {
                [out appendString:@"   "];
            }
        }
        [out appendFormat:@" %@\n", ascii];
    }
    if (data.length > len || truncated) [out appendString:@"\n… (only the beginning is shown)\n"];
    return out;
}

@interface WQFileViewController : UIViewController <UITextViewDelegate, WQUnsavedEditing>
@property (nonatomic) BOOL readOnly;
- (instancetype)initWithPath:(NSString *)path;
@end

@implementation WQFileViewController {
    NSString *_path;
    UITextView *_textView;
    UIImageView *_imageView;
    UIBarButtonItem *_editButton;
    WQViewKind _kind;
    NSPropertyListFormat _plistFormat;
    BOOL _truncated;
    WQEditState *_editState;
    NSDictionary<NSString *, NSNumber *> *_version;
    NSString *_syntaxLanguage;
    NSUInteger _syntaxGeneration;
}

static UIColor *wq_syntax_color(WQSyntaxKind kind)
{
    switch (kind) {
        case WQSyntaxComment: return UIColor.systemGrayColor;
        case WQSyntaxString: return UIColor.systemRedColor;
        case WQSyntaxKey: return UIColor.systemTealColor;
        case WQSyntaxKeyword: return UIColor.systemPinkColor;
        case WQSyntaxNumber: return UIColor.systemPurpleColor;
        case WQSyntaxTag: return UIColor.systemBlueColor;
        case WQSyntaxAttribute: return UIColor.systemOrangeColor;
        case WQSyntaxPreprocessor: return UIColor.systemBrownColor;
    }
    return UIColor.labelColor;
}

// Colors the text in the background; edits recolor after a short pause.
- (void)highlightAfter:(NSTimeInterval)delay
{
    NSString *language = _syntaxLanguage;
    if (!language) return;
    NSUInteger generation = ++_syntaxGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        WQFileViewController *strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf->_syntaxGeneration) return;
        NSString *text = [strongSelf->_textView.text copy];
        if (text.length > kWQSyntaxMaxLength) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSData *tokens = wq_syntax_tokens(text, language, ^BOOL {
                WQFileViewController *s = weakSelf;
                return !s || generation != s->_syntaxGeneration;
            });
            if (!tokens) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                WQFileViewController *s = weakSelf;
                if (!s || generation != s->_syntaxGeneration) return;
                UITextView *view = s->_textView;
                // Not while the keyboard is composing (marked text), or if the text moved on.
                if (view.markedTextRange) { [s highlightAfter:0.5]; return; }
                if (![view.text isEqualToString:text]) return;
                NSTextStorage *storage = view.textStorage;
                NSRange all = NSMakeRange(0, storage.length);
                [storage beginEditing];
                [storage addAttribute:NSForegroundColorAttributeName value:UIColor.labelColor range:all];
                const WQSyntaxToken *t = tokens.bytes;
                for (NSUInteger i = 0; i < tokens.length / sizeof(WQSyntaxToken); i++)
                    if (NSMaxRange(t[i].range) <= storage.length)
                        [storage addAttribute:NSForegroundColorAttributeName value:wq_syntax_color(t[i].kind) range:t[i].range];
                [storage endEditing];
                NSMutableDictionary *typing = [view.typingAttributes mutableCopy];
                typing[NSForegroundColorAttributeName] = UIColor.labelColor;
                view.typingAttributes = typing;
            });
        });
    });
}


- (instancetype)initWithPath:(NSString *)path
{
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _path = [path copy];
        _editState = [WQEditState new];
        self.title = path.lastPathComponent;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _textView = [UITextView new];
    _textView.translatesAutoresizingMaskIntoConstraints = NO;
    _textView.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    // File contents stay left-to-right in right-to-left languages, like code editors.
    _textView.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    _textView.textAlignment = NSTextAlignmentLeft;
    _textView.editable = NO;
    _textView.autocorrectionType = UITextAutocorrectionTypeNo;
    _textView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _textView.smartQuotesType = UITextSmartQuotesTypeNo;
    _textView.smartDashesType = UITextSmartDashesTypeNo;
    _textView.alwaysBounceVertical = YES;
    _textView.delegate = self;
    [self.view addSubview:_textView];
    __weak typeof(self) weakSelf = self;
    wq_set_back_action(self, ^{ [weakSelf leave]; });
    _imageView = [UIImageView new];
    _imageView.translatesAutoresizingMaskIntoConstraints = NO;
    _imageView.contentMode = UIViewContentModeScaleAspectFit;
    _imageView.hidden = YES;
    [self.view addSubview:_imageView];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    for (UIView *v in @[_textView, _imageView]) {
        [NSLayoutConstraint activateConstraints:@[
            [v.topAnchor constraintEqualToAnchor:g.topAnchor],
            [v.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
            [v.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
            [v.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
        ]];
    }
    UIBarButtonItem *share = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                                           target:self action:@selector(share:)];
    UIMenu *openAs = [UIMenu menuWithTitle:WQLocalizedNullable(@"Open As") children:@[
        [UIAction actionWithTitle:WQLocalizedNullable(@"Plist Editor") image:[UIImage systemImageNamed:@"list.bullet.indent"] identifier:nil
                          handler:^(UIAction *__unused a) { [weakSelf reopenAs:WQOpenPlist]; }],
        [UIAction actionWithTitle:WQLocalizedNullable(@"Hex Viewer") image:[UIImage systemImageNamed:@"number"] identifier:nil
                          handler:^(UIAction *__unused a) { [weakSelf reopenAs:WQOpenHex]; }],
        [UIAction actionWithTitle:WQLocalizedNullable(@"SQLite Viewer") image:[UIImage systemImageNamed:@"tablecells"] identifier:nil
                          handler:^(UIAction *__unused a) { [weakSelf reopenAs:WQOpenSQLite]; }],
        [UIAction actionWithTitle:WQLocalizedNullable(@"Media Player") image:[UIImage systemImageNamed:@"play.rectangle"] identifier:nil
                          handler:^(UIAction *__unused a) { [weakSelf reopenAs:WQOpenMedia]; }],
    ]];
    UIBarButtonItem *more = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"] menu:openAs];
    self.navigationItem.rightBarButtonItems = @[share, more];
    _textView.text = WQLocalizedNullable(@"Loading…");
    [self load];
}

static const off_t kImageReadLimit = 192 * 1024 * 1024;

// nil unless `head` starts a picture format ImageIO knows and the whole file,
// still at `version`, decodes. At most 4096 pixels on the long side.
static UIImage *wq_downsampled_image(NSString *path, NSData *head, NSDictionary *version)
{
    CGImageSourceRef probe = CGImageSourceCreateWithData((__bridge CFDataRef)head, NULL);
    BOOL picture = probe && CGImageSourceGetType(probe) != NULL;
    if (probe) CFRelease(probe);
    if (!picture) return nil;
    NSData *all = wq_read(path, (NSUInteger)kImageReadLimit + 1, NULL);
    NSDictionary *after = wq_file_version(path);
    if (!all || all.length > (NSUInteger)kImageReadLimit || !after || ![after isEqualToDictionary:version]) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)all, NULL);
    if (!source) return nil;
    NSDictionary *options = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                               (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                               (id)kCGImageSourceThumbnailMaxPixelSize: @4096 };
    CGImageRef scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!scaled) return nil;
    UIImage *image = [UIImage imageWithCGImage:scaled];
    CGImageRelease(scaled);
    return image;
}

- (void)load
{
    NSString *path = _path;
    dispatch_async(wq_io(), ^{
        NSString *error = nil;
        struct stat st;
        BOOL exists = wq_stat(path, &st);
        NSDictionary *__unused before = wq_file_version(path);
        NSData *data = wq_read(path, kViewLimit + 1, &error);
        NSDictionary *version = wq_file_version(path);
        if (data && (!before || !version || ![before isEqualToDictionary:version])) {
            data = nil;
            error = version ? @"The file changed while it was being read. Open it again."
                            : @"Could not establish a stable file version. Open it again.";
        }
        WQFileDisplay *display = nil;
        if (data) {
            display = [WQFileDisplay new];
            display.truncated = data.length > kViewLimit;
            NSData *view = display.truncated ? [data subdataWithRange:NSMakeRange(0, kViewLimit)] : data;
            // The cut can land inside a UTF-8 character: text keeps only whole ones.
            NSData *textView = display.truncated ? WQUTF8Prefix(data, kViewLimit) : data;
            if (!display.truncated) {
                NSPropertyListFormat format = 0;
                id plist = [NSPropertyListSerialization propertyListWithData:view options:0 format:&format error:nil];
                if (plist) {
                    NSData *xml = [NSPropertyListSerialization dataWithPropertyList:plist
                                                                            format:NSPropertyListXMLFormat_v1_0
                                                                           options:0 error:nil];
                    NSString *text = xml ? [[NSString alloc] initWithData:xml encoding:NSUTF8StringEncoding] : nil;
                    if (text) {
                        display.plistFormat = format;
                        display.plistText = text;
                    }
                }
            }
            // A picture larger than the view limit: the first 4 MB alone decode
            // to a cut-off picture (or to nothing). Read all of it and scale
            // it down while decoding.
            if (display.truncated && exists && st.st_size <= kImageReadLimit) {
                UIImage *whole = wq_downsampled_image(path, view, version);
                if (whole) {
                    display.image = whole;
                    display.truncated = NO;
                }
            }
            if (!display.plistText && !display.image) {
                display.image = [UIImage imageWithData:view];
                if (!display.image) {
                    NSString *text = [[NSString alloc] initWithData:textView encoding:NSUTF8StringEncoding];
                    if (text && ![text containsString:@"\0"]) display.text = text;
                    else display.hexText = wq_file_hex_dump(view, display.truncated);
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_version = version;
            if (!display) {
                NSString *hint = wq_permission_hint(path, NO);
                self->_textView.text = WQLocalizedFormat(@"Cannot read this file.\n\n%@", hint ?: error);
                return;
            }
            NSString *info = exists
                ? [NSString stringWithFormat:@"%@ · mode %o · uid %u", wq_size_text((unsigned long long)st.st_size),
                   st.st_mode & 07777, st.st_uid]
                : @"";
            self.navigationItem.prompt = info.length ? info : nil;
            if (wq_permission_hint(path, YES)) self->_readOnly = YES;   // only the owner may write it
            [self showDisplay:display];
        });
    });
}

- (void)showDisplay:(WQFileDisplay *)display
{
    _truncated = display.truncated;
    if (display.plistText) {
        _kind = WQViewPlist;
        _plistFormat = display.plistFormat;
        _textView.text = display.plistText;
        _syntaxLanguage = @"xml";
        [self highlightAfter:0];
        if (!WQPlistFormatIsWritable(display.plistFormat)) {
            _readOnly = YES;
            NSString *prompt = self.navigationItem.prompt;
            NSString *reason = WQLocalizedFormat(@"%@ · read only", WQLocalized(WQPlistFormatName(display.plistFormat)));
            self.navigationItem.prompt = prompt.length ? [prompt stringByAppendingFormat:@" · %@", reason] : reason;
        }
        if (!_readOnly) [self enableEditing];
        return;
    }
    if (display.image) {
        _kind = WQViewImage;
        _imageView.image = display.image;
        _imageView.hidden = NO;
        _textView.hidden = YES;
        return;
    }
    if (display.text) {
        _kind = WQViewText;
        _textView.text = display.text;
        _syntaxLanguage = _truncated ? nil : wq_syntax_language(_path.lastPathComponent, display.text);
        [self highlightAfter:0];
        if (!_truncated && !_readOnly) [self enableEditing];
        return;
    }
    _kind = WQViewHex;
    _textView.text = display.hexText ?: @"";
}

- (void)updateEditButton
{
    _editButton.title = _textView.editable ? WQLocalized(@"Save") : WQLocalized(@"Edit");
    _editButton.style = _textView.editable ? wq_primary_button_style() : UIBarButtonItemStylePlain;
    _editButton.enabled = !_editState.saving;
}

- (void)enableEditing
{
    if (_editButton) return;
    _editButton = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Edit") style:UIBarButtonItemStylePlain
                                                  target:self action:@selector(toggleEdit:)];
    NSArray *items = self.navigationItem.rightBarButtonItems;
    self.navigationItem.rightBarButtonItems = [items arrayByAddingObject:_editButton];
}

- (void)textViewDidChange:(UITextView *)textView
{
    if (_editState.saving) return;
    [_editState noteChange];
    [self highlightAfter:0.4];
}

- (BOOL)blockWhileSaving
{
    if (!_editState.saving) return NO;
    wq_alert(self, @"Save in progress", @"Wait for the current save to finish before leaving or making more changes.");
    return YES;
}

- (BOOL)wq_needsLeaveConfirmation
{
    return _editState.dirty || _editState.saving;
}

- (void)confirmLeaveThen:(void (^)(void))proceed
{
    if ([self blockWhileSaving]) return;
    if (!_editState.dirty) { proceed(); return; }
    UIAlertController *alert = wq_alert_controller(@"Discard changes?", @"Your text changes have not been saved.", UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Keep Editing", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Discard", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
        [self->_editState discard];
        self->_textView.editable = NO;
        [self->_textView resignFirstResponder];
        [self updateEditButton];
        proceed();
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)leave
{
    [self confirmLeaveThen:^{ [self.navigationController popViewControllerAnimated:YES]; }];
}

- (void)toggleEdit:(UIBarButtonItem *)sender
{
    if ([self blockWhileSaving]) return;
    if (!_textView.editable) {
        _textView.editable = YES;
        [self updateEditButton];
        [_textView becomeFirstResponder];
        return;
    }
    if (!_editState.dirty) {
        _textView.editable = NO;
        [_textView resignFirstResponder];
        [self updateEditButton];
        return;
    }
    if (!_version) {
        wq_alert(self, @"Cannot save", @"The file has no verified version snapshot. Reopen it before saving.");
        return;
    }
    NSData *newData = nil;
    if (_kind == WQViewPlist) {
        NSData *xml = [_textView.text dataUsingEncoding:NSUTF8StringEncoding];
        NSError *error = nil;
        id plist = xml ? [NSPropertyListSerialization propertyListWithData:xml options:0 format:NULL error:&error] : nil;
        if (!plist) {
            wq_alert(self, @"Not a valid property list", error.localizedDescription ?: @"Check the XML.");
            return;
        }
        newData = [NSPropertyListSerialization dataWithPropertyList:plist format:_plistFormat options:0 error:&error];
        if (!newData) {
            wq_alert(self, @"Cannot encode", error.localizedDescription ?: @"");
            return;
        }
    } else {
        newData = [_textView.text dataUsingEncoding:NSUTF8StringEncoding];
    }
    if (!newData) {
        wq_alert(self, @"Cannot encode", @"The text could not be encoded as UTF-8.");
        return;
    }
    NSString *message = WQLocalizedFormat(@"%@ will be overwritten in place. The current version is backed up to Backups first.", _path);
    UIAlertController *confirm = wq_alert_controller(@"Save changes?", message, UIAlertControllerStyleAlert);
    [confirm addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [confirm addAction:wq_alert_action(@"Save", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
        NSUInteger savedRevision = [self->_editState beginSave];
        self->_textView.editable = NO;
        [self->_textView resignFirstResponder];
        [self updateEditButton];
        NSString *path = self->_path;
        NSDictionary *expectedVersion = [self->_version copy];
        dispatch_async(wq_io(), ^{
            NSString *error = nil;
            NSDictionary *newVersion = nil;
            BOOL ok = wq_write_if_unchanged_get_version(path, newData, expectedVersion, &newVersion, &error);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self->_editState finishSave:ok revision:savedRevision];
                if (ok) self->_version = newVersion;
                self->_textView.editable = self->_editState.dirty;
                [self updateEditButton];
                if (!ok) wq_alert(self, @"Save failed", error ?: wq_permission_hint(path, YES) ?: @"Unknown error");
            });
        });
    })];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)share:(UIBarButtonItem *)sender
{
    wq_share(self, _path, nil);
}

- (void)reopenAs:(WQOpenMode)mode
{
    [self confirmLeaveThen:^{
        UINavigationController *nav = self.navigationController;
        NSString *path = self->_path;
        BOOL readOnly = self->_readOnly;
        [nav popViewControllerAnimated:NO];
        wq_open_file(nav, path, readOnly, mode);
    }];
}

@end

#pragma mark - Choosing a viewer

static WQOpenMode wq_sniff(NSData *head)
{
    const uint8_t *b = head.bytes;
    NSUInteger n = head.length;
    if (n >= 7 && memcmp(b, "bplist0", 7) == 0) return WQOpenPlist;
    if (wq_is_sqlite_header(head)) return WQOpenSQLite;
    if ((n >= 8 && memcmp(b, "\x89PNG", 4) == 0) || (n >= 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) ||
        (n >= 4 && memcmp(b, "GIF8", 4) == 0) || (n >= 12 && memcmp(b + 4, "ftyp", 4) == 0))
        return WQOpenText;   // images: the file viewer renders them
    if (n == 0) return WQOpenText;
    if (memchr(b, 0, n)) return WQOpenHex;
    NSString *text = nil;
    for (NSUInteger cut = 0; cut < 4 && !text && cut < n; cut++)   // the sample may end mid-character
        text = [[NSString alloc] initWithBytes:b length:n - cut encoding:NSUTF8StringEncoding];
    if (!text) return WQOpenHex;
    if ([text containsString:@"<plist"] || [text containsString:@"<!DOCTYPE plist"]) return WQOpenPlist;
    return WQOpenText;
}

static NSUInteger wq_open_generation;

// Audio and video by extension; local HLS playlists open as text (see
// WQMediaStream).
static BOOL wq_is_media_name(NSString *name)
{
    return [WQMediaStream opensAsMediaByDefault:name];
}

// Fallback copies live in their own folder, tmp/wq-media/<UUID>/, owned by
// one object. The player that plays the copy keeps the owner; when the player
// goes away (or a late copy finds no player), the owner deletes exactly that
// folder, so one player's copy never removes another's.
@interface WQMediaCopyDir : NSObject
@property (nonatomic, readonly, copy) NSString *path;
@end

@implementation WQMediaCopyDir

+ (NSString *)root
{
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"wq-media"];
}

- (instancetype)init
{
    if ((self = [super init])) _path = [WQMediaCopyDir.root stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    return self;
}

- (void)dealloc
{
    NSString *path = _path;
    dispatch_async(wq_io(), ^{ [NSFileManager.defaultManager removeItemAtPath:path error:nil]; });
}

@end

static char kWQMediaCopyDirsKey;

static void wq_media_keep_copy_dir(UIViewController *owner, WQMediaCopyDir *dir)
{
    NSMutableArray *dirs = objc_getAssociatedObject(owner, &kWQMediaCopyDirsKey);
    if (!dirs) {
        dirs = [NSMutableArray new];
        objc_setAssociatedObject(owner, &kWQMediaCopyDirsKey, dirs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [dirs addObject:dir];
}

// At launch: every copy left in tmp/wq-media belongs to an earlier run. Runs
// on the serial I/O queue ahead of any new copy.
static void wq_media_sweep_stale(void)
{
    dispatch_async(wq_io(), ^{
        NSString *root = WQMediaCopyDir.root;
        if ([NSFileManager.defaultManager removeItemAtPath:root error:nil]) wq_log(@"media: removed stale copies");
    });
}

// Copies the file into a new folder of its own and calls back on the main
// queue with the local URL (and the folder's owner) or an error.
static void wq_media_copy(NSString *path, void (^done)(NSURL *_Nullable local, WQMediaCopyDir *_Nullable dir, NSString *_Nullable error))
{
    dispatch_async(wq_io(), ^{
        WQMediaCopyDir *dir = [WQMediaCopyDir new];
        NSString *error = nil;
        NSString *local = [dir.path stringByAppendingPathComponent:path.lastPathComponent];
        BOOL ok = [NSFileManager.defaultManager createDirectoryAtPath:dir.path withIntermediateDirectories:YES
                                                           attributes:@{NSFilePosixPermissions: @0700} error:nil];
        if (ok) ok = wq_copy_to_local(path, local, &error);
        else error = WQLocalized(@"The file could not be read.");
        wq_log(@"media: copy %@ -> %@", path.lastPathComponent, ok ? @"OK" : error);
        dispatch_async(dispatch_get_main_queue(), ^{
            done(ok ? [NSURL fileURLWithPath:local] : nil, dir, ok ? nil : (error ?: WQLocalized(@"The file could not be read.")));
        });
    });
}

// Plays audio and video. It streams the file through WQ Files (the media
// process can't read other apps' folders itself), so playback starts at once
// and seeking reads only what's needed. Every range comes from one descriptor
// opened here; if the file changes underneath, the stream fails and the file
// is copied once instead. Types that can't stream that way, and files whose
// stream fails, are copied to a temporary folder of their own and played from
// there.
static void wq_open_media(UINavigationController *nav, NSString *path, BOOL (^stillWanted)(void))
{
    UIViewController *host = nav.topViewController;
    dispatch_async(wq_io(), ^{
        WQMediaFileReader *reader = [[WQMediaFileReader alloc] initWithDescriptor:wq_open_for_reading(path)];
        BOOL regular = reader != nil;
        unsigned long long size = reader.size;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!stillWanted()) return;
            [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:nil];
            AVPlayerViewController *player = [AVPlayerViewController new];
            player.title = path.lastPathComponent;
            __weak AVPlayerViewController *weakPlayer = player;
            // Fallback: copy, then swap the copy into the same player. The
            // player owns the copy's folder from then on.
            void (^playCopy)(NSString *) = ^(NSString *why) {
                wq_log(@"media: %@: %@; copying it first", path.lastPathComponent, why);
                AVPlayerViewController *p = weakPlayer;
                if (p && !p.player) p.player = [AVPlayer new];
                UIAlertController *hud = wq_alert_controller(@"Preparing…", WQVerbatim(path.lastPathComponent), UIAlertControllerStyleAlert);
                UIViewController *presenter = p.viewIfLoaded.window ? p : host;
                [presenter presentViewController:hud animated:YES completion:nil];
                wq_media_copy(path, ^(NSURL *local, WQMediaCopyDir *dir, NSString *error) {
                    void (^finish)(void) = ^{
                        AVPlayerViewController *q = weakPlayer;
                        if (!local) {
                            wq_alert(q.viewIfLoaded.window ? q : host, @"Cannot play", error);
                            return;
                        }
                        // No player any more: dir is released with this
                        // block and removes the copy.
                        if (!q) return;
                        wq_media_keep_copy_dir(q, dir);
                        [q.player replaceCurrentItemWithPlayerItem:[AVPlayerItem playerItemWithURL:local]];
                        [q.player play];
                    };
                    if (presenter.presentedViewController == hud) [presenter dismissViewControllerAnimated:YES completion:finish];
                    else finish();
                });
            };
            AVPlayerItem *item = nil;
            if (regular) {
                item = [WQMediaStream playerItemForName:path.lastPathComponent size:size
                    read:^NSData *(unsigned long long offset, NSUInteger length, NSString **error) {
                        return [reader readOffset:offset length:length error:error];
                    } onFailure:^(NSString *reason) {
                        if (weakPlayer) playCopy([@"streaming failed: " stringByAppendingString:reason]);
                    }];
            }
            [nav pushViewController:player animated:YES];
            if (item) {
                wq_log(@"media: streaming %@ (%@, %@)", path.lastPathComponent,
                       [WQMediaStream contentTypeForFileName:path.lastPathComponent], wq_size_text(size));
                player.player = [AVPlayer playerWithPlayerItem:item];
                [player.player play];
            } else {
                playCopy(regular ? @"type can't be streamed" : @"not a regular file or not readable");
            }
        });
    });
}

static void wq_open_file(UINavigationController *nav, NSString *path, BOOL readOnly, WQOpenMode mode)
{
    if (!nav || !path.length) return;
    wq_add_recent(path, path.lastPathComponent, NO, readOnly);
    // All calls originate on the main thread. A newer explicit or automatic
    // open invalidates older sniff requests, and leaving the originating screen
    // also prevents a late push.
    NSUInteger request = ++wq_open_generation;
    UIViewController *origin = nav.topViewController;
    void (^push)(WQOpenMode) = ^(WQOpenMode m) {
        if (request != wq_open_generation || nav.topViewController != origin) return;
        if (m == WQOpenMedia) {
            wq_open_media(nav, path, ^BOOL { return request == wq_open_generation && nav.topViewController == origin; });
            return;
        }
        UIViewController *vc;
        if (m == WQOpenPlist) {
            WQPlistEditorViewController *editor = [[WQPlistEditorViewController alloc] initWithPath:path readOnly:readOnly];
            __weak UINavigationController *weakNav = nav;
            editor.openAsText = ^{ wq_open_file(weakNav, path, readOnly, WQOpenText); };
            editor.openAsHex = ^{ wq_open_file(weakNav, path, readOnly, WQOpenHex); };
            vc = editor;
        } else if (m == WQOpenHex) {
            vc = [[WQHexViewController alloc] initWithPath:path readOnly:readOnly];
        } else if (m == WQOpenSQLite) {
            vc = [[WQSQLiteViewController alloc] initWithPath:path readOnly:readOnly];
        } else {
            WQFileViewController *file = [[WQFileViewController alloc] initWithPath:path];
            file.readOnly = readOnly;
            vc = file;
        }
        [nav pushViewController:vc animated:YES];
    };
    if (mode == WQOpenAuto && wq_is_media_name(path)) mode = WQOpenMedia;
    // Checking the file can wait for access to its folder: never on the
    // main thread, so a slow grant doesn't freeze the screen.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (!wq_regular_file_for_ui(path)) {
            struct stat st;
            BOOL link = wq_stat(path, &st) && S_ISLNK(st.st_mode);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!origin || request != wq_open_generation || nav.topViewController != origin) return;
                wq_alert(origin, link ? @"Symbolic link" : @"Cannot open this item",
                         link ? @"WQ Files does not follow symbolic links for viewing, sharing or editing."
                              : @"Only regular files can be viewed.");
            });
            return;
        }
        WQOpenMode m = mode;
        if (m == WQOpenAuto) {
            NSData *head = wq_permission_hint(path, NO) ? nil : wq_read_range(path, 0, 4096, NULL);
            m = head ? wq_sniff(head) : WQOpenText;   // unreadable: the file viewer shows why
        }
        dispatch_async(dispatch_get_main_queue(), ^{ push(m); });
    });
}

#pragma mark - Folder

static NSString *wq_folder_date_text(NSDate *date)
{
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.dateStyle = NSDateFormatterShortStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
        formatter.locale = NSLocale.autoupdatingCurrentLocale;
    });
    return date ? [formatter stringFromDate:date] : @"";
}

#pragma mark - Folder sorting

// One sort order for all folders, remembered. Each key starts in its natural
// direction (A–Z, newest first, largest first); picking it again reverses it.
typedef NS_ENUM(NSInteger, WQSortKey) { WQSortName, WQSortModified, WQSortCreated, WQSortSize };
// Container lists (App Data, App Groups…): 0 all, 1 Apple, 2 other, 3 backed up.
static NSString *const kWQContainerFilterPref = @"WQContainerFilter";

static BOOL wq_id_is_apple(NSString *identifier)
{
    for (NSString *prefix in @[@"com.apple.", @"group.com.apple.", @"systemgroup.com.apple."])
        if ([identifier hasPrefix:prefix]) return YES;
    return NO;
}

static NSString *const kWQSortKeyPref = @"WQFolderSortKey";
static NSString *const kWQSortAscendingPref = @"WQFolderSortAscending";
static NSString *const kWQFoldersFirstPref = @"WQFolderSortFoldersFirst";

static WQSortKey wq_sort_key(void)
{
    NSInteger key = [NSUserDefaults.standardUserDefaults integerForKey:kWQSortKeyPref];
    return key >= WQSortName && key <= WQSortSize ? (WQSortKey)key : WQSortName;
}

static BOOL wq_sort_ascending(void)
{
    id value = [NSUserDefaults.standardUserDefaults objectForKey:kWQSortAscendingPref];
    return value ? [value boolValue] : YES;
}

static BOOL wq_folders_first(void)
{
    id value = [NSUserDefaults.standardUserDefaults objectForKey:kWQFoldersFirstPref];
    return value ? [value boolValue] : YES;
}

static void wq_choose_sort(WQSortKey key)
{
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    BOOL ascending = key == wq_sort_key() ? !wq_sort_ascending() : key == WQSortName;
    [d setInteger:key forKey:kWQSortKeyPref];
    [d setBool:ascending forKey:kWQSortAscendingPref];
}

static NSString *wq_sort_direction_text(WQSortKey key, BOOL ascending)
{
    switch (key) {
        case WQSortName: return ascending ? WQLocalized(@"A–Z") : WQLocalized(@"Z–A");
        case WQSortSize: return ascending ? WQLocalized(@"Smallest first") : WQLocalized(@"Largest first");
        default: return ascending ? WQLocalized(@"Oldest first") : WQLocalized(@"Newest first");
    }
}

// An app's backup folder (Documents/AppBackups/<bundle id>): its backups are
// named by date, and listed newest first like the restore picker.
static BOOL wq_is_app_backup_folder(NSString *path)
{
    NSString *root = WQCanonicalVarPath(wq_app_backup_root().stringByStandardizingPath);
    return root.length && [WQCanonicalVarPath(path.stringByStandardizingPath.stringByDeletingLastPathComponent) isEqualToString:root];
}

static NSArray<WQItem *> *wq_sorted_items(NSArray<WQItem *> *items, BOOL newestFirst)
{
    WQSortKey key = wq_sort_key();
    BOOL ascending = wq_sort_ascending(), foldersFirst = wq_folders_first();
    // By name, date-named backups go newest first (the restore picker's
    // order); the other sort keys stay as chosen.
    if (newestFirst && key == WQSortName) ascending = NO;
    return [items sortedArrayUsingComparator:^NSComparisonResult(WQItem *a, WQItem *b) {
        if (foldersFirst && a.isDir != b.isDir) return a.isDir ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult r = NSOrderedSame;
        switch (key) {
            case WQSortName: break;
            case WQSortModified: r = [(a.modified ?: NSDate.distantPast) compare:(b.modified ?: NSDate.distantPast)]; break;
            case WQSortCreated: r = [(a.created ?: NSDate.distantPast) compare:(b.created ?: NSDate.distantPast)]; break;
            case WQSortSize: {
                // Folders by their measured size (Show Folder Sizes), else 0.
                unsigned long long sa = a.isDir ? (unsigned long long)MAX(0LL, a.folderSize) : a.size;
                unsigned long long sb = b.isDir ? (unsigned long long)MAX(0LL, b.folderSize) : b.size;
                r = sa < sb ? NSOrderedAscending : sa > sb ? NSOrderedDescending : NSOrderedSame;
                break;
            }
        }
        NSComparisonResult byName = [(a.label ?: a.name ?: @"") localizedStandardCompare:(b.label ?: b.name ?: @"")];
        if (key == WQSortName) r = byName;
        if (r == NSOrderedSame) return byName;
        return ascending ? r : (NSComparisonResult)-r;
    }];
}

// Sidebar letter for an entry: its first letter without accents, "#" for the rest.
static NSString *wq_index_letter(NSString *name)
{
    if (!name.length) return @"#";
    NSString *first = [[name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]]
                       stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch locale:nil].uppercaseString;
    unichar c = first.length ? [first characterAtIndex:0] : 0;
    return (c >= 'A' && c <= 'Z') ? [NSString stringWithCharacters:&c length:1] : @"#";
}

static NSString *const kWQFavorites = @"WQFavorites";
static NSString *const kWQFavoritesOnTopPref = @"WQFavoritesOnTop";   // new design: the section's place on the start screen

static NSArray<NSDictionary *> *wq_favorites(void)
{
    // Like wq_recents: a damaged preferences entry must not crash the start
    // screen when its path or title is read.
    NSMutableArray *valid = [NSMutableArray new];
    for (id entry in [NSUserDefaults.standardUserDefaults arrayForKey:kWQFavorites] ?: @[]) {
        if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"path"] isKindOfClass:NSString.class]) continue;
        if (entry[@"title"] && ![entry[@"title"] isKindOfClass:NSString.class]) continue;
        if (entry[@"readOnly"] && ![entry[@"readOnly"] isKindOfClass:NSNumber.class]) continue;
        [valid addObject:entry];
    }
    return valid;
}

static NSUInteger wq_favorite_index(NSArray<NSDictionary *> *favorites, NSString *path);
BOOL wq_is_favorite(NSString *path)
{
    return wq_favorite_index(wq_favorites(), path) != NSNotFound;
}

static NSUInteger wq_favorite_index(NSArray<NSDictionary *> *favorites, NSString *path)
{
    return [favorites indexOfObjectPassingTest:^BOOL(NSDictionary *entry, NSUInteger __unused index, BOOL *__unused stop) {
        return [entry[@"path"] isEqualToString:path];
    }];
}

void wq_set_favorite(NSString *path, NSString *_Nullable title, BOOL readOnly, BOOL add)
{
    NSMutableArray *favorites = [wq_favorites() mutableCopy];
    NSUInteger index = wq_favorite_index(favorites, path);
    if (add && index == NSNotFound)
        [favorites addObject:@{@"path": path, @"title": title ?: path, @"readOnly": @(readOnly)}];
    else if (!add && index != NSNotFound)
        [favorites removeObjectAtIndex:index];
    [NSUserDefaults.standardUserDefaults setObject:favorites forKey:kWQFavorites];
}

// Recent folders and files (home screen "Recent", classic Tools → Recent).
// Newest first, at most kWQRecentsMax. Entry points that are always on the
// home screen (container roots, backups) aren't recorded. Drilling down
// replaces the folders passed through on the way (within two minutes), so
// App Data → WhatsApp → Documents leaves Documents, not all three.
static NSString *const kWQRecents = @"WQRecents";
static NSString *const kWQRecentsChanged = @"WQRecentsChanged";
static const NSUInteger kWQRecentsMax = 10;

static NSArray<NSDictionary *> *wq_recents(void)
{
    NSMutableArray *valid = [NSMutableArray new];
    for (id entry in [NSUserDefaults.standardUserDefaults arrayForKey:kWQRecents] ?: @[])
        if ([entry isKindOfClass:NSDictionary.class] && [entry[@"path"] isKindOfClass:NSString.class]) [valid addObject:entry];
    return valid;
}

static void wq_save_recents(NSArray<NSDictionary *> *list)
{
    [NSUserDefaults.standardUserDefaults setObject:list forKey:kWQRecents];
    [NSNotificationCenter.defaultCenter postNotificationName:kWQRecentsChanged object:nil];
}

// What the Containers list leaves out on this device, and why; nil when
// everything is offered. hotd0g reaches only /private/var/mobile (Containers,
// Media, and Library on iOS 27 only: iOS 15-18 refuse it, #98), so where it is the only route System Data, System Groups
// and the rest of /private/var/containers are hidden, while Internal Daemons
// are listed directly (no file-id scan).
static NSString *wq_unreachable_areas_note(void)
{
    if (wq_system_areas_reachable()) return nil;
    if (!wq_worse_query_supported_os())
        return WQLocalized(@"With hotd0g, WQ Files reaches app, extension, daemon and App Group data and Media under /var/mobile. On iOS 18 and earlier, Library (/var/mobile/Library) is refused. System Data, System Groups and other folders under /var/containers can't be reached.");
    return WQLocalized(@"On iOS 26, System Data and System Groups can't be reached (worse_query covers them on iOS 27 only), and Internal Daemons need a scan of every file id: the first one can take most of an hour on a well-used device, later ones only check new files.");
}

// The container a path lies in (".../Data/Application/<UUID>"), or nil.
static NSString *wq_recent_container(NSString *path)
{
    for (NSString *root in @[@"/private/var/mobile/Containers/Data/Application", @"/private/var/mobile/Containers/Data/PluginKitPlugin",
                             @"/private/var/mobile/Containers/Shared/AppGroup", @"/private/var/mobile/Containers/Data/InternalDaemon",
                             @"/private/var/containers/Data/System", @"/private/var/containers/Shared/SystemGroup"]) {
        NSString *prefix = [root stringByAppendingString:@"/"];
        if (![path hasPrefix:prefix]) continue;
        NSString *uuid = [path substringFromIndex:prefix.length].pathComponents.firstObject;
        return uuid.length == 36 ? [prefix stringByAppendingString:uuid] : nil;
    }
    return nil;
}

static BOOL wq_recent_skipped(NSString *path)
{
    NSMutableSet *roots = [NSMutableSet setWithArray:@[@"/", @"/private/var", @"/private/var/mobile",
        @"/private/var/mobile/Containers/Data/Application", @"/private/var/mobile/Containers/Data/PluginKitPlugin",
        @"/private/var/mobile/Containers/Shared/AppGroup", @"/private/var/mobile/Containers/Data/InternalDaemon",
        @"/private/var/containers/Data/System", @"/private/var/containers/Shared/SystemGroup",
        @"/private/var/containers/Bundle/Application"]];
    if (wq_backup_root().length) [roots addObject:WQCanonicalVarPath(wq_backup_root())];
    if (wq_app_backup_root().length) [roots addObject:WQCanonicalVarPath(wq_app_backup_root())];
    return [roots containsObject:path];
}

static void wq_add_recent(NSString *rawPath, NSString *title, BOOL directory, BOOL readOnly)
{
    if (!rawPath.length) return;
    NSString *path = WQCanonicalVarPath(rawPath);
    if (wq_recent_skipped(path)) return;
    NSMutableArray<NSDictionary *> *list = [NSMutableArray new];
    for (NSDictionary *entry in wq_recents()) {
        NSString *other = entry[@"path"];
        if ([other isEqualToString:path]) continue;
        NSDate *when = [entry[@"date"] isKindOfClass:NSDate.class] ? entry[@"date"] : nil;
        if (directory && [entry[@"dir"] boolValue] && [path hasPrefix:[other stringByAppendingString:@"/"]] &&
            when && -when.timeIntervalSinceNow < 120) continue;   // passed through on the way here
        [list addObject:entry];
    }
    NSMutableDictionary *entry = [@{@"path": path, @"title": title.length ? title : path.lastPathComponent,
                                    @"dir": @(directory), @"readOnly": @(readOnly), @"date": NSDate.date} mutableCopy];
    [list insertObject:entry atIndex:0];
    while (list.count > kWQRecentsMax) [list removeLastObject];
    wq_save_recents(list);
    // Which app it belongs to, for the subtitle: needs the container's label,
    // which can mean file access, so never on the main thread.
    NSString *container = wq_recent_container(path);
    if (!container) return;
    dispatch_async(wq_io(), ^{
        NSString *bid = wq_container_label(container);
        NSString *app = bid ? (wq_display_name(bid) ?: bid) : nil;
        if (!app.length) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableArray<NSDictionary *> *current = [wq_recents() mutableCopy];
            for (NSUInteger i = 0; i < current.count; i++) {
                if (![current[i][@"path"] isEqualToString:path]) continue;
                NSMutableDictionary *updated = [current[i] mutableCopy];
                updated[@"app"] = app;
                current[i] = updated;
                wq_save_recents(current);
                break;
            }
        });
    });
}

static void wq_remove_recent(NSString *path)
{
    NSMutableArray<NSDictionary *> *list = [wq_recents() mutableCopy];
    [list filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *entry, NSDictionary *__unused bindings) {
        return ![entry[@"path"] isEqualToString:path];
    }]];
    wq_save_recents(list);
}

// "WhatsApp · Documents/Chats" for a path inside a container, else the path.
static NSString *wq_recent_subtitle(NSDictionary *entry)
{
    NSString *path = entry[@"path"], *app = [entry[@"app"] isKindOfClass:NSString.class] ? entry[@"app"] : nil;
    NSString *container = wq_recent_container(path);
    if (!app.length || !container) return path;
    NSString *inside = path.length > container.length ? [path substringFromIndex:container.length + 1] : @"";
    return inside.length ? [NSString stringWithFormat:@"%@ · %@", app, inside] : app;
}

// Items picked with Move, waiting for "Move Here" in another folder, with the
// identity (device, inode, type) each had when picked, or NSNull if unknown.
static NSArray<NSString *> *gWQMovePaths;
static NSArray *gWQMoveIdentities;
static BOOL gWQCopyPending;
static NSString *const kWQMoveChanged = @"WQMoveChanged";

static void wq_set_move_paths(NSArray<NSString *> *paths, NSArray *identities, BOOL copying)
{
    gWQCopyPending = paths.count > 0 && copying;
    gWQMovePaths = paths.count ? [paths copy] : nil;
    gWQMoveIdentities = paths.count && identities.count == paths.count ? [identities copy] : nil;
    [NSNotificationCenter.defaultCenter postNotificationName:kWQMoveChanged object:nil];
}

static NSDictionary<NSString *, NSNumber *> *wq_identity_at(NSArray *identities, NSUInteger index)
{
    id identity = index < identities.count ? identities[index] : nil;
    return [identity isKindOfClass:NSDictionary.class] ? identity : nil;
}

// ZIP reading and writing through WQAccess, so other apps' files work too.
// Go to Path: a path on the clipboard, else the last one opened here, else
// empty with an example (/private/var itself can't be opened, so it was a
// useless default).
static NSString *const kWQLastGoToPathPref = @"WQLastGoToPath";

static void wq_go_to_path_prefill(UITextField *field)
{
    NSString *clip = UIPasteboard.generalPasteboard.hasStrings ? UIPasteboard.generalPasteboard.string : nil;
    clip = [clip stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *last = [NSUserDefaults.standardUserDefaults stringForKey:kWQLastGoToPathPref];
    if ([clip hasPrefix:@"/"] && ![clip containsString:@"\n"]) field.text = clip;
    else if ([last hasPrefix:@"/"]) field.text = last;
    field.placeholder = @"/private/var/mobile/Containers/Data/Application/…";
}

static WQArchiveIO *wq_app_archive_io(void)
{
    WQArchiveIO *io = [WQArchiveIO new];
    io.stat = ^BOOL(NSString *path, struct stat *st) { return wq_stat(path, st); };
    io.list = ^NSArray<NSString *> *(NSString *dir) { return wq_list(dir, NULL); };
    io.openRead = ^int(NSString *path) { return wq_open_for_reading(path); };
    return io;
}

static NSString *wq_temp_work_dir(NSString *prefix)
{
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"%@-%@", prefix, NSUUID.UUID.UUIDString]];
    return [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil] ? dir : nil;
}

// Changes the rwx bits of one file or folder (Get Info > Permissions).
@interface WQPermissionsViewController : UITableViewController
- (instancetype)initWithPath:(NSString *)path mode:(mode_t)mode folder:(BOOL)folder
                    identity:(nullable NSDictionary<NSString *, NSNumber *> *)identity
                     changed:(void (^)(mode_t mode))changed;
@end

// Get Info: what WQ Files knows about one item. Sizes of folders, item
// counts and a file's SHA-256 are worked out in the background; leaving the
// screen stops that work.
@interface WQInfoViewController : UITableViewController
// `editable`: the Permissions row opens an editor for the item `identity` names.
- (instancetype)initWithPath:(NSString *)path editable:(BOOL)editable
                    identity:(nullable NSDictionary<NSString *, NSNumber *> *)identity;
@end

@implementation WQInfoViewController {
    NSString *_path;
    NSMutableArray<NSArray<NSString *> *> *_rows;   // @[title, value]
    WQScanCancellation *_cancellation;
    BOOL _editable, _modeKnown, _folder;
    mode_t _mode;
    NSDictionary<NSString *, NSNumber *> *_identity;
}

- (instancetype)initWithPath:(NSString *)path editable:(BOOL)editable identity:(NSDictionary<NSString *, NSNumber *> *)identity
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _path = [path copy];
        _editable = editable;
        _identity = [identity copy];
        _rows = [NSMutableArray new];
        self.title = WQVerbatim(path.lastPathComponent);
    }
    return self;
}

static NSString *wq_info_mode_text(mode_t mode)
{
    char text[11] = "----------";
    text[0] = S_ISDIR(mode) ? 'd' : S_ISLNK(mode) ? 'l' : S_ISREG(mode) ? '-' : '?';
    const char *bits = "rwxrwxrwx";
    for (int i = 0; i < 9; i++) if (mode & (1 << (8 - i))) text[i + 1] = bits[i];
    return [NSString stringWithFormat:@"%s (%03o)", text, mode & 0777];
}

static NSString *wq_info_date(struct timespec ts)
{
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)ts.tv_sec + ts.tv_nsec / 1e9];
    return [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterMediumStyle];
}

- (void)setValue:(NSString *)value forRow:(NSString *)title
{
    for (NSUInteger i = 0; i < _rows.count; i++)
        if ([_rows[i][0] isEqualToString:title]) { _rows[i] = @[title, value]; [self.tableView reloadData]; return; }
    [_rows addObject:@[title, value]];
    [self.tableView reloadData];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    NSString *path = _path;
    WQScanCancellation *cancellation = [WQScanCancellation new];
    _cancellation = cancellation;
    __weak typeof(self) weakSelf = self;
    [self setValue:WQVerbatim(path) forRow:WQLocalized(@"Path")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct stat st;
        BOOL found = wq_stat(path, &st);
        void (^show)(NSString *, NSString *) = ^(NSString *title, NSString *value) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf setValue:value forRow:title]; });
        };
        if (!found) { show(WQLocalized(@"Kind"), WQLocalized(@"Not found")); return; }
        NSString *kind = S_ISDIR(st.st_mode) ? WQLocalized(@"Folder") : S_ISREG(st.st_mode) ? WQLocalized(@"File")
                       : S_ISLNK(st.st_mode) ? WQLocalized(@"Symbolic link") : WQLocalized(@"Special file");
        show(WQLocalized(@"Kind"), kind);
        if (S_ISREG(st.st_mode)) show(WQLocalized(@"Size"), WQVerbatim([NSString stringWithFormat:@"%@ (%lld bytes)",
                                                                         wq_size_text((unsigned long long)st.st_size), (long long)st.st_size]));
        if (S_ISDIR(st.st_mode)) show(WQLocalized(@"Size"), WQLocalized(@"Calculating…"));
        show(WQLocalized(@"Created"), WQVerbatim(wq_info_date(st.st_birthtimespec)));
        show(WQLocalized(@"Modified"), WQVerbatim(wq_info_date(st.st_mtimespec)));
        show(WQLocalized(@"Owner"), WQVerbatim([NSString stringWithFormat:@"uid %u, gid %u", st.st_uid, st.st_gid]));
        show(WQLocalized(@"Permissions"), WQVerbatim(wq_info_mode_text(st.st_mode)));
        mode_t mode = st.st_mode;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf->_mode = mode;
            strongSelf->_folder = S_ISDIR(mode);
            strongSelf->_modeKnown = S_ISDIR(mode) || S_ISREG(mode);
            [strongSelf.tableView reloadData];
        });
        show(WQLocalized(@"Inode"), WQVerbatim([NSString stringWithFormat:@"%llu (device %d)", (unsigned long long)st.st_ino, st.st_dev]));
        if (S_ISLNK(st.st_mode)) {
            char target[PATH_MAX];
            ssize_t n = readlink(path.fileSystemRepresentation, target, sizeof(target) - 1);
            if (n >= 0) { target[n] = 0; show(WQLocalized(@"Points to"), WQVerbatim(@(target) ?: @"?")); }
        }
        if (S_ISDIR(st.st_mode)) {
            WQTreeCount count = wq_tree_count(path, 1000000);
            if (cancellation.isCancelled) return;
            unsigned long long bytes = 0;
            WQMeasureResult measured = wq_measure_tree(path, cancellation, &bytes);
            if (measured == WQMeasureResultCancelled) return;
            NSString *size = wq_size_text(bytes);
            if (measured != WQMeasureResultKnown || count.state != WQTreeCountExact)
                size = WQLocalizedFormat(@"at least %@ (some items couldn't be read)", size);
            show(WQLocalized(@"Size"), WQVerbatim(size));
            show(WQLocalized(@"Files"), WQVerbatim([NSString stringWithFormat:@"%lu%@", (unsigned long)(count.regular + count.other),
                                                   count.state == WQTreeCountLimited ? @"+" : @""]));
        }
        if (S_ISREG(st.st_mode)) {
            show(@"SHA-256", WQLocalized(@"Calculating…"));
            int fd = wq_open_for_reading(path);
            if (fd < 0) { show(@"SHA-256", WQLocalized(@"The file could not be read.")); return; }
            CC_SHA256_CTX ctx;
            CC_SHA256_Init(&ctx);
            uint8_t buffer[256 * 1024];
            BOOL ok = YES;
            for (;;) {
                if (cancellation.isCancelled) { ok = NO; break; }
                ssize_t n = read(fd, buffer, sizeof(buffer));
                if (n < 0 && errno == EINTR) continue;
                if (n < 0) { ok = NO; break; }
                if (n == 0) break;
                CC_SHA256_Update(&ctx, buffer, (CC_LONG)n);
            }
            close(fd);
            if (cancellation.isCancelled) return;
            unsigned char digest[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256_Final(digest, &ctx);
            NSMutableString *hex = [NSMutableString new];
            for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
            show(@"SHA-256", ok ? WQVerbatim(hex) : WQLocalized(@"The file could not be read."));
        }
    });
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    if (self.isMovingFromParentViewController || !self.navigationController) [_cancellation cancel];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_rows.count; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return WQLocalized(@"Tap a row to copy its value.");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"info"];
    UIListContentConfiguration *c = [UIListContentConfiguration valueCellConfiguration];
    c.prefersSideBySideTextAndSecondaryText = NO;
    c.text = _rows[(NSUInteger)indexPath.row][0];
    c.secondaryText = _rows[(NSUInteger)indexPath.row][1];
    c.secondaryTextProperties.numberOfLines = 0;
    c.secondaryTextProperties.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    cell.contentConfiguration = c;
    cell.accessoryType = [self canEditRow:indexPath.row] ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    return cell;
}

- (BOOL)canEditRow:(NSInteger)row
{
    return _editable && _modeKnown && [_rows[(NSUInteger)row][0] isEqualToString:WQLocalized(@"Permissions")];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self canEditRow:indexPath.row]) {
        __weak typeof(self) weakSelf = self;
        WQPermissionsViewController *editor = [[WQPermissionsViewController alloc]
            initWithPath:_path mode:_mode folder:_folder identity:_identity changed:^(mode_t mode) {
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf->_mode = (strongSelf->_mode & ~(mode_t)0777) | mode;
                [strongSelf setValue:WQVerbatim(wq_info_mode_text(strongSelf->_mode)) forRow:WQLocalized(@"Permissions")];
            }];
        [self.navigationController pushViewController:editor animated:YES];
        return;
    }
    UIPasteboard.generalPasteboard.string = _rows[(NSUInteger)indexPath.row][1];
}

@end

@implementation WQPermissionsViewController {
    NSString *_path;
    NSDictionary<NSString *, NSNumber *> *_identity;
    mode_t _original, _mode;
    BOOL _folder;
    void (^_changed)(mode_t);
}

- (instancetype)initWithPath:(NSString *)path mode:(mode_t)mode folder:(BOOL)folder
                    identity:(NSDictionary<NSString *, NSNumber *> *)identity changed:(void (^)(mode_t))changed
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _path = [path copy];
        _identity = [identity copy];
        _original = _mode = mode & 0777;
        _folder = folder;
        _changed = [changed copy];
        self.title = WQLocalized(@"Permissions");
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalized(@"Save") style:wq_primary_button_style()
                                                                             target:self action:@selector(save)];
    [self refresh];
}

- (void)refresh
{
    self.navigationItem.rightBarButtonItem.enabled = _mode != _original;
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 4; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return section == 0 ? 1 : 3; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    switch (section) {
        case 1: return WQLocalized(@"Owner");
        case 2: return WQLocalized(@"Group");
        case 3: return WQLocalized(@"Everyone");
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return section == 3 ? WQLocalized(@"Execute lets a folder be opened. Only an item's owner can change its permissions.") : nil;
}

// The bit for row (read, write, execute) of section (owner, group, everyone).
static mode_t wq_permission_bit(NSInteger section, NSInteger row)
{
    return (mode_t)(1u << (3 * (3 - section) + (2 - row)));
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *c = [UIListContentConfiguration valueCellConfiguration];
    if (indexPath.section == 0) {
        c.text = WQVerbatim(wq_info_mode_text((_folder ? S_IFDIR : S_IFREG) | _mode));
        c.textProperties.font = [UIFont monospacedSystemFontOfSize:17 weight:UIFontWeightRegular];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        NSArray<NSString *> *names = @[WQLocalized(@"Read"), WQLocalized(@"Write"), WQLocalized(@"Execute")];
        c.text = names[(NSUInteger)indexPath.row];
        mode_t bit = wq_permission_bit(indexPath.section, indexPath.row);
        UISwitch *toggle = [UISwitch new];
        toggle.on = (_mode & bit) != 0;
        __weak typeof(self) weakSelf = self;
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (((UISwitch *)action.sender).isOn) strongSelf->_mode |= bit;
            else strongSelf->_mode &= (mode_t)~bit;
            [strongSelf refresh];
        }] forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    cell.contentConfiguration = c;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 0) return;
    UIAlertController *alert = wq_alert_controller(@"Permissions",
        @"Enter three octal digits, like 644 or 755.", UIAlertControllerStyleAlert);
    NSString *current = [NSString stringWithFormat:@"%03o", (unsigned)_mode];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = current;
        field.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:wq_alert_action(@"OK", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        typeof(self) strongSelf = weakSelf;
        NSString *text = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!strongSelf) return;
        NSCharacterSet *octal = [[NSCharacterSet characterSetWithCharactersInString:@"01234567"] invertedSet];
        if (text.length != 3 || [text rangeOfCharacterFromSet:octal].location != NSNotFound) {
            wq_alert(strongSelf, @"Not changed", @"Enter three octal digits, like 644 or 755.");
            return;
        }
        strongSelf->_mode = (mode_t)strtoul(text.UTF8String, NULL, 8) & 0777;
        [strongSelf refresh];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)save
{
    // The owner keeps what it needs to use the item: read and write, and for a
    // folder execute (to open it). Taking one away is confirmed first.
    mode_t needed = S_IRUSR | S_IWUSR | (_folder ? S_IXUSR : 0);
    if ((_original & needed & ~_mode) != 0) {
        UIAlertController *alert = wq_alert_controller(@"Permissions",
            @"Without read and write for the owner (and execute, for a folder), the app this belongs to and WQ Files may no longer be able to use it. Change anyway?",
            UIAlertControllerStyleAlert);
        [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
        __weak typeof(self) weakSelf = self;
        [alert addAction:wq_alert_action(@"Change Anyway", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
            [weakSelf apply];
        })];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self apply];
}

- (void)apply
{
    NSString *path = _path;
    NSDictionary *identity = _identity;
    mode_t mode = _mode;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error = nil;
        BOOL ok = wq_chmod_expecting(path, mode, identity, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (!ok) {
                [strongSelf refresh];
                wq_alert(strongSelf, @"Not changed", error);
                return;
            }
            strongSelf->_original = mode;
            if (strongSelf->_changed) strongSelf->_changed(mode);
            [strongSelf.navigationController popViewControllerAnimated:YES];
        });
    });
}

@end

@interface WQFolderSearchViewController : UITableViewController
// `query` nil: the largest files under `path` instead of matching names.
- (instancetype)initWithPath:(NSString *)path query:(nullable NSString *)query readOnly:(BOOL)readOnly;
@end

@implementation WQFolderSearchViewController {
    NSString *_root, *_query, *_status;
    BOOL _readOnly;
    NSArray<WQItem *> *_matches;
    WQScanCancellation *_cancellation;
}

- (instancetype)initWithPath:(NSString *)path query:(NSString *)query readOnly:(BOOL)readOnly
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _root = [path copy];
        _query = [query copy];
        _readOnly = readOnly;
        self.title = query ?: WQLocalized(@"Largest Files");
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    _status = WQLocalized(@"Searching…");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalized(@"Stop")
        style:UIBarButtonItemStylePlain target:self action:@selector(stopSearch)];
    WQScanCancellation *cancellation = [WQScanCancellation new];
    _cancellation = cancellation;
    NSString *root = _root, *query = _query;
    __weak typeof(self) weakSelf = self;
    // Its own queue: a long walk must not hold up file loads and saves on wq_io.
    static dispatch_queue_t searchQueue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ searchQueue = dispatch_queue_create("wqfiles.folder-search", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(searchQueue, ^{
        CFAbsoluteTime lastProgress = 0;
        NSMutableArray<NSString *> *pending = [NSMutableArray arrayWithObject:root];
        NSMutableArray<WQItem *> *matches = [NSMutableArray new];
        NSUInteger visited = 0;
        BOOL unreadable = NO, limited = NO;
        // Largest files: every regular file is a candidate; the top 100 are kept.
        BOOL largest = query == nil;
        const NSUInteger entryLimit = largest ? 300000 : 100000, matchLimit = largest ? NSUIntegerMax : 1000, largestShown = 100;
        while (pending.count && !cancellation.isCancelled && !limited) {
            @autoreleasepool {
                NSString *folder = pending.lastObject;
                [pending removeLastObject];
                struct stat parent;
                if (!wq_stat(folder, &parent) || !S_ISDIR(parent.st_mode)) {
                    unreadable = YES;
                    continue;
                }
                NSArray<NSString *> *names = wq_list(folder, NULL);
                if (!names) unreadable = YES;
                for (NSString *name in names) {
                    if (cancellation.isCancelled) break;
                    if (visited++ >= entryLimit || matches.count >= matchLimit) { limited = YES; break; }
                    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
                    if (now - lastProgress > 0.3) {
                        lastProgress = now;
                        NSString *text = largest
                            ? WQLocalizedFormat(@"Measuring… %lu items checked", (unsigned long)visited)
                            : WQLocalizedFormat(@"Searching… %lu items checked, %lu found",
                                                (unsigned long)visited, (unsigned long)matches.count);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            WQFolderSearchViewController *screen = weakSelf;
                            if (!screen || !screen->_cancellation) return;
                            screen->_status = text;
                            [screen.tableView reloadData];
                        });
                    }
                    @autoreleasepool {
                        NSString *path = [folder stringByAppendingPathComponent:name];
                        struct stat st;
                        if (!wq_stat(path, &st)) { unreadable = YES; continue; }
                        if (S_ISDIR(st.st_mode)) [pending addObject:path];
                        if (largest ? !S_ISREG(st.st_mode)
                                    : (!(S_ISDIR(st.st_mode) || S_ISREG(st.st_mode)) || ![name localizedStandardContainsString:query])) continue;
                        WQItem *item = [WQItem new];
                        item.path = path;
                        item.name = name;
                        item.isDir = S_ISDIR(st.st_mode);
                        item.isRegular = S_ISREG(st.st_mode);
                        item.size = (unsigned long long)st.st_size;
                        item.identity = wq_identity_for_stat(&st);
                        [matches addObject:item];
                        // Keep memory bounded: trim to the largest few now and then.
                        if (largest && matches.count >= largestShown * 20) {
                            [matches sortUsingComparator:^NSComparisonResult(WQItem *a, WQItem *b) {
                                return a.size == b.size ? NSOrderedSame : (a.size > b.size ? NSOrderedAscending : NSOrderedDescending);
                            }];
                            [matches removeObjectsInRange:NSMakeRange(largestShown, matches.count - largestShown)];
                        }
                    }
                }
            }
        }
        [matches sortUsingComparator:^NSComparisonResult(WQItem *a, WQItem *b) {
            if (largest && a.size != b.size) return a.size > b.size ? NSOrderedAscending : NSOrderedDescending;
            NSComparisonResult order = [a.name localizedStandardCompare:b.name];
            return order == NSOrderedSame ? [a.path localizedStandardCompare:b.path] : order;
        }];
        if (largest && matches.count > largestShown) [matches removeObjectsInRange:NSMakeRange(largestShown, matches.count - largestShown)];
        dispatch_async(dispatch_get_main_queue(), ^{
            WQFolderSearchViewController *screen = weakSelf;
            if (!screen) return;
            screen->_cancellation = nil;
            screen->_matches = matches;
            screen.navigationItem.rightBarButtonItem = nil;
            if (cancellation.isCancelled) screen->_status = WQLocalized(@"Search stopped. Results may be incomplete.");
            else if (limited) screen->_status = largest ? WQLocalized(@"Item limit reached: only part of the folder was measured. Try a smaller folder.")
                                                        : WQLocalized(@"Search limit reached. Try a smaller folder or a more specific name.");
            else if (unreadable) screen->_status = WQLocalized(@"Some items could not be searched.");
            else if (largest) screen->_status = matches.count ? WQLocalizedFormat(@"The %lu largest of %lu items checked.", (unsigned long)matches.count, (unsigned long)visited)
                                                              : WQLocalized(@"No files.");
            else screen->_status = matches.count ? nil : WQLocalized(@"No matching names.");
            [screen.tableView reloadData];
        });
    });
}

- (void)stopSearch
{
    [_cancellation cancel];
    self.navigationItem.rightBarButtonItem.enabled = NO;
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    if (self.isMovingFromParentViewController || !self.navigationController)
        [_cancellation cancel];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)_matches.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return _status;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQItem *item = _matches[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"match"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"match"];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.text = item.name;
    NSUInteger prefix = [_root hasSuffix:@"/"] ? _root.length : _root.length + 1;
    NSString *relative = item.path.length > prefix ? [item.path substringFromIndex:prefix] : item.path;
    content.secondaryText = _query ? relative
        : [NSString stringWithFormat:@"%@ · %@", wq_size_text(item.size), relative.stringByDeletingLastPathComponent.length ? relative.stringByDeletingLastPathComponent : @"."];
    content.secondaryTextProperties.numberOfLines = 2;
    content.image = [UIImage systemImageNamed:item.isDir ? @"folder" : @"doc"];
    cell.contentConfiguration = content;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    WQItem *item = _matches[(NSUInteger)indexPath.row];
    dispatch_async(wq_io(), ^{
        BOOL current = [item.identity isEqualToDictionary:wq_item_identity(item.path)];
        dispatch_async(dispatch_get_main_queue(), ^{
            UINavigationController *nav = self.navigationController;
            if (nav.topViewController != self) return;
            if (!current) { wq_alert(self, @"Not found", WQVerbatim(item.path)); return; }
            if (item.isDir) {
                WQDirViewController *folder = [[WQDirViewController alloc] initWithPath:item.path title:item.name];
                folder.readOnly = self->_readOnly;
                [nav pushViewController:folder animated:YES];
            } else {
                wq_open_file(nav, item.path, self->_readOnly, WQOpenAuto);
            }
        });
    });
}

@end

#pragma mark - Custom inspectors (#45)

// Shows what a user-installed inspector script returns for one file: its
// sections as a table, console.log lines at the end. Tap a row to copy its
// value; Share sends everything as text.
@interface WQInspectorViewController : UITableViewController
- (instancetype)initWithPath:(NSString *)path inspector:(WQInspector *)inspector;
@end

@implementation WQInspectorViewController {
    NSString *_path;
    WQInspector *_inspector;
    WQInspectorResult *_result;
    NSArray<NSString *> *_log;
    NSString *_status;       // running / error text
    BOOL _failed;
}

- (instancetype)initWithPath:(NSString *)path inspector:(WQInspector *)inspector
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _path = [path copy];
        _inspector = inspector;
        self.title = WQVerbatim(inspector.name);
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                                                           target:self action:@selector(share:)];
    self.navigationItem.rightBarButtonItem.enabled = NO;
    [self run];
}

- (void)run
{
    _status = WQLocalized(@"Running the inspector…");
    _failed = NO;
    [self.tableView reloadData];
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("wq.inspector", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0)); });
    NSString *path = _path;
    WQInspector *inspector = _inspector;
    __weak typeof(self) weakSelf = self;
    dispatch_async(queue, ^{
        if (!weakSelf) return;   // left before it started
        NSString *error = nil;
        struct stat st = {0};
        BOOL found = wq_stat(path, &st);
        NSData *bytes = found ? wq_read(path, WQInspectorMaxInputBytes + 1, &error) : nil;
        BOOL truncated = bytes.length > WQInspectorMaxInputBytes;
        if (truncated) bytes = [bytes subdataWithRange:NSMakeRange(0, WQInspectorMaxInputBytes)];
        NSArray *log = nil;
        WQInspectorResult *result = bytes
            ? wq_inspector_run(inspector, bytes, truncated, path.lastPathComponent, (unsigned long long)st.st_size, 2.0, &log, &error) : nil;
        if (!bytes && !error) error = WQLocalized(@"The file can't be read.");
        wq_log(@"inspector %@ on %@: %@", inspector.name, path.lastPathComponent, result ? @"OK" : error);
        dispatch_async(dispatch_get_main_queue(), ^{
            WQInspectorViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf->_result = result;
            strongSelf->_log = log;
            strongSelf->_failed = result == nil;
            strongSelf->_status = result ? (result.capped ? WQLocalized(@"The result was shortened to the inspector limits.") : nil) : error;
            if (result.title.length) strongSelf.title = WQVerbatim(result.title);
            strongSelf.navigationItem.rightBarButtonItem.enabled = result != nil;
            [strongSelf.tableView reloadData];
        });
    });
}

// Sections: [status] + result sections + [log].
- (BOOL)hasStatus { return _status.length > 0; }
- (NSInteger)resultOffset { return self.hasStatus ? 1 : 0; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return self.resultOffset + (NSInteger)_result.sections.count + (_log.count ? 1 : 0);
}

- (WQInspectorSection *)sectionAt:(NSInteger)section
{
    NSInteger i = section - self.resultOffset;
    return i >= 0 && i < (NSInteger)_result.sections.count ? _result.sections[(NSUInteger)i] : nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (self.hasStatus && section == 0) return 1;
    WQInspectorSection *s = [self sectionAt:section];
    if (!s) return (NSInteger)_log.count;
    return (NSInteger)s.rows.count + (s.text.length ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (self.hasStatus && section == 0) return nil;
    WQInspectorSection *s = [self sectionAt:section];
    return s ? s.title : WQLocalizedNullable(@"Log");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section != [self numberOfSectionsInTableView:tableView] - 1 || _failed) return nil;
    return WQLocalizedFormat(@"From the inspector in %@. Tap a value to copy it.", _inspector.folder.lastPathComponent);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"i"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"i"];
    UIListContentConfiguration *c = UIListContentConfiguration.subtitleCellConfiguration;
    c.textProperties.numberOfLines = 0;
    c.secondaryTextProperties.numberOfLines = 0;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (self.hasStatus && indexPath.section == 0) {
        c.text = _status;
        c.textProperties.color = _failed ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
        c.secondaryText = _failed ? WQLocalized(@"Fix the inspector's script, then tap to run it again.") : nil;
        cell.contentConfiguration = c;
        cell.selectionStyle = _failed ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        return cell;
    }
    WQInspectorSection *s = [self sectionAt:indexPath.section];
    UIFont *mono = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    if (!s) {
        c.text = WQVerbatim(_log[(NSUInteger)indexPath.row]);
        c.textProperties.font = mono;
    } else if ((NSUInteger)indexPath.row < s.rows.count) {
        WQInspectorRow *row = s.rows[(NSUInteger)indexPath.row];
        // Short pairs side by side; otherwise the label above the value.
        UIListContentConfiguration *v = UIListContentConfiguration.valueCellConfiguration;
        if (row.value.length <= 40 && row.label.length <= 30) {
            v.text = row.label.length ? WQVerbatim(row.label) : @" ";
            v.secondaryText = WQVerbatim(row.value);
            v.secondaryTextProperties.numberOfLines = 0;
            cell.contentConfiguration = v;
            return cell;
        }
        c.text = row.label.length ? WQVerbatim(row.label) : nil;
        c.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        c.textProperties.color = UIColor.secondaryLabelColor;
        c.secondaryText = WQVerbatim(row.value);
        c.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        c.secondaryTextProperties.color = UIColor.labelColor;
    } else {
        c.text = WQVerbatim(s.text);
        c.textProperties.font = mono;
    }
    cell.contentConfiguration = c;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.hasStatus && indexPath.section == 0) { if (_failed) [self run]; return; }
    WQInspectorSection *s = [self sectionAt:indexPath.section];
    NSString *copy = !s ? _log[(NSUInteger)indexPath.row]
        : (NSUInteger)indexPath.row < s.rows.count ? s.rows[(NSUInteger)indexPath.row].value : s.text;
    UIPasteboard.generalPasteboard.string = copy;
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];
}

- (void)share:(UIBarButtonItem *)sender
{
    if (!_result) return;
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[_result.plainText] applicationActivities:nil];
    share.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:share animated:YES completion:nil];
}

@end

// Touch and hold → Add to / Remove from Cache Cleaner.
static void wq_toggle_cache_cleaner_target(UIViewController *host, NSString *path, BOOL isDir)
{
    NSString *container = nil;
    NSString *relative = WQCacheCustomRelativeForPath(path, &container);
    if (!relative) return;
    NSDictionary *existing = wq_cache_custom_target_for_path(path);
    if (existing) {
        wq_cache_custom_target_remove(existing[@"bundle"], relative);
        wq_alert(host, @"Removed from Cache Cleaner", WQVerbatim(WQLocalizedFormat(@"%@ is no longer offered in the Cache Cleaner. Nothing was deleted.", WQVerbatim(path.lastPathComponent))));
        return;
    }
    __weak UIViewController *weakHost = host;
    dispatch_async(wq_io(), ^{
        NSString *bundle = wq_container_label(container);
        NSString *app = bundle ? (wq_display_name(bundle) ?: bundle) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *h = weakHost;
            if (!h) return;
            if (!bundle.length) {
                wq_alert(h, @"Not Added", @"The app this folder belongs to can't be identified, so it can't be added.");
                return;
            }
            NSString *what = isDir
                ? WQLocalizedFormat(@"The Cache Cleaner will offer to empty “%@” of %@ (the folder itself stays).", WQVerbatim(path.lastPathComponent), WQVerbatim(app))
                : WQLocalizedFormat(@"The Cache Cleaner will offer to delete “%@” of %@.", WQVerbatim(path.lastPathComponent), WQVerbatim(app));
            UIAlertController *alert = wq_alert_controller(@"Add to Cache Cleaner?",
                WQVerbatim([what stringByAppendingFormat:@"\n\n%@", WQLocalized(@"Always Select: it's selected after every scan and by Select All, like caches. Select by Hand: you pick it each time. You can change this later by touching and holding it in the Cache Cleaner.\n\nOnly add what the app can do without: anything it keeps there (drafts, downloads, logins) is gone once cleaned.")]),
                UIAlertControllerStyleAlert);
            [alert addAction:wq_alert_action(@"Always Select", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
                wq_cache_custom_target_add(bundle, app, container, relative, !isDir, YES);
            })];
            [alert addAction:wq_alert_action(@"Select by Hand", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
                wq_cache_custom_target_add(bundle, app, container, relative, !isDir, NO);
            })];
            [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
            [h presentViewController:alert animated:YES completion:nil];
        });
    });
}

// Settings → Inspectors: the folder they're installed in.
static void wq_open_inspectors_folder(UINavigationController *nav)
{
    [nav pushViewController:[[WQDirViewController alloc] initWithPath:wq_inspectors_folder() title:WQLocalized(@"Inspectors")] animated:YES];
}

static NSString *wq_inspectors_summary(void)
{
    NSUInteger n = wq_inspectors_in(wq_inspectors_folder(), NULL).count;
    return n ? [NSNumberFormatter localizedStringFromNumber:@(n) numberStyle:NSNumberFormatterDecimalStyle] : WQLocalized(@"None");
}

// A .zip opened with WQ Files (share sheet, Files app): installed as an
// inspector when it holds one, otherwise explained.
static void wq_install_inspector_url(UIViewController *host, NSURL *url)
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *temp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".zip"]];
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSError *copyError = nil;
        BOOL copied = [NSFileManager.defaultManager copyItemAtURL:url toURL:[NSURL fileURLWithPath:temp] error:&copyError];
        if (scoped) [url stopAccessingSecurityScopedResource];
        NSString *error = copied ? nil : copyError.localizedDescription;
        BOOL replaced = NO;
        WQInspector *inspector = copied ? wq_inspector_install_zip(temp, wq_inspectors_folder(), &replaced, &error) : nil;
        [NSFileManager.defaultManager removeItemAtPath:temp error:nil];
        wq_log(@"inspectors: install %@: %@", url.lastPathComponent, inspector ? inspector.folder.lastPathComponent : error);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!host) return;
            if (inspector)
                wq_alert(host, replaced ? @"Inspector Updated" : @"Inspector Installed",
                         WQVerbatim(WQLocalizedFormat(@"“%@” is ready. Long-press a file and choose Open As → Custom Inspector… to use it.", inspector.name)));
            else
                wq_alert(host, @"Not an Inspector", WQVerbatim(error ?: @"?"));
        });
    });
}

// Open As → Custom Inspector…: the installed inspectors for this file; one
// match opens directly, several (or none matching) ask which to use.
static void wq_open_custom_inspector(UIViewController *host, NSString *path, UIView *source)
{
    NSString *folder = wq_inspectors_folder();
    NSArray<NSString *> *problems = nil;
    NSArray<WQInspector *> *all = wq_inspectors_in(folder, &problems);
    for (NSString *p in problems) wq_log(@"inspectors: skipped %@", p);
    UINavigationController *nav = host.navigationController;
    void (^open)(WQInspector *) = ^(WQInspector *inspector) {
        [nav pushViewController:[[WQInspectorViewController alloc] initWithPath:path inspector:inspector] animated:YES];
    };
    if (!all.count) {
        NSString *message = WQLocalized(@"Custom inspectors are small JavaScript programs that show a file's contents your way. Put one folder per inspector (manifest.json and inspect.js) into WQ Files' Inspectors folder, also reachable in the Files app. The README on GitHub describes the format.");
        if (problems.count) message = [message stringByAppendingFormat:@"\n\n%@", [problems componentsJoinedByString:@"\n"]];
        UIAlertController *alert = wq_alert_controller(@"No Custom Inspectors", message, UIAlertControllerStyleAlert);
        [alert addAction:wq_alert_action(@"Open Inspectors Folder", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
            [nav pushViewController:[[WQDirViewController alloc] initWithPath:folder title:WQLocalized(@"Inspectors")] animated:YES];
        })];
        [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
        [host presentViewController:alert animated:YES completion:nil];
        return;
    }
    NSArray<WQInspector *> *matching = [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(WQInspector *i, NSDictionary *__unused b) {
        return [i matchesFileName:path.lastPathComponent];
    }]];
    if (matching.count == 1) { open(matching.firstObject); return; }
    NSArray<WQInspector *> *offer = matching.count ? matching : all;
    NSString *message = matching.count ? nil
        : WQLocalizedFormat(@"No inspector is set up for .%@ files. Use one anyway?", path.pathExtension.length ? path.pathExtension : @"?");
    UIAlertController *sheet = wq_alert_controller(@"Custom Inspector", message, UIAlertControllerStyleActionSheet);
    for (WQInspector *inspector in offer)
        [sheet addAction:wq_alert_action(WQVerbatim(inspector.name), UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) { open(inspector); })];
    [sheet addAction:wq_alert_action(@"Open Inspectors Folder", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        [nav pushViewController:[[WQDirViewController alloc] initWithPath:folder title:WQLocalized(@"Inspectors")] animated:YES];
    })];
    [sheet addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    sheet.popoverPresentationController.sourceView = source ?: host.view;
    sheet.popoverPresentationController.sourceRect = (source ?: host.view).bounds;
    [host presentViewController:sheet animated:YES completion:nil];
}

@interface WQDirViewController ()
- (BOOL)wq_wantsToolbar;
@end

@implementation WQDirViewController {
    NSString *_path;
    NSArray<WQItem *> *_all;     // everything in the folder
    NSArray<WQItem *> *_sortedAll;   // _all in display order; nil when the order has to be worked out again
    NSInteger _sortedBy;             // the sort settings _sortedAll was made with
    BOOL _countingForDelete;     // a folder is being counted for the Delete question
    // Per listing, not per tap, cell or keystroke: both read the disk.
    NSArray<NSString *> *_backupUnitPaths;   // deletable backup units among _items
    NSArray<WQItem *> *_backupUnitsFor;      // the _items they were computed for
    NSSet<NSString *> *_backedUpIDs;         // apps with a backup (Backed Up filter); nil = not read yet
    BOOL _allEnumerated;         // _all came from container enumeration (the folder itself can't be listed)
    BOOL _recordedRecent;        // added to Recent when it first appeared
    NSArray<WQItem *> *_items;   // what the search lets through (shown)
    NSString *_query;
    UILabel *_pathLabel;
    UIView *_headerBox;
    NSString *_scanStatus;
    float _scanFraction;          // progress bar under _scanStatus; negative hides it
    UIProgressView *_scanBar;
    CGFloat _headerWidth;
    NSString *_error;
    BOOL _labels;
    BOOL _backupManager;
    BOOL _backupStorage;
    BOOL _selectingBackups;
    NSMutableSet<NSString *> *_selectedBackups;
    UIBarButtonItem *_selectItem;
    UIBarButtonItem *_menuItem;
    UIBarButtonItem *_doneItem;
    UIBarButtonItem *_deleteItem;
    UIBarButtonItem *_allItem;
    NSString *_baseTitle;
    WQScanCancellation *_scanCancellation;
    NSUInteger _scanGeneration;
    BOOL _scanInFlight;
    BOOL _scanNeedsRefresh;
    NSTimeInterval _lastReloadFinished;
    NSArray<NSString *> *_indexTitles;          // sidebar letters, when sorted by name
    NSDictionary<NSString *, NSNumber *> *_indexRows;   // letter -> first row
    BOOL _selectingFiles;
    BOOL _importingFolder;
    NSMutableOrderedSet<NSString *> *_selectedFiles;
    UIBarButtonItem *_fileSelectItem;
    UIBarButtonItem *_fileDoneItem;
    UIBarButtonItem *_fileAllItem;
    WQScanCancellation *_sizeCancellation;   // Show Folder Sizes
    WQVisibleFolders *_visibleFolders;
    BOOL _reloadKeepsSizes;                  // opening or returning: cached sizes stay
}

- (instancetype)initWithPath:(NSString *)path title:(NSString *)title
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _path = [path copy];
        self.title = title ?: (path.lastPathComponent.length ? path.lastPathComponent : @"/");
        _baseTitle = self.title;
        _selectedBackups = [NSMutableSet new];
        _selectedFiles = [NSMutableOrderedSet new];
        // The tab bar stays hidden while browsing (the selection toolbar needs the room).
        // Not on iPad: its tab bar sits at the top, and hiding it there leaves the
        // navigation bar on the previous screen (no back button, wrong title).
        self.hidesBottomBarWhenPushed = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone;
        // Container parents: show bundle/group identifiers instead of UUIDs.
        NSString *parent = path.lastPathComponent;
        _labels = [@[@"Application", @"AppGroup", @"PluginKitPlugin", @"InternalDaemon", @"System"] containsObject:parent];
        NSString *appBackups = wq_app_backup_root();
        NSString *fileBackups = wq_backup_root();
        _backupManager = appBackups.length &&
            ([_path isEqualToString:appBackups] || [_path hasPrefix:[appBackups stringByAppendingString:@"/"]]);
        _backupStorage = _backupManager ||
            (fileBackups.length && ([_path isEqualToString:fileBackups] || [_path hasPrefix:[fileBackups stringByAppendingString:@"/"]]));
    }
    return self;
}

- (void)storeIconsChanged:(NSNotification *)note { (void)note; wq_reload_visible_rows(self.tableView); }

- (void)viewDidLoad
{
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(storeIconsChanged:) name:WQStoreIconsChangedNotification object:nil];
    if (wq_prism_enabled()) {
        wq_prism_install_background(self);
        self.tableView.backgroundColor = [UIColor clearColor];
    }
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(userRefresh) forControlEvents:UIControlEventValueChanged];
    __weak typeof(self) weakSelf = self;
    NSString *path = _path;
    NSMutableArray<UIMenuElement *> *menuItems = [NSMutableArray new];
    if (!self.readOnly && !_backupStorage) {
        [menuItems addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"New Folder") image:[UIImage systemImageNamed:@"folder.badge.plus"] identifier:nil
                          handler:^(UIAction *__unused a) { [weakSelf promptNewFolder]; }]];
        [menuItems addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Import Files") image:[UIImage systemImageNamed:@"square.and.arrow.down"] identifier:nil
                          handler:^(UIAction *__unused a) { [weakSelf importFile]; }]];
        [menuItems addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Import Folder") image:[UIImage systemImageNamed:@"folder.badge.plus"] identifier:nil
                          handler:^(UIAction *__unused a) { [weakSelf importFolder]; }]];
    }
    [menuItems addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Copy Path") image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil
                          handler:^(UIAction *__unused a) { UIPasteboard.generalPasteboard.string = path; }]];
    [menuItems addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Share on Wi-Fi…") image:[UIImage systemImageNamed:@"wifi"] identifier:nil
                          handler:^(UIAction *__unused a) { [weakSelf shareOnWiFi]; }]];
    [menuItems addObject:[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        WQDirViewController *folder = weakSelf;
        if (!folder) { completion(@[]); return; }
        NSString *favoritePath = WQCanonicalVarPath(path);
        BOOL saved = wq_favorite_index(wq_favorites(), favoritePath) != NSNotFound;
        UIAction *favorite = [UIAction actionWithTitle:WQLocalized(saved ? @"Remove from Favorites" : @"Add to Favorites")
                                                image:[UIImage systemImageNamed:saved ? @"star.slash" : @"star"] identifier:nil
                                              handler:^(UIAction *__unused action) {
            WQDirViewController *current = weakSelf;
            if (current) wq_set_favorite(favoritePath, current->_baseTitle, current.readOnly, !saved);
        }];
        completion(@[favorite]);
    }]];
    if (!_labels) {
        [menuItems addObject:[UIAction actionWithTitle:WQLocalized(@"Search Inside Folders…") image:[UIImage systemImageNamed:@"magnifyingglass"]
                                          identifier:nil handler:^(UIAction *__unused action) { [weakSelf promptFolderSearch]; }]];
        [menuItems addObject:[UIAction actionWithTitle:WQLocalized(@"Largest Files") image:[UIImage systemImageNamed:@"chart.bar.doc.horizontal"]
                                          identifier:nil handler:^(UIAction *__unused action) {
            WQDirViewController *folder = weakSelf;
            if (!folder) return;
            WQFolderSearchViewController *largest = [[WQFolderSearchViewController alloc] initWithPath:folder->_path query:nil
                readOnly:folder.readOnly || folder->_backupStorage];
            [folder.navigationController pushViewController:largest animated:YES];
        }]];
    }
    // Built when the menu opens, so the checkmarks show the current order.
    [menuItems addObject:[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        WQSortKey current = wq_sort_key();
        BOOL ascending = wq_sort_ascending();
        NSMutableArray *sortActions = [NSMutableArray new];
        NSArray *titles = @[@"Name", @"Date Modified", @"Date Created", @"Size"];
        for (NSInteger key = WQSortName; key <= WQSortSize; key++) {
            UIAction *action = [UIAction actionWithTitle:WQLocalizedNullable(titles[(NSUInteger)key]) image:nil identifier:nil handler:^(UIAction *__unused a) {
                wq_choose_sort((WQSortKey)key);
                [weakSelf resortAfterChange];
            }];
            if (key == current) {
                action.state = UIMenuElementStateOn;
                action.subtitle = wq_sort_direction_text((WQSortKey)key, ascending);
            }
            [sortActions addObject:action];
        }
        UIAction *folders = [UIAction actionWithTitle:WQLocalizedNullable(@"Folders on Top") image:nil identifier:nil handler:^(UIAction *__unused a) {
            [NSUserDefaults.standardUserDefaults setBool:!wq_folders_first() forKey:kWQFoldersFirstPref];
            [weakSelf resortAfterChange];
        }];
        folders.state = wq_folders_first() ? UIMenuElementStateOn : UIMenuElementStateOff;
        UIMenu *order = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[folders]];
        UIMenu *sort = [UIMenu menuWithTitle:WQLocalizedNullable(@"Sort By") image:[UIImage systemImageNamed:@"arrow.up.arrow.down"] identifier:nil options:0
                                    children:[sortActions arrayByAddingObject:order]];
        sort.subtitle = WQLocalizedFormat(@"%@, %@", WQLocalizedNullable(titles[(NSUInteger)current]), wq_sort_direction_text(current, ascending));
        WQDirViewController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_labels) { completion(@[sort]); return; }
        // Container lists filter like Apps (issue #44).
        NSInteger shown = strongSelf.containerFilter;
        NSArray *filterTitles = @[@"All", @"Apple", @"Other", @"Backed Up"];
        NSMutableArray *filters = [NSMutableArray new];
        for (NSInteger i = 0; i < (NSInteger)filterTitles.count; i++) {
            if (i == 3 && !strongSelf.offersBackedUpFilter) continue;
            UIAction *f = [UIAction actionWithTitle:WQLocalizedNullable(filterTitles[(NSUInteger)i]) image:nil identifier:nil handler:^(UIAction *__unused a) {
                [NSUserDefaults.standardUserDefaults setInteger:i forKey:kWQContainerFilterPref];
                [weakSelf resortAfterChange];
            }];
            f.state = i == shown ? UIMenuElementStateOn : UIMenuElementStateOff;
            [filters addObject:f];
        }
        UIMenu *show = [UIMenu menuWithTitle:WQLocalizedNullable(@"Show") image:[UIImage systemImageNamed:@"line.3.horizontal.decrease.circle"]
                                  identifier:nil options:0 children:filters];
        show.subtitle = WQLocalizedNullable(filterTitles[(NSUInteger)shown]);
        completion(@[sort, show]);
    }]];
    _menuItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
                                                 menu:[UIMenu menuWithChildren:menuItems]];
    if (_backupStorage) {
        _selectItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Select") style:UIBarButtonItemStylePlain
                                                       target:self action:@selector(enterBackupSelection)];
        _selectItem.enabled = NO;
    } else if ([self canEditHere]) {
        _fileSelectItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Select") style:UIBarButtonItemStylePlain
                                                           target:self action:@selector(enterFileSelection)];
    }
    [self restoreRightItems];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateToolbar)
                                               name:kWQMoveChanged object:nil];
    [self updateToolbar];
    [self updateHeader];
    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
    search.searchBar.placeholder = _labels ? WQLocalized(@"Search names and bundle IDs") : WQLocalized(@"Search this folder");
    search.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    search.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.navigationItem.searchController = search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    _reloadKeepsSizes = YES;
    [self reload];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    // Folder sizes stopped while another screen was in front: carry on
    // (sizes already measured come from the cache).
    if (!_scanInFlight && _all && (!_sizeCancellation || _sizeCancellation.isCancelled))
        [self measureFolderSizesOf:_all generation:_scanGeneration];
    // Recent: once per screen, so going back up doesn't reorder the list.
    if (!_recordedRecent) {
        _recordedRecent = YES;
        wq_add_recent(_path, _baseTitle, YES, self.readOnly);
    }
    // The folder in front is the one to reopen at the next launch.
    if (![NSUserDefaults.standardUserDefaults boolForKey:kWQReopenOffPref])
        [NSUserDefaults.standardUserDefaults setObject:@{ @"path": _path, @"title": _baseTitle ?: _path.lastPathComponent,
                                                           @"readOnly": @(self.readOnly) } forKey:kWQLastFolderPref];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self updateToolbar];
    if (_scanInFlight) return;
    NSTimeInterval age = NSDate.date.timeIntervalSinceReferenceDate - _lastReloadFinished;
    if (_scanNeedsRefresh || _lastReloadFinished <= 0 || age > 2.0) {
        _reloadKeepsSizes = YES;
        [self reload];
    }
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (_selectingBackups) [self exitBackupSelection];
    if (_selectingFiles) [self exitFileSelection];
    // Keep the scan, its progress and refresh state until it finishes. Leaving
    // this view is not a request to cancel; reload supersedes an older scan.
}

// With the search field active, this view presents the search controller
// (definesPresentationContext), and iOS refuses anything else presented from
// here: Rename, Delete, New Folder… and their messages did nothing during a
// search. Present them over the search instead.
- (void)presentViewController:(UIViewController *)controller animated:(BOOL)animated completion:(void (^)(void))completion
{
    UIViewController *presenter = wq_presentation_host(self);
    if (presenter != self && controller != presenter) {
        [presenter presentViewController:controller animated:animated completion:completion];
        return;
    }
    [super presentViewController:controller animated:animated completion:completion];
}

// Closes a progress window this view put up, and only that: dismissing from
// self would also close an active search it sits on.
static void wq_dismiss_hud(UIAlertController *hud, void (^finish)(void))
{
    UIViewController *presenter = hud.presentingViewController;
    if (presenter && presenter.presentedViewController == hud) [presenter dismissViewControllerAnimated:YES completion:finish];
    else finish();
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    if (!self.presentedViewController && self.navigationController.topViewController != self) {
        wq_share_cancel(self);
    }
    // Folder sizes share one queue: the folder in front measures, not this
    // one. Measured sizes are kept; the rest resume when it's back.
    [_sizeCancellation cancel];
}

// Wi-Fi sharing of this folder. Container roots (App Data and so on) can't be
// listed directly; the server gets the containers this screen found instead.
- (void)shareOnWiFi
{
    // Never list here: on a container root that goes through the sandbox
    // access path and can take long enough to freeze the screen.
    NSArray<WQWebEntry *> *entries = nil;
    if (_allEnumerated) {
        NSMutableArray<WQWebEntry *> *list = [NSMutableArray new];
        for (WQItem *item in _all) {
            WQWebEntry *entry = [WQWebEntry new];
            entry.path = item.path;
            entry.label = item.label;
            [list addObject:entry];
        }
        entries = list;
    }
    wq_present_wifi_sharing(self, _path, _baseTitle ?: _path.lastPathComponent, entries, !self.readOnly && !_backupStorage);
}

// Device strip, then the full path in normal-size text that wraps at the
// slashes (the navigation bar's prompt shrank it until unreadable). Tap to copy.
- (void)updateHeader
{
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    if (!_pathLabel) {
        _pathLabel = [UILabel new];
        _pathLabel.numberOfLines = 2;
        _pathLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _pathLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        _pathLabel.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
        _pathLabel.textAlignment = NSTextAlignmentLeft;   // paths read left to right in every language
        _pathLabel.textColor = UIColor.secondaryLabelColor;
        _pathLabel.userInteractionEnabled = YES;
        [_pathLabel addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(copyPath)]];
    }
    if (!_headerBox) {
        _headerBox = wq_device_header(width);
        [_headerBox addSubview:_pathLabel];
        self.tableView.tableHeaderView = _headerBox;
    }
    // Zero-width spaces after each slash let lines break between components.
    NSString *breakable = [_path stringByReplacingOccurrencesOfString:@"/" withString:@"/\u200B"];
    _pathLabel.text = _scanStatus ? [NSString stringWithFormat:@"%@\n%@", breakable, _scanStatus] : breakable;
    CGFloat side = 16, top = kWQDeviceStripHeight + 8;
    CGSize fit = [_pathLabel sizeThatFits:CGSizeMake(width - 2 * side, CGFLOAT_MAX)];
    CGFloat height = top + ceil(fit.height) + 10;
    // Loading progress, easier to follow than the small counter text.
    BOOL showBar = _scanStatus && _scanFraction >= 0;
    if (showBar && !_scanBar) {
        _scanBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        [_headerBox addSubview:_scanBar];
    }
    _scanBar.hidden = !showBar;
    if (showBar) {
        [_scanBar setProgress:MIN(1.0f, _scanFraction) animated:NO];
        _scanBar.frame = CGRectMake(side, height - 2, width - 2 * side, 4);
        height += 12;
    }
    CGFloat oldHeight = _headerBox.frame.size.height;
    _headerBox.frame = CGRectMake(0, 0, width, height);
    _pathLabel.frame = CGRectMake(side, top, width - 2 * side, ceil(fit.height));
    _headerWidth = width;
    if (fabs(height - oldHeight) > 0.5) self.tableView.tableHeaderView = _headerBox;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    if (fabs(self.tableView.bounds.size.width - _headerWidth) > 0.5) [self updateHeader];
}

- (void)promptFolderSearch
{
    UIAlertController *alert = wq_alert_controller(@"Search Inside Folders…", nil, UIAlertControllerStyleAlert);
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = WQLocalized(@"Name");
        field.text = self.navigationItem.searchController.searchBar.text;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.returnKeyType = UIReturnKeySearch;
    }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Search", UIAlertActionStyleDefault, ^(UIAlertAction *__unused action) {
        NSString *query = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!query.length) return;
        WQFolderSearchViewController *results = [[WQFolderSearchViewController alloc] initWithPath:self->_path
            query:query readOnly:self.readOnly || self->_backupStorage];
        [self.navigationController pushViewController:results animated:YES];
    })];
    alert.preferredAction = alert.actions.lastObject;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)copyPath
{
    UIPasteboard.generalPasteboard.string = _path;
    _scanStatus = WQLocalized(@"Path copied");
    _scanFraction = -1;
    [self updateHeader];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ([self->_scanStatus isEqualToString:WQLocalized(@"Path copied")]) { self->_scanStatus = nil; [self updateHeader]; }
    });
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
    NSString *q = [searchController.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    _query = q.length ? q : nil;
    [self applyFilter];
    [self.tableView reloadData];
}

// App name, bundle or group ID, or file name; case and accents ignored.
- (BOOL)offersBackedUpFilter { return [_path.lastPathComponent isEqualToString:@"Application"]; }

- (NSInteger)containerFilter
{
    if (!_labels) return 0;
    NSInteger filter = [NSUserDefaults.standardUserDefaults integerForKey:kWQContainerFilterPref];
    if (filter < 0 || filter > 3 || (filter == 3 && !self.offersBackedUpFilter)) return 0;
    return filter;
}

- (void)applyFilter
{
    // Sorted once per listing or sort change, then only filtered: filtering
    // keeps the order, so typing in the search field no longer sorts a
    // folder of tens of thousands of items on every keystroke.
    // The sort settings are shared by every folder screen: one that is still
    // open underneath has to notice a change made in another.
    NSInteger sortedBy = (NSInteger)wq_sort_key() * 4 + (wq_sort_ascending() ? 2 : 0) + (wq_folders_first() ? 1 : 0);
    if (!_sortedAll || sortedBy != _sortedBy) {
        _sortedAll = wq_sorted_items(_all ?: @[], wq_is_app_backup_folder(_path));
        _sortedBy = sortedBy;
    }
    NSArray<WQItem *> *shown = _sortedAll;
    NSInteger filter = self.containerFilter;
    if (filter) {
        NSSet *backedUp = _backedUpIDs;
        if (filter == 3 && !backedUp) {
            NSMutableSet *ids = [NSMutableSet new];
            NSString *root = wq_app_backup_root();
            for (NSString *bid in [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil]) {
                if ([bid hasPrefix:@"."]) continue;
                NSArray *units = [NSFileManager.defaultManager contentsOfDirectoryAtPath:[root stringByAppendingPathComponent:bid] error:nil];
                for (NSString *u in units) if (![u hasPrefix:@"."]) { [ids addObject:bid]; break; }
            }
            backedUp = _backedUpIDs = ids;
        }
        shown = [shown filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(WQItem *item, NSDictionary *__unused b) {
            NSString *identifier = item.bundleID ?: item.label ?: @"";
            if (filter == 1) return wq_id_is_apple(identifier);
            if (filter == 2) return !wq_id_is_apple(identifier);
            return [backedUp containsObject:identifier];
        }]];
    }
    if (_query) {
        NSStringCompareOptions opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
        NSString *q = _query;
        shown = [shown filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(WQItem *item, NSDictionary *__unused b) {
            for (NSString *field in @[item.label ?: @"", item.name ?: @"", item.bundleID ?: @""])
                if ([field rangeOfString:q options:opts].location != NSNotFound) return YES;
            return NO;
        }]];
    }
    _items = shown;
    // Alphabet sidebar: only for longer lists sorted by name.
    NSMutableArray *titles = [NSMutableArray new];
    NSMutableDictionary *rows = [NSMutableDictionary new];
    if (wq_sort_key() == WQSortName && _items.count >= 25) {
        // Folders on Top makes two alphabetical runs. One index over both
        // would list the letters out of order, so it covers the longer run.
        NSUInteger folders = 0;
        for (WQItem *item in _items) if (item.isDir) folders++;
        BOOL mixed = wq_folders_first() && folders && folders < _items.count;
        BOOL indexFolders = folders * 2 >= _items.count;
        [_items enumerateObjectsUsingBlock:^(WQItem *item, NSUInteger row, BOOL *__unused stop) {
            if (mixed && item.isDir != indexFolders) return;
            NSString *letter = wq_index_letter(item.label ?: item.name);
            if (!rows[letter]) { rows[letter] = @(row); [titles addObject:letter]; }
        }];
    }
    _indexTitles = titles.count > 1 ? titles : nil;
    _indexRows = rows;
    // A filled menu button shows that a Show filter hides some containers.
    _menuItem.image = [UIImage systemImageNamed:filter ? @"ellipsis.circle.fill" : @"ellipsis.circle"];
    [self updateEmptyState];
}

// An empty list says so instead of showing a blank screen: an empty folder,
// or a search or Show filter that matches nothing.
- (void)updateEmptyState
{
    NSString *symbol = nil, *title = nil, *detail = nil;
    BOOL search = NO;
    if (_all && !_error && !_items.count) {
        if (_all.count) {
            search = YES;
            if (!_query.length) {
                title = WQLocalized(@"No Matches");
                detail = WQLocalized(@"The Show filter hides everything in this list.");
            }
        } else if (!_scanInFlight) {
            symbol = @"folder";
            title = WQLocalized(@"Empty Folder");
            detail = WQLocalized(@"There are no files or folders in here.");
        }
    }
    if (@available(iOS 17.0, *)) {
        UIContentUnavailableConfiguration *config = search
            ? [UIContentUnavailableConfiguration searchConfiguration]
            : (title ? [UIContentUnavailableConfiguration emptyConfiguration] : nil);
        if (symbol.length) config.image = [UIImage systemImageNamed:symbol];
        // A search keeps the system's own "No Results" text unless there is one to show.
        if (title || !search) {
            config.text = title;
            config.secondaryText = detail;
        }
        self.contentUnavailableConfiguration = config;
    } else {
        // No system search configuration here: say it ourselves.
        if (search && !title) {
            symbol = @"magnifyingglass";
            title = WQLocalized(@"No Matches");
        }
        wq_set_table_empty_state(self.tableView, symbol, title, detail);
    }
}

- (NSArray<NSString *> *)sectionIndexTitlesForTableView:(UITableView *)tableView
{
    return _selectingBackups || _selectingFiles || _error ? nil : _indexTitles;
}

- (NSInteger)tableView:(UITableView *)tableView sectionForSectionIndexTitle:(NSString *)title atIndex:(NSInteger)index
{
    NSNumber *row = _indexRows[title];
    if (row && row.unsignedIntegerValue < _items.count)
        [tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:row.integerValue inSection:0]
                         atScrollPosition:UITableViewScrollPositionTop animated:NO];
    return -1;   // already scrolled to the row; the list has one section
}

- (void)resortAfterChange
{
    _sortedAll = nil;   // the order changed (sort setting, or folder sizes arrived)
    [self applyFilter];
    [self.tableView reloadData];
    [self.tableView reloadSectionIndexTitles];
}

#pragma mark Backup multi-selection

- (NSArray<NSString *> *)backupUnitPathsInItems
{
    if (_backupUnitPaths && _backupUnitsFor == _items) return _backupUnitPaths;
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (WQItem *item in _items)
        if (wq_backup_unit_deletable(item.path)) [paths addObject:item.path];
    _backupUnitPaths = paths;
    _backupUnitsFor = _items;
    return paths;
}

- (void)updateBackupSelectionAvailability
{
    if (!_selectItem) return;   // not a backup folder: no Select button, nothing to check
    _selectItem.enabled = !_selectingBackups && [self backupUnitPathsInItems].count > 0;
}

- (void)updateBackupSelectionBar
{
    _deleteItem.enabled = _selectedBackups.count > 0;
    _allItem.enabled = _selectedBackups.count < [self backupUnitPathsInItems].count;
}

- (void)enterBackupSelection
{
    if ([self backupUnitPathsInItems].count == 0) {
        wq_alert(self, @"Nothing to select", @"Only complete backup folders can be selected here.");
        return;
    }
    _selectingBackups = YES;
    [_selectedBackups removeAllObjects];
    if (!_doneItem) {
        _doneItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Done") style:wq_primary_button_style()
                                                       target:self action:@selector(exitBackupSelection)];
        _deleteItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Delete") style:UIBarButtonItemStylePlain
                                                       target:self action:@selector(deleteSelectedBackups)];
        _deleteItem.tintColor = UIColor.systemRedColor;
        _allItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.circle"]
                                                     style:UIBarButtonItemStylePlain
                                                    target:self action:@selector(selectAllBackups)];
        _allItem.accessibilityLabel = WQLocalizedNullable(@"Select All");
    }
    self.refreshControl.enabled = NO;
    self.tableView.allowsMultipleSelection = YES;
    self.title = WQLocalizedNullable(@"Select Backups");
    self.navigationItem.rightBarButtonItems = @[_allItem, _deleteItem, _doneItem];
    [self updateBackupSelectionBar];
    [self.tableView reloadData];
}

- (void)exitBackupSelection
{
    if (!_selectingBackups) return;
    _selectingBackups = NO;
    [_selectedBackups removeAllObjects];
    self.tableView.allowsMultipleSelection = NO;
    self.refreshControl.enabled = YES;
    self.title = _baseTitle;
    [self restoreRightItems];
    [self.tableView reloadData];
    [self updateBackupSelectionAvailability];
}

- (void)selectAllBackups
{
    NSArray<NSString *> *paths = [self backupUnitPathsInItems];
    [_selectedBackups addObjectsFromArray:paths];
    [self updateBackupSelectionBar];
    [self.tableView reloadData];
}

- (void)deleteSelectedBackups
{
    if (wq_refuse_if_deleting_off(self)) return;
    NSArray<NSString *> *paths = [_selectedBackups.allObjects sortedArrayUsingSelector:@selector(compare:)];
    if (paths.count == 0) return;
    NSString *message = WQLocalizedFormat(@"Selected: %lu. This permanently removes the selection and all its contents. It cannot be undone.",
                                          (unsigned long)paths.count);
    UIAlertController *alert = wq_alert_controller(@"Delete backups?", message, UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Delete", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
        [self exitBackupSelection];
        [self runIO:^BOOL(NSString **error) {
            NSString *first = nil;
            for (NSString *path in paths) {
                NSString *failure = nil;
                if (!wq_delete_backup(path, &failure) && first == nil)
                    first = failure ?: @"Could not remove a backup.";
            }
            if (first) {
                if (error) *error = WQVerbatim(WQLocalizedFormat(@"%@ Some selected backups may still exist.", first));
                return NO;
            }
            return YES;
        } failure:WQLocalizedNullable(@"Cannot delete backups")];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark File selection, Move, Compress, Extract

// Ordinary folders where files may be created, moved and deleted: not
// read-only areas, not backup storage, not the container lists themselves.
- (BOOL)canEditHere
{
    return !self.readOnly && !_backupStorage && !_labels;
}

- (void)restoreRightItems
{
    if (_backupStorage && _selectItem) self.navigationItem.rightBarButtonItems = @[_selectItem, _menuItem];
    else if (_fileSelectItem) self.navigationItem.rightBarButtonItems = @[_fileSelectItem, _menuItem];
    else self.navigationItem.rightBarButtonItems = @[_menuItem];
}

- (BOOL)wq_wantsToolbar
{
    return _selectingFiles || gWQMovePaths.count > 0;
}

- (BOOL)canMoveHere
{
    if (![self canEditHere] || _error || !gWQMovePaths.count) return NO;
    NSString *destination = WQCanonicalVarPath(_path);
    for (NSString *path in gWQMovePaths) {
        NSString *source = WQCanonicalVarPath(path);
        if ([source.stringByDeletingLastPathComponent isEqualToString:destination]) return NO;
        if ([destination isEqualToString:source] || [destination hasPrefix:[source stringByAppendingString:@"/"]]) return NO;
    }
    return YES;
}

- (void)updateToolbar
{
    _fileSelectItem.enabled = !_error && _all.count > 0;
    UIBarButtonItem *flex = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    if (_selectingFiles) {
        BOOL any = _selectedFiles.count > 0;
        // Icons, as in the Files app: with text, long translations (Spanish
        // "Mover · Renombrar · Comprimir") pushed Delete off the screen. The
        // titles stay as VoiceOver labels.
        UIBarButtonItem *(^tool)(NSString *, NSString *, SEL) = ^UIBarButtonItem *(NSString *symbol, NSString *title, SEL action) {
            UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:symbol]
                                                                     style:UIBarButtonItemStylePlain target:self action:action];
            item.accessibilityLabel = title;
            return item;
        };
        UIBarButtonItem *move = tool(@"folder", WQLocalizedNullable(@"Move"), @selector(moveSelectedFiles));
        UIBarButtonItem *zip = tool(@"doc.zipper", WQLocalizedNullable(@"Compress"), @selector(compressSelectedFiles));
        UIBarButtonItem *del = tool(@"trash", WQLocalizedNullable(@"Delete"), @selector(deleteSelectedFiles));
        del.tintColor = UIColor.systemRedColor;
        UIBarButtonItem *rename = tool(@"pencil", WQLocalizedNullable(@"Rename"), @selector(renameSelectedFile));
        move.enabled = zip.enabled = del.enabled = any;
        rename.enabled = _selectedFiles.count == 1;   // issue #41
        self.toolbarItems = wq_deleting_allowed() ? @[move, flex, rename, flex, zip, flex, del] : @[move, flex, rename, flex, zip];
    } else if (gWQMovePaths.count) {
        UIBarButtonItem *cancel = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Cancel") style:UIBarButtonItemStylePlain
                                                                  target:self action:@selector(cancelMove)];
        UILabel *label = [UILabel new];
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        label.textColor = UIColor.secondaryLabelColor;
        label.text = gWQCopyPending ? WQLocalized(@"Copy to Folder…") : gWQMovePaths.count == 1
            ? WQLocalizedFormat(@"Moving “%@”", gWQMovePaths.firstObject.lastPathComponent)
            : WQLocalizedFormat(@"Moving %lu items", (unsigned long)gWQMovePaths.count);
        label.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [label sizeToFit];
        CGRect frame = label.frame;
        frame.size.width = MIN(frame.size.width, 180);
        label.frame = frame;
        UIBarButtonItem *info = [[UIBarButtonItem alloc] initWithCustomView:label];
        UIBarButtonItem *here = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(gWQCopyPending ? @"Copy Here" : @"Move Here") style:wq_primary_button_style()
                                                                target:self action:gWQCopyPending ? @selector(copyHere) : @selector(moveHere)];
        here.enabled = [self canMoveHere];
        self.toolbarItems = @[cancel, flex, info, flex, here];
    } else {
        self.toolbarItems = nil;
    }
    if (self.navigationController.topViewController == self)
        [self.navigationController setToolbarHidden:![self wq_wantsToolbar] animated:YES];
}

- (void)updateFileSelectionTitle
{
    self.title = _selectedFiles.count
        ? WQLocalizedFormat(@"%lu Selected", (unsigned long)_selectedFiles.count) : WQLocalized(@"Select Items");
    _fileAllItem.enabled = _selectedFiles.count < _items.count;
    [self updateToolbar];
}

- (void)enterFileSelection
{
    if (_error || _items.count == 0) return;
    _selectingFiles = YES;
    [_selectedFiles removeAllObjects];
    if (!_fileDoneItem) {
        _fileDoneItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Done") style:wq_primary_button_style()
                                                        target:self action:@selector(exitFileSelection)];
        _fileAllItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.circle"]
                                                         style:UIBarButtonItemStylePlain
                                                        target:self action:@selector(selectAllFiles)];
        _fileAllItem.accessibilityLabel = WQLocalizedNullable(@"Select All");
    }
    self.refreshControl.enabled = NO;
    self.navigationItem.rightBarButtonItems = @[_fileDoneItem, _fileAllItem];
    [self updateFileSelectionTitle];
    [self.tableView reloadData];
    [self.tableView reloadSectionIndexTitles];
}

- (void)exitFileSelection
{
    if (!_selectingFiles) return;
    _selectingFiles = NO;
    [_selectedFiles removeAllObjects];
    self.refreshControl.enabled = YES;
    self.title = _baseTitle;
    [self restoreRightItems];
    [self updateToolbar];
    [self.tableView reloadData];
    [self.tableView reloadSectionIndexTitles];
}

- (void)selectAllFiles
{
    for (WQItem *item in _items) [_selectedFiles addObject:item.path];
    [self updateFileSelectionTitle];
    [self.tableView reloadData];
}

- (NSArray<NSString *> *)selectedFilePaths
{
    return _selectedFiles.array.copy;
}

// The identity each path had when it was listed (NSNull when unknown), so a
// later delete or move acts only on the selected objects.
- (NSArray *)identitiesForPaths:(NSArray<NSString *> *)paths
{
    NSMutableDictionary<NSString *, NSDictionary *> *listed = [NSMutableDictionary new];
    for (WQItem *item in _all) if (item.identity) listed[item.path] = item.identity;
    NSMutableArray *identities = [NSMutableArray new];
    for (NSString *path in paths) [identities addObject:listed[path] ?: wq_item_identity(path) ?: (id)NSNull.null];
    return identities;
}

- (void)moveSelectedFiles
{
    NSArray<NSString *> *paths = [self selectedFilePaths];
    if (!paths.count) return;
    NSArray *identities = [self identitiesForPaths:paths];
    [self exitFileSelection];
    [self startMove:paths identities:identities];
}

- (void)startMove:(NSArray<NSString *> *)paths identities:(NSArray *)identities
{
    wq_set_move_paths(paths, identities, NO);
    wq_alert(self, paths.count == 1 ? @"Move" : WQVerbatim(WQLocalizedFormat(@"Move %lu items", (unsigned long)paths.count)),
             @"Open the folder you want to move to, then tap Move Here at the bottom. Any app's folder works.");
}

- (void)startCopy:(WQItem *)item
{
    if (!item.identity || item.isLink || !(item.isRegular || item.isDir)) return;
    wq_set_move_paths(@[item.path], @[item.identity], YES);
    wq_alert(self, @"Copy to Folder…", @"Open the destination folder, then tap Copy Here.");
}

- (void)copyHere
{
    if (!gWQCopyPending || ![self canMoveHere]) return;
    NSString *source = gWQMovePaths.firstObject;
    NSDictionary *identity = wq_identity_at(gWQMoveIdentities, 0);
    NSString *folder = _path;
    wq_set_move_paths(nil, nil, NO);
    [self runBusy:WQLocalized(@"Copy") failure:WQLocalized(@"Copying failed.")
             work:^BOOL(NSString **error, NSString **__unused note) {
        struct stat st;
        if (!identity || !wq_stat(source, &st) || ![identity isEqualToDictionary:wq_identity_for_stat(&st)]) {
            *error = WQLocalized(@"The item was moved, replaced or changed after it was selected. It was left as it is.");
            return NO;
        }
        // A same-named item there is kept; the copy gets "Name 2".
        NSString *name = wq_free_name_in(folder, source.lastPathComponent, [NSMutableSet new]);
        if (!name) { *error = WQLocalized(@"No free name in this folder"); return NO; }
        NSString *destination = [folder stringByAppendingPathComponent:name];
        return S_ISDIR(st.st_mode) ? wq_copy_tree_new(source, destination, nil, error)
                                  : wq_create_file_from(destination, source, error);
    }];
}

- (void)cancelMove
{
    wq_set_move_paths(nil, nil, NO);
}

- (void)moveHere
{
    NSArray<NSString *> *paths = gWQMovePaths;
    NSArray *identities = gWQMoveIdentities;
    if (![self canMoveHere]) return;
    NSString *dest = _path;
    wq_set_move_paths(nil, nil, NO);
    [self runIO:^BOOL(NSString **error) {
        // Selecting a database together with its -wal no longer lets it move
        // with rows still in the -wal; see wq_move_batch.
        NSString *first = nil;
        NSUInteger failed = wq_move_batch(paths, identities, dest, &first);
        if (failed && error) {
            *error = paths.count == 1 ? first
                : WQLocalizedFormat(@"Items not moved: %lu of %lu.\n\n%@", (unsigned long)failed, (unsigned long)paths.count, first);
        }
        return failed == 0;
    } failure:WQLocalizedNullable(@"Cannot move")];
}

// Which SQLite set a selected file belongs to: its folder and base name.
static NSString *wq_sqlite_set_key(NSString *path)
{
    return [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
            wq_sqlite_family_base(path.lastPathComponent)].lowercaseString;
}

- (void)deleteSelectedFiles
{
    if (wq_refuse_if_deleting_off(self)) return;
    NSArray<NSString *> *paths = [self selectedFilePaths];
    if (!paths.count) return;
    NSArray *identities = [self identitiesForPaths:paths];
    BOOL folders = NO, special = NO;
    for (NSString *path in paths) {
        struct stat st;
        BOOL known = lstat(path.fileSystemRepresentation, &st) == 0 || wq_stat(path, &st);
        if (known && S_ISDIR(st.st_mode)) folders = YES;
        else if (known && !S_ISREG(st.st_mode)) special = YES;
    }
    if (folders) { [self exitFileSelection]; [self confirmDeleteFolders:paths identities:identities]; return; }
    NSString *title = paths.count == 1 ? WQLocalizedFormat(@"Delete “%@”?", paths.firstObject.lastPathComponent)
                                       : WQLocalizedFormat(@"Delete %lu items?", (unsigned long)paths.count);
    // Links and special files have no backup; say so instead of promising one.
    UIAlertController *alert = wq_alert_controller(title, special
        ? @"Files are copied to Backups first. Links and special files (pipes, sockets) are removed without a backup and can't be restored."
        : @"Files are copied to Backups first.", UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Delete", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
        [self exitFileSelection];
        [self runIO:^BOOL(NSString **error) {
            NSUInteger failed = 0;
            NSString *first = nil;
            // Each SQLite database before its -wal/-shm, which are skipped
            // when the database itself was not deleted: the set stays whole.
            NSMutableDictionary<NSString *, NSString *> *failedSets = [NSMutableDictionary new];
            for (NSNumber *index in wq_sqlite_family_order(paths)) {
                NSUInteger i = index.unsignedIntegerValue;
                NSString *path = paths[i];
                NSString *set = wq_sqlite_set_key(path);
                NSString *e = failedSets[set] ? wq_sqlite_family_skipped_text(failedSets[set]) : nil;
                if (e || !wq_delete_expecting(path, wq_identity_at(identities, i), &e)) {
                    failed++;
                    if (!failedSets[set]) failedSets[set] = path.lastPathComponent;
                    if (!first) first = [NSString stringWithFormat:@"%@: %@", path.lastPathComponent, e ?: WQLocalized(@"failed")];
                }
            }
            if (failed && error) {
                *error = paths.count == 1 ? first
                    : WQLocalizedFormat(@"Items not deleted: %lu of %lu.\n\n%@", (unsigned long)failed, (unsigned long)paths.count, first);
            }
            return failed == 0;
        } failure:WQLocalizedNullable(@"Cannot delete")];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

// "Name.zip", or "Name 2.zip" when that is taken in this folder.
- (NSString *)unusedName:(NSString *)base extension:(NSString *)extension
{
    NSMutableSet<NSString *> *taken = [NSMutableSet new];
    for (WQItem *item in _all) [taken addObject:item.name.lowercaseString];
    for (NSUInteger n = 1; n < 10000; n++) {
        NSString *stem = n == 1 ? base : [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)n];
        NSString *name = extension.length ? [stem stringByAppendingPathExtension:extension] : stem;
        if (![taken containsObject:name.lowercaseString]) return name;
    }
    return [NSString stringWithFormat:@"%@ %@", base, NSUUID.UUID.UUIDString];
}

// Runs a long ZIP job with a progress alert that can cancel it. The job calls
// `finishing` before its final step (publishing the result); a cancel that
// arrives too late to stop it is reported as such, not as nothing done.
- (void)runArchiveJob:(NSString *)title failure:(NSString *)failureTitle
                 work:(BOOL (^)(WQArchiveCancelled cancelled, WQArchiveProgress progress, void (^finishing)(void),
                                NSString **error, NSString **note))work
{
    [self runArchiveJob:title failure:failureTitle work:work done:nil];
}

// `done` runs on success (not after a cancel) instead of showing the note;
// it gets the note to show where it fits.
- (void)runArchiveJob:(NSString *)title failure:(NSString *)failureTitle
                 work:(BOOL (^)(WQArchiveCancelled cancelled, WQArchiveProgress progress, void (^finishing)(void),
                                NSString **error, NSString **note))work
                 done:(void (^)(NSString *note))done
{
    WQScanCancellation *cancellation = [WQScanCancellation new];
    UIAlertController *hud = wq_alert_controller(title, @"Starting…", UIAlertControllerStyleAlert);
    [hud addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, ^(UIAlertAction *__unused a) { [cancellation cancel]; })];
    [self presentViewController:hud animated:YES completion:nil];
    __block CFAbsoluteTime lastUpdate = 0;
    __block BOOL finishingShown = NO;   // main queue only
    WQArchiveProgress progress = ^(unsigned long long bytes) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - lastUpdate < 0.25) return;
        lastUpdate = now;
        NSString *text = wq_size_text(bytes);
        dispatch_async(dispatch_get_main_queue(), ^{ if (!finishingShown) hud.message = text; });
    };
    void (^finishing)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ finishingShown = YES; hud.message = WQLocalized(@"Finishing…"); });
    };
    WQArchiveCancelled cancelled = ^BOOL { return cancellation.isCancelled; };
    dispatch_async(wq_io(), ^{
        NSString *error = nil, *note = nil;
        BOOL ok = work(cancelled, progress, finishing, &error, &note);
        BOOL wasCancelled = cancellation.isCancelled;
        // A clean cancel leaves nothing behind and needs no message; any other
        // failure (including a cancel that couldn't clean up) is reported.
        BOOL quietCancel = !ok && wasCancelled && (!error || [error isEqualToString:@"Cancelled"]);
        dispatch_async(dispatch_get_main_queue(), ^{
            void (^finish)(void) = ^{
                if (!ok && !quietCancel) wq_alert(self, failureTitle, error ?: @"Unknown error");
                else if (ok && wasCancelled)
                    wq_alert(self, title, WQVerbatim(note ? [NSString stringWithFormat:@"%@\n\n%@", WQLocalized(@"It had already finished when you cancelled, so the result was kept."), note]
                                               : @"It had already finished when you cancelled, so the result was kept."));
                else if (ok && done) { [self reload]; done(note); return; }
                else if (ok && note) wq_alert(self, title, note);
                [self reload];
            };
            wq_dismiss_hud(hud, finish);
        });
    });
}

- (void)compressSelectedFiles
{
    NSArray<NSString *> *paths = [self selectedFilePaths];
    if (!paths.count) return;
    [self exitFileSelection];
    [self compressPaths:paths];
}

- (void)compressPaths:(NSArray<NSString *> *)paths
{
    NSString *base = paths.count == 1 ? paths.firstObject.lastPathComponent : @"Archive";
    NSString *zipName = [self unusedName:base extension:@"zip"];
    NSString *dest = [_path stringByAppendingPathComponent:zipName];
    [self runArchiveJob:WQLocalized(@"Compressing") failure:WQLocalizedNullable(@"Cannot compress")
                   work:^BOOL(WQArchiveCancelled cancelled, WQArchiveProgress progress, void (^finishing)(void),
                              NSString **error, NSString **note) {
        NSString *work = wq_temp_work_dir(@"wq-zip");
        if (!work) { *error = @"Can't create a temporary folder"; return NO; }
        NSString *local = [work stringByAppendingPathComponent:zipName];
        NSUInteger skipped = 0;
        BOOL ok = wq_zip_write(paths, local, wq_app_archive_io(), cancelled, progress, &skipped, error);
        if (ok && cancelled()) ok = NO;
        // Writing the finished ZIP into place can't be interrupted halfway.
        if (ok) { finishing(); ok = wq_create_file_from(dest, local, error); }
        [NSFileManager.defaultManager removeItemAtPath:work error:nil];
        wq_log(@"compress: %lu item(s) -> %@: %@", (unsigned long)paths.count, dest, ok ? @"OK" : *error);
        if (ok && skipped)
            *note = skipped == 1
                ? WQLocalizedFormat(@"Created %@. %lu symbolic link or special file was left out.",
                                    zipName, (unsigned long)skipped)
                : WQLocalizedFormat(@"Created %@. %lu symbolic links or special files were left out.",
                                    zipName, (unsigned long)skipped);
        return ok;
    }];
}

- (void)extractZip:(NSString *)zipPath
{
    [self extractZip:zipPath open:NO];
}

// Tapping a ZIP (issue #41): extract it next to itself and open the folder,
// or open the file itself as before.
- (void)offerZipOpen:(WQItem *)item
{
    UIAlertController *sheet = wq_alert_controller(WQVerbatim(item.name), nil, UIAlertControllerStyleActionSheet);
    [sheet addAction:wq_alert_action(@"Extract and Open", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        [self extractZip:item.path open:YES];
    })];
    [sheet addAction:wq_alert_action(@"Open as File", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        self->_scanNeedsRefresh = YES;
        wq_open_file(self.navigationController, item.path, self.readOnly, WQOpenAuto);
    })];
    [sheet addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    NSUInteger row = [_items indexOfObject:item];
    UITableViewCell *cell = row == NSNotFound ? nil : [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)row inSection:0]];
    sheet.popoverPresentationController.sourceView = cell ?: self.view;
    sheet.popoverPresentationController.sourceRect = (cell ?: self.view).bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)extractZip:(NSString *)zipPath open:(BOOL)openAfter
{
    NSString *base = zipPath.lastPathComponent.stringByDeletingPathExtension;
    NSString *folder = [self unusedName:base.length ? base : @"Archive" extension:nil];
    NSString *dest = [_path stringByAppendingPathComponent:folder];
    [self runArchiveJob:WQLocalized(@"Extracting") failure:WQLocalizedNullable(@"Cannot extract")
                   work:^BOOL(WQArchiveCancelled cancelled, WQArchiveProgress progress, void (^finishing)(void),
                              NSString **error, NSString **note) {
        NSString *work = wq_temp_work_dir(@"wq-unzip");
        if (!work) { *error = @"Can't create a temporary folder"; return NO; }
        NSString *local = [work stringByAppendingPathComponent:folder];
        [NSFileManager.defaultManager createDirectoryAtPath:local withIntermediateDirectories:NO attributes:nil error:nil];
        // The files exist twice for a moment (temporary copy, then in place).
        struct statfs fs;
        unsigned long long available = statfs(work.fileSystemRepresentation, &fs) == 0
            ? (unsigned long long)fs.f_bavail * fs.f_bsize : 0;
        unsigned long long reserve = 256ull * 1024 * 1024;
        unsigned long long limit = available > reserve ? (available - reserve) / 2 : 0;
        NSUInteger files = 0, skipped = 0;
        BOOL ok = wq_zip_extract(zipPath, local, wq_app_archive_io(), limit, cancelled, progress, &files, &skipped, error);
        if (ok && cancelled()) ok = NO;
        // All or nothing: copied next to the destination, then published by
        // one rename that never replaces an item that appeared meanwhile.
        // Cancelling still works until that rename.
        if (ok) { finishing(); ok = wq_copy_tree_new(local, dest, cancelled, error); }
        [NSFileManager.defaultManager removeItemAtPath:work error:nil];
        wq_log(@"extract: %@ -> %@: %@ (%lu files, %lu skipped)", zipPath, dest, ok ? @"OK" : *error,
               (unsigned long)files, (unsigned long)skipped);
        if (ok && skipped) {
            NSString *key;
            if (files == 1 && skipped == 1)
                key = @"Extracted %lu file into %@. %lu symbolic link in the ZIP was left out.";
            else if (files == 1)
                key = @"Extracted %lu file into %@. %lu symbolic links in the ZIP were left out.";
            else if (skipped == 1)
                key = @"Extracted %lu files into %@. %lu symbolic link in the ZIP was left out.";
            else
                key = @"Extracted %lu files into %@. %lu symbolic links in the ZIP were left out.";
            *note = WQLocalizedFormat(key, (unsigned long)files, folder, (unsigned long)skipped);
        }
        return ok;
    } done:openAfter ? ^(NSString *note) {
        WQDirViewController *dir = [[WQDirViewController alloc] initWithPath:dest title:folder];
        dir.readOnly = self.readOnly;
        [self.navigationController pushViewController:dir animated:YES];
        if (note) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            wq_alert(dir, @"Extracting", note);
        });
    } : nil];
}

// Pull to refresh: container lists are scanned again instead of reused.
- (void)userRefresh
{
    wq_enumerate_invalidate();
    wq_display_names_reset_miss();
    [self reload];
}

- (void)reload
{
    // Any other reload follows a change here (delete, move, save, extract) or
    // pull to refresh: sizes below this folder are measured again.
    [_sizeCancellation cancel];
    if (!_reloadKeepsSizes) wq_folder_size_forget(_path);
    _reloadKeepsSizes = NO;
    [_scanCancellation cancel];
    WQScanCancellation *cancellation = [WQScanCancellation new];
    _scanCancellation = cancellation;
    NSUInteger generation = ++_scanGeneration;
    _scanInFlight = YES;
    _scanNeedsRefresh = NO;
    _scanStatus = nil;
    [self.refreshControl endRefreshing];
    [self updateHeader];
    NSString *path = _path;
    BOOL labels = _labels;
    BOOL enumerable = [@[@"/private/var/mobile/Containers/Data/Application",
                         @"/var/mobile/Containers/Data/Application",
                         @"/private/var/mobile/Containers/Data/PluginKitPlugin",
                         @"/var/mobile/Containers/Data/PluginKitPlugin",
                         @"/private/var/mobile/Containers/Data/InternalDaemon",
                         @"/var/mobile/Containers/Data/InternalDaemon",
                         // Listable on iOS 27; on iOS 26 only by scanning.
                         @"/private/var/mobile/Containers/Shared/AppGroup",
                         @"/var/mobile/Containers/Shared/AppGroup"] containsObject:path];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error = nil;
        NSArray *names = wq_list(path, &error);
        NSArray *childPaths = nil;
        // App bundles: the app database knows every installed app's bundle
        // container, so no scan is needed when the folder can't be listed.
        BOOL bundleRoot = [path isEqualToString:@"/private/var/containers/Bundle/Application"] ||
                          [path isEqualToString:@"/var/containers/Bundle/Application"];
        if (!names && bundleRoot && !cancellation.isCancelled) {
            NSArray *bundles = wq_ls_bundle_containers();
            if (bundles.count) childPaths = bundles;
            else wq_log(@"app bundles: can't list %@ (%@) and the app database lists no bundles", path, error ?: @"no reason");
        }
        // Parent gives no token on 27.x: discover children with fsgetpath.
        if (!names && !childPaths && enumerable && !cancellation.isCancelled) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation != self->_scanGeneration || cancellation.isCancelled) return;
                self->_scanStatus = WQLocalized(@"Scanning inodes…");
                self->_scanFraction = 0;
                [self updateHeader];
            });
            CFAbsoluteTime scanStarted = CFAbsoluteTimeGetCurrent();
            childPaths = wq_enumerate(path, 0, cancellation, ^(int64_t done, int64_t total, NSUInteger __unused f) {
                // Time left, once the rate is known: an iOS 26 id scan can take most of an hour.
                double elapsed = CFAbsoluteTimeGetCurrent() - scanStarted;
                NSString *left = @"";
                if (elapsed > 5 && done > 0 && done < total) {
                    double remaining = elapsed * (double)(total - done) / (double)done;
                    left = remaining >= 90 ? WQLocalizedFormat(@" · about %.0f min left", ceil(remaining / 60))
                                           : WQLocalized(@" · less than 2 min left");
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (generation != self->_scanGeneration || cancellation.isCancelled) return;
                    self->_scanStatus = WQLocalizedFormat(@"Scanning inodes… %lld%% · %lu found%@", total ? (long long)(done * 100 / total) : 0, (unsigned long)f, left);
                    self->_scanFraction = total ? (float)((double)done / (double)total) : 0;
                    [self updateHeader];
                });
            });
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation != self->_scanGeneration || cancellation.isCancelled) return;
                self->_scanStatus = nil;
                [self updateHeader];
            });
        }
        if (cancellation.isCancelled) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation != self->_scanGeneration) return;
                self->_scanInFlight = NO;
                self->_scanNeedsRefresh = YES;
                self->_scanStatus = nil;
                [self.refreshControl endRefreshing];
                [self updateHeader];
            });
            return;
        }
        NSMutableArray<WQItem *> *items = [NSMutableArray new];
        NSUInteger labelIssues = 0;
        NSArray *entries = names ?: childPaths;
        BOOL haveFullPaths = names == nil;
        NSUInteger entryIndex = 0, entryCount = entries.count;
        for (NSString *entry in entries) {
            entryIndex++;
            // Each container needs a token and its identifier: hundreds take a
            // few seconds, so show where it is. That includes folders hotd0g
            // lists directly (iOS 15-18): the names come at once, the labels
            // need a grant each.
            if ((haveFullPaths || labels) && (entryIndex == 1 || entryIndex % 10 == 0)) {
                NSUInteger shown = entryIndex;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (generation != self->_scanGeneration || cancellation.isCancelled) return;
                    self->_scanStatus = WQLocalizedFormat(@"Reading containers… %lu of %lu", (unsigned long)shown, (unsigned long)entryCount);
                    self->_scanFraction = entryCount ? (float)((double)shown / (double)entryCount) : 0;
                    [self updateHeader];
                });
            }
            if (cancellation.isCancelled) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (generation != self->_scanGeneration) return;
                    self->_scanInFlight = NO;
                    self->_scanNeedsRefresh = YES;
                    self->_scanStatus = nil;
                    [self.refreshControl endRefreshing];
                    [self updateHeader];
                });
                return;
            }
            WQItem *item = [WQItem new];
            item.name = haveFullPaths ? entry.lastPathComponent : entry;
            item.path = haveFullPaths ? entry : [path stringByAppendingPathComponent:entry];
            NSString *name = item.name;
            // Enumerated containers need a token before they can be stat'd.
            if (haveFullPaths) {
                item.isDir = YES;
                BOOL token = wq_grant(item.path);
                NSString *bid = token ? wq_container_label(item.path) : nil;
                if (!bid && bundleRoot) bid = wq_bundle_id_for_container(item.path);
                item.bundleID = bid;
                if (bid) (void)wq_app_icon(bid);   // warm the icon off the main thread
                item.label = token || bid ? (wq_display_name(bid) ?: bid ?: WQLocalized(@"(no label)")) : WQLocalized(@"NO TOKEN");
                if (!token && labelIssues < 3) {
                    wq_log(@"label: no token for %@", item.path);
                    labelIssues++;
                } else if (token && !bid.length && labelIssues < 3) {
                    // Once per container per launch; refreshes would repeat it.
                    static NSMutableSet<NSString *> *reported;
                    @synchronized ([WQItem class]) {
                        if (!reported) reported = [NSMutableSet new];
                        if (![reported containsObject:item.path]) {
                            [reported addObject:item.path];
                            wq_log(@"label: no container identifier for %@", item.path);
                        }
                    }
                    labelIssues++;
                }
            }
            struct stat st;
            if (lstat(item.path.fileSystemRepresentation, &st) == 0) {
                item.isLink = S_ISLNK(st.st_mode);
                item.isDir = S_ISDIR(st.st_mode);
                item.isRegular = S_ISREG(st.st_mode);
                item.identity = wq_identity_for_stat(&st);
                item.size = (unsigned long long)st.st_size;
                item.mode = st.st_mode;
                item.uid = st.st_uid;
                item.unreadable = !item.isLink && (item.isDir || item.isRegular) && !wq_stat_readable(&st);
                item.modified = [NSDate dateWithTimeIntervalSince1970:st.st_mtimespec.tv_sec];
                item.created = [NSDate dateWithTimeIntervalSince1970:st.st_birthtimespec.tv_sec];
            }
            if (!haveFullPaths && labels && item.isDir && wq_looks_like_uuid(name)) {
                NSString *bid = wq_container_label(item.path);
                item.bundleID = bid;
                if (bid) (void)wq_app_icon(bid);   // warm the icon off the main thread
                item.label = wq_display_name(bid) ?: bid;
            }
            if (!haveFullPaths && item.isDir && !item.bundleID) {
                // App backups: AppBackups/<bundle id>/...
                if ([path.lastPathComponent isEqualToString:@"AppBackups"]) {
                    item.bundleID = name;
                    item.label = wq_display_name(name) ?: name;
                }
                // File backups mirror the original path; label container UUIDs
                // from the live container they came from.
                NSString *live = wq_backup_original_path(item.path);
                if (live && wq_looks_like_uuid(name)) {
                    NSString *bid = wq_container_label(live);
                    if (bid) { item.bundleID = bid; item.label = wq_display_name(bid) ?: bid; (void)wq_app_icon(bid); }
                }
                if ([path isEqualToString:wq_backup_root().stringByDeletingLastPathComponent]) {
                    if ([name isEqualToString:@"Backups"]) item.label = WQLocalized(@"File Backups");
                    if ([name isEqualToString:@"AppBackups"]) item.label = WQLocalized(@"App Backups");
                }
            }
            [items addObject:item];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_scanGeneration) return;
            self->_scanInFlight = NO;
            if (cancellation.isCancelled) {
                self->_scanNeedsRefresh = YES;
                self->_scanStatus = nil;
                [self.refreshControl endRefreshing];
                [self updateHeader];
                return;
            }
            self->_all = items;
            self->_sortedAll = nil;
            self->_backedUpIDs = nil;   // read again with the new listing
            self->_allEnumerated = haveFullPaths;
            [self applyFilter];
            [self countChildrenOf:items generation:generation cancellation:cancellation];
            self->_error = (names || childPaths != nil) ? nil
                : (error.length ? error
                   : !wq_app_group() && wq_worse_query_supported_os() ? WQLocalized(@"WQ Files has no App Group, so it can't open other apps' folders. Re-sign it with a tool that keeps the App Group (see Signing in the README).")
                   : wq_full_scan_was_declined() ? WQLocalized(@"Not listed yet: this needs a scan of all files. Pull down to start it.")
                   // Only where hotd0g is the route in use: one failed fallback
                   // attempt elsewhere must not blame it for a worse_query reason.
                   : !wq_worse_query_available() && wq_hotdog_identity_problem() ? wq_hotdog_identity_problem()
                   : !wq_worse_query_available() && wq_hotdog_service_refused() ? WQLocalized(@"The Siri Shortcuts service, which hotd0g goes through, isn't answering. Restart the device, then open WQ Files again. On a jailbroken device, killing siriactionsd (for example with CocoaTop) does the same: it starts again on the next connection.")
                   : WQLocalized(@"Cannot list this folder. Container enumeration failed; see Log."));
            self->_scanStatus = nil;
            self->_lastReloadFinished = NSDate.date.timeIntervalSinceReferenceDate;
            [self.refreshControl endRefreshing];
            [self updateHeader];
            [self updateEmptyState];
            [self.tableView reloadData];
            // After _error is current and the rows are on screen: an error
            // just cleared no longer stops it, and visible rows go first.
            [self measureFolderSizesOf:items generation:generation];
            [self updateBackupSelectionAvailability];
            if (self->_selectingBackups) [self updateBackupSelectionBar];
            if (self->_selectingFiles) {
                NSMutableSet<NSString *> *present = [NSMutableSet new];
                for (WQItem *item in items) [present addObject:item.path];
                for (NSString *path in self->_selectedFiles.array.copy)
                    if (![present containsObject:path]) [self->_selectedFiles removeObject:path];
                [self updateFileSelectionTitle];
            }
            [self updateToolbar];
        });
    });
}

// Show Item Counts: list each subfolder in the background after the folder
// appears; visible rows update as counts arrive. Container lists are left out
// (hundreds of other apps' folders).
- (void)countChildrenOf:(NSArray<WQItem *> *)items generation:(NSUInteger)generation
           cancellation:(WQScanCancellation *)cancellation
{
    if (!wq_show_item_counts() || _labels) return;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("wq.item-counts", DISPATCH_QUEUE_SERIAL); });
    __weak typeof(self) weakSelf = self;
    void (^refresh)(void) = ^{
        WQDirViewController *strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf->_scanGeneration || strongSelf->_error) return;
        NSArray *visible = strongSelf.tableView.indexPathsForVisibleRows;
        if (visible.count) [strongSelf.tableView reconfigureRowsAtIndexPaths:visible];
    };
    dispatch_async(queue, ^{
        CFAbsoluteTime lastRefresh = CFAbsoluteTimeGetCurrent();
        for (WQItem *item in items) {
            if (cancellation.isCancelled || !weakSelf) return;
            if (!item.isDir || item.isLink) continue;
            NSArray *names = wq_list(item.path, NULL);
            NSInteger count = names ? (NSInteger)names.count : -1;
            dispatch_async(dispatch_get_main_queue(), ^{ item.childCount = count; });
            if (CFAbsoluteTimeGetCurrent() - lastRefresh > 0.3) {
                lastRefresh = CFAbsoluteTimeGetCurrent();
                dispatch_async(dispatch_get_main_queue(), refresh);
            }
        }
        dispatch_async(dispatch_get_main_queue(), refresh);
    });
}

// Show Folder Sizes: measure each subfolder in the background, rows on
// screen first; visible rows update as sizes arrive. Container lists (App
// Data and the like) too: that's where sizes help most. Sorting by size
// re-sorts once, when every folder is measured.
- (void)measureFolderSizesOf:(NSArray<WQItem *> *)items generation:(NSUInteger)generation
{
    [_sizeCancellation cancel];
    _sizeCancellation = nil;
    if (!wq_show_folder_sizes() || _error) return;
    NSMutableArray<WQItem *> *todo = [NSMutableArray new];
    BOOL anyCached = NO;
    for (WQItem *item in items) {
        if (!item.isDir || item.isLink || item.unreadable) continue;
        unsigned long long bytes = 0;
        BOOL limited = NO;
        // A cached 0 is measured again: that also lists it, to say "Empty".
        if (wq_folder_size_cached(item.path, &bytes, &limited) && (bytes || limited)) {
            item.folderSize = (long long)bytes;
            item.folderSizeLimited = limited;
            anyCached = YES;
        } else [todo addObject:item];
    }
    // The order changed with the sizes: the rows have to follow the items.
    if (anyCached && wq_sort_key() == WQSortSize) [self resortAfterChange];
    if (!todo.count) return;
    WQScanCancellation *cancellation = [WQScanCancellation new];
    _sizeCancellation = cancellation;
    if (!_visibleFolders) _visibleFolders = [WQVisibleFolders new];
    WQVisibleFolders *visible = _visibleFolders;
    [self noteVisibleFolders];
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // User-initiated: a utility queue throttles disk reads (see 0.9.13).
        queue = dispatch_queue_create("wq.folder-sizes", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    });
    __weak typeof(self) weakSelf = self;
    void (^refresh)(BOOL) = ^(BOOL last) {
        WQDirViewController *strongSelf = weakSelf;
        if (cancellation.isCancelled || !strongSelf || generation != strongSelf->_scanGeneration || strongSelf->_error) return;
        if (last && wq_sort_key() == WQSortSize) { [strongSelf resortAfterChange]; return; }
        NSArray *rows = strongSelf.tableView.indexPathsForVisibleRows;
        if (rows.count) [strongSelf.tableView reconfigureRowsAtIndexPaths:rows];
    };
    dispatch_async(queue, ^{
        NSMutableDictionary<NSString *, NSNumber *> *positions =
            [NSMutableDictionary dictionaryWithCapacity:todo.count];
        [todo enumerateObjectsUsingBlock:^(WQItem *item, NSUInteger index, BOOL *__unused stop) {
            positions[item.path] = @(index);
        }];
        NSMutableIndexSet *measured = [NSMutableIndexSet indexSet];
        NSUInteger next = 0;
        CFAbsoluteTime lastRefresh = CFAbsoluteTimeGetCurrent();
        while (measured.count < todo.count) {
            // Paused in the background like the other scans.
            if (!wq_scan_wait(cancellation)) return;
            NSUInteger pick = NSNotFound;
            for (NSString *path in visible.paths) {
                NSNumber *position = positions[path];
                if (position) pick = MIN(pick, position.unsignedIntegerValue);
            }
            if (pick == NSNotFound) {
                while ([measured containsIndex:next]) next++;
                pick = next;
            }
            WQItem *item = todo[pick];
            [positions removeObjectForKey:item.path];
            [measured addIndex:pick];
            unsigned long long bytes = 0;
            WQMeasureResult result = wq_measure_tree(item.path, cancellation, &bytes);
            if (result == WQMeasureResultCancelled || cancellation.isCancelled) return;
            if (result == WQMeasureResultMissing) continue;
            BOOL limited = result != WQMeasureResultKnown;
            wq_folder_size_store(item.path, bytes, limited, cancellation);
            // 0 bytes: empty, or only empty files and folders. A listing tells
            // which, so an empty folder says "Empty" rather than "Zero KB".
            NSInteger children = -1;
            if (!bytes && !limited) {
                NSArray *names = wq_list(item.path, NULL);
                if (names) children = (NSInteger)names.count;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (cancellation.isCancelled) return;
                item.folderSize = (long long)bytes;
                item.folderSizeLimited = limited;
                if (children >= 0) item.childCount = children;
            });
            if (CFAbsoluteTimeGetCurrent() - lastRefresh > 0.3) {
                lastRefresh = CFAbsoluteTimeGetCurrent();
                dispatch_async(dispatch_get_main_queue(), ^{ refresh(NO); });
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ refresh(YES); });
    });
}

- (void)noteVisibleFolders
{
    if (!_visibleFolders) return;
    NSMutableSet *paths = [NSMutableSet new];
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows)
        if ((NSUInteger)indexPath.row < _items.count) [paths addObject:_items[(NSUInteger)indexPath.row].path];
    _visibleFolders.paths = paths;
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *__unused)scrollView { [self noteVisibleFolders]; }
- (void)scrollViewDidEndDragging:(UIScrollView *__unused)scrollView willDecelerate:(BOOL)decelerate
{
    if (!decelerate) [self noteVisibleFolders];
}
- (void)scrollViewDidScrollToTop:(UIScrollView *__unused)scrollView { [self noteVisibleFolders]; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return _error ? 1 : (NSInteger)_items.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"item"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"item"];
    cell.backgroundColor = wq_prism_enabled() ? [UIColor clearColor] : nil;
    UIListContentConfiguration *c = cell.defaultContentConfiguration;
    if (_error) {
        c.text = WQLocalizedNullable(@"Cannot open this folder");
        BOOL container = [_path containsString:@"/Containers/"] || [_path containsString:@"/SystemGroup/"];
        c.secondaryText = container ? _error
            : WQLocalizedFormat(@"%@\n\nThis method only opens containers. Use App Data, App Groups, Extension Data, Internal Daemons or System Groups for the folders inside /private/var.", _error);
        c.secondaryTextProperties.numberOfLines = 0;
        c.image = [UIImage systemImageNamed:@"exclamationmark.triangle"];
        cell.contentConfiguration = c;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    WQItem *item = _items[(NSUInteger)indexPath.row];
    c.text = item.label ?: item.name;
    BOOL byCreated = wq_sort_key() == WQSortCreated;
    NSString *date = wq_folder_date_text(byCreated ? item.created : item.modified);
    NSString *detail = item.isDir ? date : WQLocalizedFormat(@"%@ · %@", wq_size_text(item.size), date);
    // Empty folders say so (item count or size), rather than "0 items".
    BOOL emptyFolder = item.isDir && item.childCount == 0;
    if (emptyFolder) {
        detail = WQLocalizedFormat(@"%@ · %@", WQLocalized(@"Empty"), date);
    } else if (item.isDir && item.childCount >= 0) {
        NSString *items = item.childCount == 1
            ? WQLocalizedFormat(@"%ld item", (long)item.childCount)
            : WQLocalizedFormat(@"%ld items", (long)item.childCount);
        detail = WQLocalizedFormat(@"%@ · %@", date, items);
    }
    // Show Folder Sizes: in front, like a file's size; "≥" when part of the
    // folder couldn't be read.
    if (item.isDir && item.folderSize >= 0 && wq_show_folder_sizes() && !emptyFolder) {
        NSString *size = wq_size_text((unsigned long long)item.folderSize);
        if (item.folderSizeLimited) size = [@"≥ " stringByAppendingString:size];
        detail = WQLocalizedFormat(@"%@ · %@", size, detail);
    }
    // Container lists: the bundle id (issue #27); the folder's UUID is in its path.
    if (item.label) detail = WQLocalizedFormat(@"%@\n%@", item.bundleID.length ? item.bundleID : item.name, detail);
    if (item.isLink) detail = [WQLocalized(@"symlink · ") stringByAppendingString:detail];
    if (item.unreadable) detail = WQLocalizedFormat(@"%@ · %@", WQLocalized(@"No access"), detail);
    c.secondaryText = detail;
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    UIImage *appIcon = item.bundleID ? wq_app_icon(item.bundleID) : nil;
    c.image = appIcon ?: [UIImage systemImageNamed:item.unreadable ? (item.isDir ? @"lock.fill" : @"lock.doc")
                                                 : item.isDir ? @"folder.fill" : (item.isLink ? @"link" : @"doc")];
    if (appIcon) c.imageProperties.maximumSize = CGSizeMake(36, 36);
    if (item.unreadable) {
        c.textProperties.color = UIColor.tertiaryLabelColor;
        c.secondaryTextProperties.color = UIColor.tertiaryLabelColor;
        c.imageProperties.tintColor = UIColor.tertiaryLabelColor;
    }
    cell.contentConfiguration = c;
    if (_selectingFiles) {
        cell.accessoryType = [_selectedFiles containsObject:item.path]
            ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else if (_selectingBackups) {
        BOOL selectable = wq_backup_unit_deletable(item.path);
        cell.accessoryType = selectable && [_selectedBackups containsObject:item.path]
            ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.selectionStyle = selectable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    } else {
        cell.accessoryType = item.isDir ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    return cell;
}

- (NSIndexPath *)tableView:(UITableView *)tableView willSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (_error || indexPath.section != 0 || (NSUInteger)indexPath.row >= _items.count) return nil;
    if (!_selectingBackups) return indexPath;
    WQItem *item = _items[(NSUInteger)indexPath.row];
    return wq_backup_unit_deletable(item.path) ? indexPath : nil;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (_selectingFiles) {
        [tableView deselectRowAtIndexPath:indexPath animated:NO];
        if (indexPath.section != 0 || (NSUInteger)indexPath.row >= _items.count) return;
        NSString *path = _items[(NSUInteger)indexPath.row].path;
        if ([_selectedFiles containsObject:path]) [_selectedFiles removeObject:path];
        else [_selectedFiles addObject:path];
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        [self updateFileSelectionTitle];
        return;
    }
    if (_selectingBackups) {
        if (indexPath.section != 0 || (NSUInteger)indexPath.row >= _items.count) return;
        WQItem *selected = _items[(NSUInteger)indexPath.row];
        if (!wq_backup_unit_deletable(selected.path)) return;
        // Toggled here, as for files: reloading rows (and Select All) drops
        // the table's own selection, so a second tap never arrived as a
        // deselect and a checked backup could not be unchecked.
        [tableView deselectRowAtIndexPath:indexPath animated:NO];
        if ([_selectedBackups containsObject:selected.path]) [_selectedBackups removeObject:selected.path];
        else [_selectedBackups addObject:selected.path];
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        [self updateBackupSelectionBar];
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_error) return;
    if (indexPath.section != 0 || (NSUInteger)indexPath.row >= _items.count) return;
    WQItem *item = _items[(NSUInteger)indexPath.row];
    UIViewController *next;
    if (item.unreadable) {
        NSString *owner = item.uid == 0 ? @"root" : [NSString stringWithFormat:@"uid %u", item.uid];
        wq_alert(self, @"No access",
                 WQVerbatim(WQLocalizedFormat(@"This item belongs to %@ (mode %o). WQ Files runs as mobile (uid %d) and can't open it; no app without root can.",
                                   owner, item.mode & 07777, (int)getuid())));
        return;
    }
    if (item.isLink) {
        wq_alert(self, @"Symbolic link",
                 @"WQ Files does not follow symbolic links for viewing, sharing or editing. Use Copy Path to open the target explicitly.");
        return;
    }
    if (item.isDir) {
        WQDirViewController *dir = [[WQDirViewController alloc] initWithPath:item.path title:item.label ?: item.name];
        dir.readOnly = self.readOnly;
        next = dir;
    } else {
        if (!item.isRegular) {
            wq_alert(self, @"Cannot open this item", item.isLink
                     ? @"Symbolic links are not followed for viewing, sharing or editing."
                     : @"Only regular files can be viewed.");
            return;
        }
        if ([self canEditHere] && [item.name.pathExtension caseInsensitiveCompare:@"zip"] == NSOrderedSame) {
            [self offerZipOpen:item];
            return;
        }
        _scanNeedsRefresh = YES;
        wq_open_file(self.navigationController, item.path, self.readOnly, WQOpenAuto);
        return;
    }
    [self.navigationController pushViewController:next animated:YES];
}

- (void)tableView:(UITableView *)tableView didDeselectRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!_selectingBackups) return;
    if (indexPath.section != 0 || (NSUInteger)indexPath.row >= _items.count) return;
    WQItem *item = _items[(NSUInteger)indexPath.row];
    [_selectedBackups removeObject:item.path];
    [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    [self updateBackupSelectionBar];
}

// Swipe left to delete, with the same rules and confirmation as the
// long-press menu (files are backed up first; backups only as whole units).
- (UISwipeActionsConfiguration *)deleteSwipeForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (_selectingBackups || _selectingFiles || _error || !wq_deleting_allowed()) return nil;
    if (indexPath.section != 0 || (NSUInteger)indexPath.row >= _items.count) return nil;
    WQItem *item = _items[(NSUInteger)indexPath.row];
    BOOL backupUnit = item.isDir && wq_backup_unit_deletable(item.path);
    BOOL regular = !self.readOnly && !_backupStorage;
    if (!backupUnit && !regular) return nil;
    NSString *itemPath = [item.path copy];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *action = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
        title:WQLocalizedNullable(@"Delete") handler:^(UIContextualAction *__unused a, UIView *__unused view, void (^done)(BOOL)) {
        WQDirViewController *strongSelf = weakSelf;
        WQItem *current = nil;
        if (strongSelf && (NSUInteger)indexPath.row < strongSelf->_items.count &&
            [strongSelf->_items[(NSUInteger)indexPath.row].path isEqualToString:itemPath])
            current = strongSelf->_items[(NSUInteger)indexPath.row];
        // The row stays until the confirmed delete reloads the folder.
        done(NO);
        if (!current) return;
        if (backupUnit) [strongSelf confirmDeleteBackup:current];
        else [strongSelf confirmDelete:current];
    }];
    action.image = [UIImage systemImageNamed:@"trash"];
    UISwipeActionsConfiguration *config = [UISwipeActionsConfiguration configurationWithActions:@[action]];
    config.performsFirstActionWithFullSwipe = YES;
    return config;
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    return [self deleteSwipeForRowAtIndexPath:indexPath];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    leadingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    // Delete is on the left swipe only (issue #36).
    return [UISwipeActionsConfiguration configurationWithActions:@[]];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    if (_selectingBackups || _selectingFiles || _error) return nil;
    if (indexPath.section != 0 || (NSUInteger)indexPath.row >= _items.count) return nil;
    WQItem *item = _items[(NSUInteger)indexPath.row];
    NSString *itemPath = [item.path copy];
    __weak typeof(self) weakSelf = self;
    WQItem *(^currentItem)(void) = ^WQItem *{
        WQDirViewController *strongSelf = weakSelf;
        if (!strongSelf || indexPath.section != 0 || (NSUInteger)indexPath.row >= strongSelf->_items.count) return nil;
        WQItem *current = strongSelf->_items[(NSUInteger)indexPath.row];
        return [current.path isEqualToString:itemPath] ? current : nil;
    };
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *__unused suggested) {
        WQItem *current = currentItem();
        WQDirViewController *strongSelf = weakSelf;
        if (!current || !strongSelf) return nil;
        NSMutableArray *actions = [NSMutableArray new];
        if (current.isDir) {
            [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Share as ZIP (AirDrop…)") image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                WQItem *latest = currentItem();
                UITableViewCell *cell = [weakSelf.tableView cellForRowAtIndexPath:indexPath];
                if (latest && weakSelf) wq_share_folder(weakSelf, latest.path, nil, cell);
            }]];
        }
        if (!current.isDir && current.isRegular) {
            [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Share") image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                WQItem *latest = currentItem();
                UITableViewCell *cell = [weakSelf.tableView cellForRowAtIndexPath:indexPath];
                if (latest && weakSelf) wq_share(weakSelf, latest.path, cell);
            }]];
            NSString *original = wq_backup_original_path(current.path);
            if (original) {
                [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Restore to Original Location")
                                                       image:[UIImage systemImageNamed:@"arrow.uturn.backward"]
                                                  identifier:nil handler:^(UIAction *__unused a) {
                    WQItem *latest = currentItem();
                    if (latest && weakSelf) [weakSelf restoreBackup:latest.path to:original];
                }]];
            }
        }
        if (!current.isDir && current.isRegular) {
            BOOL ro = weakSelf.readOnly;
            [actions addObject:[UIMenu menuWithTitle:WQLocalizedNullable(@"Open As") image:[UIImage systemImageNamed:@"arrow.up.forward.app"] identifier:nil
                                             options:0 children:@[
                [UIAction actionWithTitle:WQLocalizedNullable(@"Plist Editor") image:[UIImage systemImageNamed:@"list.bullet.indent"] identifier:nil
                                  handler:^(UIAction *__unused a) { WQDirViewController *strongSelf = weakSelf; WQItem *latest = currentItem(); if (strongSelf && latest) wq_open_file(strongSelf.navigationController, latest.path, ro, WQOpenPlist); }],
                [UIAction actionWithTitle:WQLocalizedNullable(@"Text / Image") image:[UIImage systemImageNamed:@"doc.plaintext"] identifier:nil
                                  handler:^(UIAction *__unused a) { WQDirViewController *strongSelf = weakSelf; WQItem *latest = currentItem(); if (strongSelf && latest) wq_open_file(strongSelf.navigationController, latest.path, ro, WQOpenText); }],
                [UIAction actionWithTitle:WQLocalizedNullable(@"Hex Viewer") image:[UIImage systemImageNamed:@"number"] identifier:nil
                                  handler:^(UIAction *__unused a) { WQDirViewController *strongSelf = weakSelf; WQItem *latest = currentItem(); if (strongSelf && latest) wq_open_file(strongSelf.navigationController, latest.path, ro, WQOpenHex); }],
                [UIAction actionWithTitle:WQLocalizedNullable(@"SQLite Viewer") image:[UIImage systemImageNamed:@"tablecells"] identifier:nil
                                  handler:^(UIAction *__unused a) { WQDirViewController *strongSelf = weakSelf; WQItem *latest = currentItem(); if (strongSelf && latest) wq_open_file(strongSelf.navigationController, latest.path, ro, WQOpenSQLite); }],
                [UIAction actionWithTitle:WQLocalizedNullable(@"Media Player") image:[UIImage systemImageNamed:@"play.rectangle"] identifier:nil
                                  handler:^(UIAction *__unused a) { WQDirViewController *strongSelf = weakSelf; WQItem *latest = currentItem(); if (strongSelf && latest) wq_open_file(strongSelf.navigationController, latest.path, ro, WQOpenMedia); }],
                [UIAction actionWithTitle:WQLocalizedNullable(@"Custom Inspector…") image:[UIImage systemImageNamed:@"curlybraces"] identifier:nil
                                  handler:^(UIAction *__unused a) {
                    WQDirViewController *strongSelf = weakSelf; WQItem *latest = currentItem();
                    if (strongSelf && latest) wq_open_custom_inspector(strongSelf, latest.path, [strongSelf.tableView cellForRowAtIndexPath:indexPath]);
                }],
            ]]];
        }
        [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Copy Path") image:[UIImage systemImageNamed:@"doc.on.doc"]
                                          identifier:nil handler:^(UIAction *__unused a) {
            WQItem *latest = currentItem();
            if (latest) UIPasteboard.generalPasteboard.string = latest.path;
        }]];
        if (current.isDir) {
            // Same entry as the folder's own ⋯ menu makes, by canonical path.
            NSString *favoritePath = WQCanonicalVarPath(current.path);
            NSString *favoriteTitle = current.label ?: current.name;
            BOOL saved = wq_favorite_index(wq_favorites(), favoritePath) != NSNotFound;
            BOOL ro = weakSelf.readOnly;
            [actions addObject:[UIAction actionWithTitle:WQLocalized(saved ? @"Remove from Favorites" : @"Add to Favorites")
                                                   image:[UIImage systemImageNamed:saved ? @"star.slash" : @"star"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                wq_set_favorite(favoritePath, favoriteTitle, ro, !saved);
            }]];
        }
        // Inside an app's data container: let the Cache Cleaner empty this
        // folder or delete this file on request.
        if (!current.isLink && (current.isDir || current.isRegular) && WQCacheCustomRelativeForPath(current.path, NULL)) {
            NSDictionary *existing = wq_cache_custom_target_for_path(current.path);
            UIAction *cleaner = [UIAction actionWithTitle:WQLocalizedNullable(existing ? @"Remove from Cache Cleaner" : @"Add to Cache Cleaner")
                                                    image:[UIImage systemImageNamed:existing ? @"minus.circle" : @"sparkles"] identifier:nil
                                                  handler:^(UIAction *__unused a) {
                WQItem *latest = currentItem();
                if (latest && weakSelf) wq_toggle_cache_cleaner_target(weakSelf, latest.path, latest.isDir);
            }];
            [actions addObject:cleaner];
        }
        if (current.label) {
            [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Copy Identifier") image:[UIImage systemImageNamed:@"tag"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                WQItem *latest = currentItem();
                if (latest) UIPasteboard.generalPasteboard.string = latest.bundleID ?: latest.label;
            }]];
        }
        // App backups (AppBackups/<bundle id>[/<backup>]): restore through Apps,
        // which knows the installed app's container.
        NSString *backupParent = current.path.stringByDeletingLastPathComponent;
        NSString *restoreID = [backupParent isEqualToString:wq_app_backup_root()] ? current.name
            : [backupParent.stringByDeletingLastPathComponent isEqualToString:wq_app_backup_root()] ? backupParent.lastPathComponent : nil;
        if (current.isDir && restoreID.length) {
            [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Restore Backup…") image:[UIImage systemImageNamed:@"clock.arrow.circlepath"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                [weakSelf.navigationController pushViewController:[[WQAppsViewController alloc] initRestoringBundleID:restoreID]
                                                         animated:YES];
            }]];
        }
        if (current.isDir && wq_backup_unit_deletable(current.path) && wq_deleting_allowed()) {
            UIAction *remove = [UIAction actionWithTitle:WQLocalizedNullable(@"Delete Backup…") image:[UIImage systemImageNamed:@"trash"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                WQItem *latest = currentItem();
                if (latest) [weakSelf confirmDeleteBackup:latest];
            }];
            remove.attributes = UIMenuElementAttributesDestructive;
            [actions addObject:remove];
        }
        [actions addObject:[UIAction actionWithTitle:WQLocalized(@"Get Info") image:[UIImage systemImageNamed:@"info.circle"]
                                          identifier:nil handler:^(UIAction *__unused a) {
            WQItem *latest = currentItem();
            if (!latest) return;
            BOOL editable = [weakSelf canEditHere] && !latest.isLink && latest.identity;
            [weakSelf.navigationController pushViewController:[[WQInfoViewController alloc] initWithPath:latest.path editable:editable
                                                                                                identity:latest.identity]
                                                     animated:YES];
        }]];
        if (!current.isLink && (current.isRegular || current.isDir) && current.identity) {
            [actions addObject:[UIAction actionWithTitle:WQLocalized(@"Copy to Folder…") image:[UIImage systemImageNamed:@"doc.on.doc"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                WQItem *latest = currentItem();
                if (latest) [weakSelf startCopy:latest];
            }]];
        }
        if ([strongSelf canEditHere]) {
            if (!current.isLink && (current.isDir || current.isRegular)) {
                [actions addObject:[UIAction actionWithTitle:WQLocalized(@"Duplicate") image:[UIImage systemImageNamed:@"plus.square.on.square"]
                                                  identifier:nil handler:^(UIAction *__unused a) {
                    WQItem *latest = currentItem();
                    if (latest) [weakSelf duplicateItem:latest];
                }]];
            }
            if (!current.isDir && current.isRegular &&
                [current.name.pathExtension caseInsensitiveCompare:@"zip"] == NSOrderedSame) {
                [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Extract") image:[UIImage systemImageNamed:@"archivebox"]
                                                  identifier:nil handler:^(UIAction *__unused a) {
                    WQItem *latest = currentItem();
                    if (latest) [weakSelf extractZip:latest.path];
                }]];
            }
            [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Compress") image:[UIImage systemImageNamed:@"doc.zipper"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                WQItem *latest = currentItem();
                if (latest) [weakSelf compressPaths:@[latest.path]];
            }]];
            [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Move…") image:[UIImage systemImageNamed:@"folder"]
                                              identifier:nil handler:^(UIAction *__unused a) {
                WQItem *latest = currentItem();
                if (latest) [weakSelf startMove:@[latest.path] identities:@[latest.identity ?: wq_item_identity(latest.path) ?: (id)NSNull.null]];
            }]];
        }
        if (!strongSelf.readOnly && !strongSelf->_backupStorage) {
            [actions addObject:[UIAction actionWithTitle:WQLocalizedNullable(@"Rename") image:[UIImage systemImageNamed:@"pencil"]
                                              identifier:nil handler:^(UIAction *__unused a) { WQItem *latest = currentItem(); if (latest) [weakSelf promptRename:latest]; }]];
            UIAction *del = [UIAction actionWithTitle:WQLocalizedNullable(@"Delete") image:[UIImage systemImageNamed:@"trash"]
                                           identifier:nil handler:^(UIAction *__unused a) { WQItem *latest = currentItem(); if (latest) [weakSelf confirmDelete:latest]; }];
            del.attributes = UIMenuElementAttributesDestructive;
            if (wq_deleting_allowed()) [actions addObject:del];
        }
        return [UIMenu menuWithChildren:actions];
    }];
}

#pragma mark Actions

- (void)runIO:(BOOL (^)(NSString **error))work failure:(NSString *)failureTitle
{
    dispatch_async(wq_io(), ^{
        NSString *error = nil;
        BOOL ok = work(&error);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!ok) wq_alert(self, failureTitle, error ?: @"Unknown error");
            [self reload];
        });
    });
}

- (void)promptNewFolder
{
    UIAlertController *alert = wq_alert_controller(@"New Folder", WQVerbatim(_path), UIAlertControllerStyleAlert);
    [alert addTextFieldWithConfigurationHandler:^(UITextField *f) { f.placeholder = WQLocalizedNullable(@"Name"); }];
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    __weak UIAlertController *weakAlert = alert;   // the action belongs to the alert
    [alert addAction:wq_alert_action(@"Create", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        NSString *name = weakAlert.textFields.firstObject.text;
        if (name.length == 0 || [name containsString:@"/"]) return;
        NSString *path = [self->_path stringByAppendingPathComponent:name];
        [self runIO:^BOOL(NSString **error) { return wq_create_dir(path, error); } failure:WQLocalizedNullable(@"Cannot create folder")];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)renameSelectedFile
{
    NSString *path = [self selectedFilePaths].firstObject;
    if ([self selectedFilePaths].count != 1) return;
    WQItem *item = nil;
    for (WQItem *candidate in _all) if ([candidate.path isEqualToString:path]) { item = candidate; break; }
    if (!item) return;
    [self exitFileSelection];
    [self promptRename:item];
}

- (void)promptRename:(WQItem *)item
{
    UIAlertController *alert = wq_alert_controller(@"Rename", WQVerbatim(item.path), UIAlertControllerStyleAlert);
    [alert addTextFieldWithConfigurationHandler:^(UITextField *f) { f.text = item.name; }];
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    __weak UIAlertController *weakAlert = alert;   // the action belongs to the alert
    [alert addAction:wq_alert_action(@"Rename", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        NSString *name = weakAlert.textFields.firstObject.text;
        [self runIO:^BOOL(NSString **error) { return wq_rename_expecting(item.path, name, item.identity, error); } failure:WQLocalizedNullable(@"Cannot rename")];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmDeleteBackup:(WQItem *)item
{
    if (wq_refuse_if_deleting_off(self)) return;
    BOOL bundle = [item.path.stringByDeletingLastPathComponent isEqualToString:wq_app_backup_root()];
    NSString *message = bundle
        ? WQLocalizedFormat(@"%@\n\nThis removes every backup for this app. It cannot be undone.", item.path)
        : WQLocalizedFormat(@"%@\n\nThis removes the selected backup. It cannot be undone.", item.path);
    UIAlertController *alert = wq_alert_controller(@"Delete backup?", message, UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Delete", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
        [self runIO:^BOOL(NSString **error) { return wq_delete_backup(item.path, error); } failure:WQLocalizedNullable(@"Cannot delete backup")];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

// Folders and everything in them (and any files among `paths`): counted
// first, so the alert says how much goes, which of it is backed up (regular
// files) and which is not (links, pipes, sockets), and whether the count is
// complete. `identities` are the selected objects (NSNull when unknown).
- (void)confirmDeleteFolders:(NSArray<NSString *> *)paths identities:(NSArray *)identities
{
    if (wq_refuse_if_deleting_off(self)) return;
    for (NSString *path in paths) {
        if (wq_is_protected_folder(path)) {
            wq_alert(self, @"Cannot delete", WQVerbatim(WQLocalizedFormat(@"%@\n\nThis folder holds an app's or the system's data and can't be deleted here.", path)));
            return;
        }
    }
    // Counting only reads. On the shared I/O queue a large folder held up
    // every file open and tap until it was counted, with nothing to see, and
    // a second Delete queued a second count.
    if (_countingForDelete) return;
    _countingForDelete = YES;
    static dispatch_queue_t countQueue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        countQueue = dispatch_queue_create("wqfiles.delete-count", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    });
    dispatch_async(countQueue, ^{
        static const NSUInteger kLimit = 1000000;
        WQTreeCount total = { 0, 0, 0, WQTreeCountExact };
        for (NSString *path in paths) {
            if (total.regular + total.other >= kLimit) { total.state = MAX(total.state, WQTreeCountLimited); break; }
            WQTreeCount count = wq_tree_count(path, kLimit - total.regular - total.other);
            total.regular += count.regular; total.other += count.other; total.bytes += count.bytes;
            total.state = MAX(total.state, count.state);   // Unreadable outranks Limited
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_countingForDelete = NO;
            // The question belongs to the folder it was asked in: not shown
            // once the user has moved on (it would be refused anyway).
            if (!self.view.window || self.presentedViewController ||
                (self.navigationController && self.navigationController.topViewController != self)) {
                wq_log(@"delete: the question for %lu item(s) was not asked; the folder is no longer in front", (unsigned long)paths.count);
                return;
            }
            NSString *title = paths.count == 1 ? WQLocalizedFormat(@"Delete “%@”?", paths.firstObject.lastPathComponent)
                                               : WQLocalizedFormat(@"Delete %lu items?", (unsigned long)paths.count);
            NSMutableString *message = [WQLocalizedFormat(@"%lu files (%@) in total, including everything in the folders. Each file is copied to Backups first and can be restored from Recently Deleted.",
                                                          (unsigned long)total.regular, wq_size_text(total.bytes)) mutableCopy];
            if (total.other)
                [message appendFormat:@"\n\n%@", WQLocalizedFormat(@"%lu links or special files (pipes, sockets) are removed without a backup and can't be restored.",
                                                                    (unsigned long)total.other)];
            if (total.state == WQTreeCountLimited)
                [message appendFormat:@"\n\n%@", WQLocalizedFormat(@"Counting stopped at %lu items, so there may be more.", (unsigned long)kLimit)];
            else if (total.state == WQTreeCountUnreadable)
                [message appendFormat:@"\n\n%@", WQLocalized(@"Some folders or items could not be read, so these totals may be incomplete. Anything in them that is not a regular file is removed without a backup.")];
            UIAlertController *alert = wq_alert_controller(title, nil, UIAlertControllerStyleAlert);
            alert.message = message;
            [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
            [alert addAction:wq_alert_action(@"Delete", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
                [self deleteTrees:paths identities:identities total:total.regular + total.other];
            })];
            [self presentViewController:alert animated:YES completion:nil];
        });
    });
}

- (void)deleteTrees:(NSArray<NSString *> *)paths identities:(NSArray *)identities total:(NSUInteger)total
{
    WQScanCancellation *cancellation = [WQScanCancellation new];
    UIAlertController *hud = wq_alert_controller(@"Deleting…", @"Starting…", UIAlertControllerStyleAlert);
    [hud addAction:wq_alert_action(@"Stop", UIAlertActionStyleCancel, ^(UIAlertAction *__unused a) { [cancellation cancel]; })];
    [self presentViewController:hud animated:YES completion:nil];
    dispatch_async(wq_io(), ^{
        __block CFAbsoluteTime lastUpdate = 0;
        __block NSUInteger done = 0;
        NSString *error = nil;
        BOOL ok = YES;
        for (NSUInteger i = 0; i < paths.count; i++) {
            NSString *path = paths[i];
            NSUInteger before = done, deleted = 0;
            NSString *e = nil;
            ok = wq_delete_tree_expecting(path, wq_identity_at(identities, i), ^BOOL { return cancellation.isCancelled; }, ^(NSUInteger n) {
                NSUInteger now = before + n;
                CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
                if (t - lastUpdate < 0.2) return;
                lastUpdate = t;
                NSString *text = WQLocalizedFormat(@"%lu of %lu files", (unsigned long)now, (unsigned long)total);
                dispatch_async(dispatch_get_main_queue(), ^{ hud.message = text; });
            }, &deleted, NULL, &e);
            done += deleted;
            if (!ok) { error = e; break; }
        }
        BOOL stopped = cancellation.isCancelled;
        dispatch_async(dispatch_get_main_queue(), ^{
            void (^finish)(void) = ^{
                if (!ok && !stopped)
                    wq_alert(self, @"Not everything was deleted",
                             WQVerbatim(WQLocalizedFormat(@"%lu files were deleted (copies are in Backups), then:\n%@", (unsigned long)done, error ?: @"unknown error")));
                // Stopped part-way: say what is already gone (review DR-55).
                else if (stopped && done)
                    wq_alert(self, @"Stopped",
                             WQVerbatim(WQLocalizedFormat(@"Stopped after %lu files were deleted. Copies of deleted files are in Backups; the rest is still there.", (unsigned long)done)));
                [self reload];
            };
            wq_dismiss_hud(hud, finish);
        });
    });
}

- (void)confirmDelete:(WQItem *)item
{
    if (wq_refuse_if_deleting_off(self)) return;
    NSString *message;
    if (item.isLink) {
        message = WQLocalizedFormat(@"%@\n\nRemoves the symbolic link only; its target is not changed.", item.path);
    } else if (item.isDir) {
        if (wq_is_protected_folder(item.path)) {
            message = WQLocalizedFormat(@"%@\n\nOnly empty folders can be deleted.", item.path);
        } else {
            [self confirmDeleteFolders:@[item.path] identities:@[item.identity ?: wq_item_identity(item.path) ?: (id)NSNull.null]];
            return;
        }
    } else if (item.isRegular) {
        message = WQLocalizedFormat(@"%@\n\nA copy is kept in Backups.", item.path);
    } else {
        message = WQLocalizedFormat(@"%@\n\nThis special file is removed; no backup is kept.", item.path);
    }
    UIAlertController *alert = wq_alert_controller(WQVerbatim(WQLocalizedFormat(@"Delete \"%@\"?", item.name)), message, UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Delete", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
        [self runIO:^BOOL(NSString **error) { return wq_delete_expecting(item.path, item.identity, error); } failure:WQLocalizedNullable(@"Cannot delete")];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)restoreBackup:(NSString *)backup to:(NSString *)original
{
    NSString *message = wq_keep_before_restore()
        ? WQLocalizedFormat(@"Write this backup back to\n%@?\n\nIf a file is there now, it is backed up first.", original)
        : WQLocalizedFormat(@"Write this backup back to\n%@?\n\nIf a file is there now, it is backed up first and that backup is deleted after a successful restore (Keep Data Before Restore is off).", original);
    UIAlertController *alert = wq_alert_controller(@"Restore", message, UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Restore", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
        [self runIO:^BOOL(NSString **error) {
            struct stat st;
            NSMutableArray<NSString *> *units = [NSMutableArray new];
            if (!wq_stat(original, &st)) {
                if (!wq_create_file_from(original, backup, error)) return NO;
            } else {
                NSString *unit = nil;
                if (!wq_write_from_file_with_backup(original, backup, &unit, error)) return NO;
                if (unit) [units addObject:unit];
            }
            // An SQLite database: its live -wal/-shm would reopen the newer data.
            if (!wq_sqlite_restore_sidecars(original, backup, units, error)) return NO;
            // Keep Data Before Restore off: drop the copies of what was replaced.
            if (!wq_keep_before_restore()) {
                for (NSString *unit in units) {
                    NSString *discardError = nil;
                    if (wq_delete_backup(unit, &discardError))
                        wq_log(@"restore %@: removed the before-restore backup %@ (Keep Data Before Restore is off)",
                               original.lastPathComponent, unit.lastPathComponent);
                    else
                        wq_log(@"restore %@: couldn't remove the before-restore backup %@ (%@)",
                               original.lastPathComponent, unit.lastPathComponent, discardError);
                }
            }
            return YES;
        } failure:WQLocalizedNullable(@"Restore failed")];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)importFile
{
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
    picker.allowsMultipleSelection = YES;
    picker.delegate = self;
    _importingFolder = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)importFolder
{
    // Folders can't be handed over as a copy; the picker grants temporary
    // access to the folder itself, which is copied with everything inside.
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
    picker.allowsMultipleSelection = YES;
    picker.delegate = self;
    _importingFolder = YES;
    [self presentViewController:picker animated:YES completion:nil];
}

// A name in dir that nothing uses yet: "Name", "Name 2", … (keeps the extension).
static NSString *wq_free_name_in(NSString *dir, NSString *name, NSMutableSet<NSString *> *claimed)
{
    NSString *ext = name.pathExtension, *stem = name.stringByDeletingPathExtension;
    if (!stem.length) { stem = name; ext = @""; }
    for (NSUInteger n = 1; n < 10000; n++) {
        NSString *candidate = n == 1 ? name : [NSString stringWithFormat:@"%@ %lu", stem, (unsigned long)n];
        if (n > 1 && ext.length) candidate = [candidate stringByAppendingPathExtension:ext];
        struct stat st;
        if ([claimed containsObject:candidate.lowercaseString] ||
            wq_stat([dir stringByAppendingPathComponent:candidate], &st)) continue;
        [claimed addObject:candidate.lowercaseString];
        return candidate;
    }
    return nil;
}

// Shows a progress alert while work runs on the IO queue, then reports.
- (void)runBusy:(NSString *)title failure:(NSString *)failureTitle
           work:(BOOL (^)(NSString **error, NSString **note))work
{
    UIAlertController *hud = wq_alert_controller(title, @"Please wait…", UIAlertControllerStyleAlert);
    [self presentViewController:hud animated:YES completion:nil];
    dispatch_async(wq_io(), ^{
        NSString *error = nil, *note = nil;
        BOOL ok = work(&error, &note);
        dispatch_async(dispatch_get_main_queue(), ^{
            void (^finish)(void) = ^{
                if (!ok) wq_alert(self, failureTitle, error ?: @"Unknown error");
                else if (note) wq_alert(self, title, note);
                [self reload];
            };
            wq_dismiss_hud(hud, finish);
        });
    });
}

- (void)duplicateItem:(WQItem *)item
{
    if (![self canEditHere] || item.isLink || !(item.isRegular || item.isDir)) return;
    NSString *source = item.path;
    NSString *directory = source.stringByDeletingLastPathComponent;
    NSDictionary *identity = item.identity;
    BOOL isDirectory = item.isDir;
    [self runBusy:WQLocalized(@"Duplicating…") failure:WQLocalized(@"Copying failed.")
             work:^BOOL(NSString **error, NSString **__unused note) {
        if (!identity || ![identity isEqualToDictionary:wq_item_identity(source)]) {
            *error = WQLocalized(@"The item was moved, replaced or changed after it was selected. It was left as it is.");
            return NO;
        }
        // Reserve the original name even if it disappears after the identity check.
        NSMutableSet *claimed = [NSMutableSet setWithObject:source.lastPathComponent.lowercaseString];
        NSString *name = wq_free_name_in(directory, source.lastPathComponent, claimed);
        if (!name) { *error = WQLocalized(@"No free name in this folder"); return NO; }
        NSString *destination = [directory stringByAppendingPathComponent:name];
        return isDirectory ? wq_copy_tree_new(source, destination, nil, error)
                           : wq_create_file_from(destination, source, error);
    }];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    if (!urls.count) return;
    if (_importingFolder) { [self importFolders:urls]; return; }
    // One file: the existing flow, which offers to replace a file of the same name.
    if (urls.count == 1) { [self importSingleFile:urls.firstObject.path]; return; }
    // Several files: when some names are taken, one question for all of them
    // (issue #49): Replace All (each replaced file is backed up first, as for
    // a single file) or Keep Both ("Name 2.ext").
    NSString *dir = _path;
    NSArray<NSString *> *sources = [urls valueForKey:@"path"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary<NSString *, NSDictionary *> *conflicts = [NSMutableDictionary new];
        for (NSString *source in sources) {
            NSString *destination = [dir stringByAppendingPathComponent:source.lastPathComponent];
            conflicts[source] = wq_file_version(destination);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!conflicts.count) { [self importFiles:sources into:dir replacing:nil]; return; }
            UIAlertController *ask = wq_alert_controller(@"Replace existing files?",
                WQVerbatim(WQLocalizedFormat(@"%lu of the %lu files already exist here. Replace them (each is backed up first) or keep both?",
                                  (unsigned long)conflicts.count, (unsigned long)sources.count)), UIAlertControllerStyleAlert);
            [ask addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, ^(UIAlertAction *__unused a) {
                for (NSString *source in sources) [NSFileManager.defaultManager removeItemAtPath:source error:nil];
            })];
            [ask addAction:wq_alert_action(@"Keep Both", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
                [self importFiles:sources into:dir replacing:nil];
            })];
            [ask addAction:wq_alert_action(@"Replace All", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
                [self importFiles:sources into:dir replacing:conflicts];
            })];
            [self presentViewController:ask animated:YES completion:nil];
        });
    });
}

// Replace only the versions shown in the confirmation. Other files get a
// free name, including destinations that appeared after the preflight.
- (void)importFiles:(NSArray<NSString *> *)sources into:(NSString *)dir replacing:(NSDictionary<NSString *, NSDictionary *> *)versions
{
    [self runBusy:WQLocalized(@"Importing") failure:WQLocalizedNullable(@"Import failed") work:^BOOL(NSString **error, NSString **note) {
        NSMutableSet<NSString *> *claimed = [NSMutableSet new];
        NSUInteger done = 0, renamed = 0, replaced = 0;
        NSString *first = nil;
        // An imported SQLite database goes in before its -wal/-shm, which are
        // skipped when it fails: a -wal on top of another database corrupts it.
        NSMutableDictionary<NSString *, NSString *> *failedSets = [NSMutableDictionary new];
        // A database that got another name ("db 2.sqlite") takes its -wal/-shm
        // along: under their own names they would sit beside the database
        // that was already here, which then replays a foreign -wal.
        NSMutableDictionary<NSString *, NSString *> *movedSets = [NSMutableDictionary new];
        for (NSNumber *index in wq_sqlite_family_order(sources)) {
            NSString *source = sources[index.unsignedIntegerValue];
            NSString *e = nil;
            NSString *existing = [dir stringByAppendingPathComponent:source.lastPathComponent];
            NSDictionary *expected = versions[source];
            BOOL ok;
            NSString *name = source.lastPathComponent;
            NSString *set = wq_sqlite_family_base(name).lowercaseString;
            if (failedSets[set]) {
                e = wq_sqlite_family_skipped_text(failedSets[set]);
                ok = NO;
            } else if (WQSQLiteCompanionNameForMoved(name, set, movedSets[set])) {
                name = WQSQLiteCompanionNameForMoved(name, set, movedSets[set]);
                struct stat taken;
                if ([claimed containsObject:name.lowercaseString] || wq_stat([dir stringByAppendingPathComponent:name], &taken)) {
                    e = wq_sqlite_family_skipped_text(movedSets[set]);
                    ok = NO;
                } else {
                    [claimed addObject:name.lowercaseString];
                    ok = wq_create_file_from([dir stringByAppendingPathComponent:name], source, &e);
                    if (ok) renamed++;
                }
            } else if (expected && ![claimed containsObject:name.lowercaseString]) {
                ok = wq_write_from_file_if_unchanged(existing, source, expected, &e);
                [claimed addObject:name.lowercaseString];
                if (ok) replaced++;
            } else {
                name = wq_free_name_in(dir, source.lastPathComponent, claimed);
                ok = name && wq_create_file_from([dir stringByAppendingPathComponent:name], source, &e);
                if (ok && ![name isEqualToString:source.lastPathComponent]) {
                    renamed++;
                    if ([source.lastPathComponent.lowercaseString isEqualToString:set]) movedSets[set] = name;
                }
            }
            [NSFileManager.defaultManager removeItemAtPath:source error:nil];
            if (ok) done++;
            else {
                if (!failedSets[set]) failedSets[set] = name;
                if (!first) first = [NSString stringWithFormat:@"%@: %@", source.lastPathComponent, e ?: @"no free name"];
            }
        }
        wq_log(@"import: %lu of %lu files into %@ (%lu replaced, %lu renamed)", (unsigned long)done, (unsigned long)sources.count,
               dir, (unsigned long)replaced, (unsigned long)renamed);
        if (done < sources.count) {
            *error = WQLocalizedFormat(@"%lu of %lu files were imported.\n\n%@",
                      (unsigned long)done, (unsigned long)sources.count, first);
            return NO;
        }
        if (renamed) *note = WQLocalizedFormat(@"Imported %lu files. %lu had a name that was already taken and got a number added.",
                              (unsigned long)done, (unsigned long)renamed);
        return YES;
    }];
}

- (void)importFolders:(NSArray<NSURL *> *)urls
{
    NSString *dir = _path;
    [self runBusy:WQLocalized(@"Importing") failure:WQLocalizedNullable(@"Import failed") work:^BOOL(NSString **error, NSString **note) {
        NSMutableSet<NSString *> *claimed = [NSMutableSet new];
        NSMutableArray<NSString *> *renamed = [NSMutableArray new];
        for (NSURL *url in urls) {
            BOOL scoped = [url startAccessingSecurityScopedResource];
            NSString *name = wq_free_name_in(dir, url.lastPathComponent, claimed);
            __block BOOL ok = NO;
            __block NSString *e = nil;
            if (name) {
                NSString *dest = [dir stringByAppendingPathComponent:name];
                // A coordinated read makes cloud folders download first.
                NSError *coordError = nil;
                [[NSFileCoordinator new] coordinateReadingItemAtURL:url options:0 error:&coordError byAccessor:^(NSURL *readable) {
                    NSString *copyError = nil;
                    // All or nothing, never replacing an item that appeared meanwhile.
                    ok = wq_copy_tree_new(readable.path, dest, nil, &copyError);
                    e = copyError;
                }];
                if (coordError) e = e ?: coordError.localizedDescription;
            } else {
                e = WQLocalized(@"No free name in this folder");
            }
            if (scoped) [url stopAccessingSecurityScopedResource];
            wq_log(@"import folder: %@ -> %@/%@: %@", url.path, dir, name, ok ? @"OK" : e);
            if (!ok) { *error = [NSString stringWithFormat:@"%@: %@", url.lastPathComponent, e ?: WQLocalized(@"failed")]; return NO; }
            if (![name isEqualToString:url.lastPathComponent]) [renamed addObject:name];
        }
        if (renamed.count)
            *note = WQLocalizedFormat(@"A folder with the same name already existed, so the import is named %@.",
                     [renamed componentsJoinedByString:@", "]);
        return YES;
    }];
}

- (void)importSingleFile:(NSString *)source
{
    // The picker hands over a local copy (asCopy). It is streamed into place,
    // never read into memory, and the existence check runs off the main thread.
    NSString *dest = [_path stringByAppendingPathComponent:source.lastPathComponent];
    void (^cleanup)(void) = ^{ [NSFileManager.defaultManager removeItemAtPath:source error:nil]; };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct stat st;
        BOOL exists = wq_stat(dest, &st);
        // The version the user is asked about: a file that changes after the
        // question is refused rather than overwritten (as for several files).
        NSDictionary *confirmed = exists ? wq_file_version(dest) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!exists) {
                [self runIO:^BOOL(NSString **error) {
                    BOOL ok = wq_create_file_from(dest, source, error);
                    cleanup();
                    return ok;
                } failure:WQLocalizedNullable(@"Import failed")];
                return;
            }
            if (!confirmed) {
                // What is there can't be identified (it is no regular file,
                // or can't be read), so "replace the file you were asked
                // about" can't be kept. No Replace then, which wrote over
                // whatever was there: the import keeps both, or is dropped.
                UIAlertController *keep = wq_alert_controller(@"Replace existing file?",
                    WQVerbatim([NSString stringWithFormat:@"%@\n\n%@", dest, WQLocalized(@"The file can't be read.")]), UIAlertControllerStyleAlert);
                [keep addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, ^(UIAlertAction *__unused a) { cleanup(); })];
                [keep addAction:wq_alert_action(@"Keep Both", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
                    [self importFiles:@[source] into:dest.stringByDeletingLastPathComponent replacing:nil];
                })];
                [self presentViewController:keep animated:YES completion:nil];
                return;
            }
            UIAlertController *alert = wq_alert_controller(@"Replace existing file?", WQVerbatim(WQLocalizedFormat(@"%@ already exists. It is backed up before being replaced.", dest)), UIAlertControllerStyleAlert);
            [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, ^(UIAlertAction *__unused a) { cleanup(); })];
            [alert addAction:wq_alert_action(@"Replace", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
                [self runIO:^BOOL(NSString **error) {
                    BOOL ok = wq_write_from_file_if_unchanged(dest, source, confirmed, error);
                    cleanup();
                    return ok;
                } failure:WQLocalizedNullable(@"Import failed")];
            })];
            [self presentViewController:alert animated:YES completion:nil];
        });
    });
}

@end

#pragma mark - System groups

// The SystemGroup parent gets no token on 27.0.1, so it cannot be listed.
// Known container names are checked one by one (lstat works without access).
@interface WQSystemGroupsViewController : UITableViewController
@end

@implementation WQSystemGroupsViewController {
    NSArray<NSString *> *_names;
    BOOL _listed;
}

static NSString *const kSystemGroupRoot = @"/private/var/containers/Shared/SystemGroup";

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQLocalizedNullable(@"System Groups");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                           target:self action:@selector(tryName)];
    dispatch_async(wq_io(), ^{
        NSArray *listed = wq_list(kSystemGroupRoot, NULL);
        NSArray *names = listed;
        if (!names) {
            NSArray *known = @[
                @"systemgroup.com.apple.configurationprofiles", @"systemgroup.com.apple.mobilegestaltcache",
                @"systemgroup.com.apple.osanalytics", @"systemgroup.com.apple.lsd.iconscache",
                @"systemgroup.com.apple.lsd.identifiers", @"systemgroup.com.apple.ManagedSettings",
                @"systemgroup.com.apple.sharedpclogging", @"systemgroup.com.apple.media.shared.books",
                @"systemgroup.com.apple.nsurlstoragedresources", @"systemgroup.com.apple.pisco.suinfo",
                @"systemgroup.com.apple.icloud.findmydevice.managed", @"systemgroup.com.apple.mobilestoragemounter",
                @"systemgroup.com.apple.mobileactivationd", @"systemgroup.com.apple.sensorkit",
                @"systemgroup.com.apple.powerlog", @"systemgroup.com.apple.diagnosticextensionsd",
                @"systemgroup.com.apple.mediaanalysisd", @"systemgroup.com.apple.translationd",
                @"systemgroup.com.apple.chronod", @"systemgroup.com.apple.coreaudio",
                @"systemgroup.com.apple.ManagedConfiguration.ExternalTrust", @"systemgroup.com.apple.cfprefsd",
            ];
            NSMutableArray *found = [NSMutableArray new];
            for (NSString *name in known) {
                struct stat st;
                NSString *p = [kSystemGroupRoot stringByAppendingPathComponent:name];
                if (lstat(p.fileSystemRepresentation, &st) == 0) [found addObject:name];
            }
            names = found;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_listed = listed != nil;
            self->_names = [names sortedArrayUsingSelector:@selector(compare:)];
            [self.tableView reloadData];
        });
    });
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (!_names) return WQLocalized(@"Loading…");
    return _listed ? nil : WQLocalized(@"This folder cannot be listed on this iOS version. Known names that exist are shown; tap + to try another name.");
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_names.count; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"g"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"g"];
    UIListContentConfiguration *c = cell.defaultContentConfiguration;
    c.text = [_names[(NSUInteger)indexPath.row] stringByReplacingOccurrencesOfString:@"systemgroup." withString:@""];
    c.image = [UIImage systemImageNamed:@"folder.fill"];
    cell.contentConfiguration = c;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *name = _names[(NSUInteger)indexPath.row];
    [self.navigationController pushViewController:[[WQDirViewController alloc]
        initWithPath:[kSystemGroupRoot stringByAppendingPathComponent:name] title:nil] animated:YES];
}

- (void)tryName
{
    UIAlertController *alert = wq_alert_controller(@"Open System Group", nil, UIAlertControllerStyleAlert);
    [alert addTextFieldWithConfigurationHandler:^(UITextField *f) {
        f.text = @"systemgroup.com.apple.";
        f.autocapitalizationType = UITextAutocapitalizationTypeNone;
        f.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Open", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        NSString *name = alert.textFields.firstObject.text;
        if (name.length == 0 || [name containsString:@"/"]) return;
        NSString *path = [kSystemGroupRoot stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0) {
            wq_alert(self, @"Not found", WQVerbatim(path));
            return;
        }
        [self.navigationController pushViewController:[[WQDirViewController alloc] initWithPath:path title:nil] animated:YES];
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - Log

@interface WQLogViewController : UIViewController
@end

@implementation WQLogViewController {
    UITextView *_textView;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQLocalizedNullable(@"Log");
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _textView = [[UITextView alloc] initWithFrame:self.view.bounds];
    _textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textView.editable = NO;
    _textView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _textView.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    _textView.textAlignment = NSTextAlignmentLeft;   // log lines stay left to right
    [self.view addSubview:_textView];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                                                           target:self action:@selector(share:)];
}

// App version, device and iOS first, so a Log someone sends in says where it
// came from.
- (NSString *)fullLog
{
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    return WQLocalizedFormat(@"WQ Files %@ (%@)\n%@\n\n%@",
            info[@"CFBundleShortVersionString"] ?: @"?", wq_app_build_tag(), wq_device_line(), wq_log_text());
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    _textView.text = [self fullLog];
}

- (void)share:(UIBarButtonItem *)sender
{
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[[self fullLog]]
                                                                        applicationActivities:nil];
    share.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:share animated:YES completion:nil];
}

@end

#pragma mark - Touch trace (debug builds, #70)

// Built with WQ_EXTRA_CFLAGS=-DWQ_TOUCH_TRACE=1 only: every touch, the view it
// landed on and the screen around it go to the Log, to find what swallows
// taps on a reporter's device. Off (compiled out) in normal releases.
#ifndef WQ_TOUCH_TRACE
#define WQ_TOUCH_TRACE 0
#endif

#if WQ_TOUCH_TRACE
static void wq_trace(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void wq_trace(NSString *format, ...)
{
    static NSUInteger lines;
    if (++lines > 1500) return;
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    wq_log(@"trace: %@", line);
}

static NSString *wq_trace_rect(CGRect r)
{
    return [NSString stringWithFormat:@"(%.0f,%.0f %.0fx%.0f)", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

// A view as "Class(frame in window) < Parent < … @ ViewController".
static NSString *wq_trace_view(UIView *view)
{
    if (!view) return @"nil";
    NSMutableArray *chain = [NSMutableArray new];
    UIView *v = view;
    for (int i = 0; v && i < 6; i++, v = v.superview) [chain addObject:NSStringFromClass(v.class)];
    NSString *frame = view.window ? wq_trace_rect([view convertRect:view.bounds toView:nil]) : @"(no window)";
    UIResponder *r = view;
    while (r && ![r isKindOfClass:UIViewController.class]) r = r.nextResponder;
    return [NSString stringWithFormat:@"%@%@ @ %@", [chain componentsJoinedByString:@" < "], frame,
            r ? NSStringFromClass(r.class) : @"?"];
}

@interface WQTraceWindow : UIWindow
@end

@implementation WQTraceWindow
- (void)sendEvent:(UIEvent *)event
{
    if (event.type == UIEventTypeTouches) {
        for (UITouch *t in event.allTouches) {
            if (t.phase != UITouchPhaseBegan && t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled) continue;
            CGPoint p = [t locationInView:self];
            NSString *phase = t.phase == UITouchPhaseBegan ? @"down" : t.phase == UITouchPhaseEnded ? @"up" : @"cancelled";
            NSString *type = t.type == UITouchTypeDirect ? @"finger" : t.type == UITouchTypeIndirectPointer ? @"pointer" : @"other";
            wq_trace(@"touch %@ (%@) at (%.0f,%.0f) on %@", phase, type, p.x, p.y, wq_trace_view(t.view));
        }
    }
    [super sendEvent:event];
}
@end

// The navigation bar and anything of it reaching below its bottom edge.
static void wq_trace_navigation_bar(UINavigationController *nav, NSString *when)
{
    UINavigationBar *bar = nav.navigationBar;
    CGRect barFrame = [bar convertRect:bar.bounds toView:nil];
    wq_trace(@"%@: nav bar %@ top %@ depth %lu", when, wq_trace_rect(barFrame),
             NSStringFromClass(nav.topViewController.class), (unsigned long)nav.viewControllers.count);
    NSMutableArray *queue = [NSMutableArray arrayWithObject:bar];
    NSUInteger seen = 0;
    while (queue.count && seen < 400) {
        UIView *v = queue.firstObject; [queue removeObjectAtIndex:0]; seen++;
        for (UIView *sub in v.subviews) [queue addObject:sub];
        if (v == bar || v.hidden || v.alpha < 0.01 || !v.userInteractionEnabled) continue;
        CGRect f = [v convertRect:v.bounds toView:nil];
        if (CGRectGetMaxY(f) > CGRectGetMaxY(barFrame) + 1 && f.size.height > 1)
            wq_trace(@"%@: below the bar: %@", when, wq_trace_view(v));
    }
}
#endif

#pragma mark - Navigation

// Adds a Home button next to Back on screens two or more levels deep. Editors
// guard Back, Home and the interactive edge swipe through WQUnsavedEditing.
@interface WQNavigationController : UINavigationController <UINavigationControllerDelegate, UIGestureRecognizerDelegate>
- (void)goHome;
- (BOOL)wq_isOtherTab;
- (BOOL)wq_confirmLeavingEditorForHome;
@end

@implementation WQNavigationController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.delegate = self;
    self.interactivePopGestureRecognizer.delegate = self;
    if (!wq_prism_enabled()) return;
    self.navigationBar.prefersLargeTitles = YES;
    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithDefaultBackground];
    appearance.backgroundColor = [UIColor clearColor];
    appearance.shadowColor = [UIColor clearColor];
    self.navigationBar.standardAppearance = appearance;
    self.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationBar.compactAppearance = appearance;
    self.navigationBar.tintColor = wq_theme_accent();
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(themeChanged)
                                               name:WQThemeChangedNotification object:nil];
}

- (void)themeChanged
{
    self.navigationBar.tintColor = wq_theme_accent();   // a new object, so the bar redraws
}

- (void)navigationController:(UINavigationController *)nav willShowViewController:(UIViewController *)vc animated:(BOOL)animated
{
    BOOL toolbar = [vc isKindOfClass:WQDirViewController.class] && [(WQDirViewController *)vc wq_wantsToolbar];
    [nav setToolbarHidden:!toolbar animated:animated];
    NSUInteger depth = [nav.viewControllers indexOfObject:vc];
    static const NSInteger kHomeTag = 0x484f4d45;   // "HOME"
    NSArray<UIBarButtonItem *> *left = vc.navigationItem.leftBarButtonItems ?: @[];
    NSUInteger homeAt = [left indexOfObjectPassingTest:^BOOL(UIBarButtonItem *item, NSUInteger __unused i, BOOL *__unused stop) {
        return item.tag == kHomeTag;
    }];
    // On every screen above a tab's start, so it is always in the same place:
    // on iPhone the tab bar is hidden while browsing.
    if (depth == NSNotFound || depth < 1) {
        if (homeAt != NSNotFound) {
            NSMutableArray *kept = [left mutableCopy];
            [kept removeObjectAtIndex:homeAt];
            vc.navigationItem.leftBarButtonItems = kept.count ? kept : nil;
        }
        return;
    }
    if (homeAt != NSNotFound) return;
    // On iOS 15 an editor's own Back button (wq_set_back_action) is already
    // on the left: Home goes next to it. Any other left button stays alone.
    BOOL ownBack = left.count == 1 && left.firstObject.tag == kWQBackActionItemTag;
    if (left.count && !ownBack) return;
    UIBarButtonItem *home = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"house"]
                                                             style:UIBarButtonItemStylePlain target:self action:@selector(goHome)];
    home.tag = kHomeTag;
    home.accessibilityLabel = WQLocalizedNullable(@"Home");
    if (ownBack) {
        vc.navigationItem.leftBarButtonItems = @[left.firstObject, home];
    } else {
        // On the Home tab's first folder Back leads to the start screen too:
        // Home alone. Swiping back still works (gestureRecognizerShouldBegin).
        BOOL backIsHome = depth == 1 && !self.wq_isOtherTab;
        vc.navigationItem.hidesBackButton = backIsHome;
        vc.navigationItem.leftItemsSupplementBackButton = !backIsHome;
        vc.navigationItem.leftBarButtonItem = home;
    }
}

// On iOS 27 beta 5 / public beta 3 (24A5408d), the blurred band under the
// navigation bar (a ScrollEdgeEffectView) keeps the height of the screen it
// came back from — taller with a search field — and catches taps meant for the
// rows under it (#70: after a swipe back, the Backups tab's first row stopped
// responding). Release iOS doesn't do this. The band is decoration only, so
// it never gets touches; on release iOS that changes nothing. Its too-tall
// look on that beta stays: nothing public resets it.
static void wq_pass_through_edge_effects(UIView *root)
{
    if (!root) return;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    for (NSUInteger seen = 0; queue.count && seen < 600; seen++) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(v.class) containsString:@"ScrollEdgeEffect"]) {
            v.userInteractionEnabled = NO;
            continue;
        }
        [queue addObjectsFromArray:v.subviews];
    }
}

- (void)navigationController:(UINavigationController *)nav didShowViewController:(UIViewController *)vc animated:(BOOL)animated
{
    (void)animated;
    wq_pass_through_edge_effects(vc.view);
#if WQ_TOUCH_TRACE
    wq_trace_navigation_bar(nav, [NSString stringWithFormat:@"shown %@ \"%@\"", NSStringFromClass(vc.class), vc.title ?: @""]);
#else
    (void)nav;
#endif
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer
{
    if (gestureRecognizer != self.interactivePopGestureRecognizer) return YES;
    if (self.viewControllers.count <= 1) return NO;
    UIViewController<WQUnsavedEditing> *editor = (UIViewController<WQUnsavedEditing> *)self.topViewController;
    if (![editor conformsToProtocol:@protocol(WQUnsavedEditing)] || !editor.wq_needsLeaveConfirmation) return YES;
    __weak typeof(self) weakSelf = self;
    [editor confirmLeaveThen:^{ [weakSelf popViewControllerAnimated:YES]; }];
    return NO;
}

// Tapping the tab that is already selected pops to its first screen: with an
// editor holding unsaved changes on top, ask first, as Back and Home do.
- (BOOL)wq_confirmLeavingEditorForHome
{
    if (![self wq_editorToAskBeforeHomeSkipping:nil]) return NO;
    [self goHome];
    return YES;
}

// The screen nearest the top, above the first one, that has unsaved changes
// or a save under way. Not only the top one: a plist's or database's nested
// screens say "nothing to confirm", because Back from them keeps the edits
// with the screen below. Going Home removes that screen too.
- (UIViewController<WQUnsavedEditing> *)wq_editorToAskBeforeHomeSkipping:(NSHashTable *)asked
{
    UIViewController *root = self.viewControllers.firstObject;
    for (UIViewController *vc in self.viewControllers.reverseObjectEnumerator) {
        if (vc == root) break;
        if (![vc conformsToProtocol:@protocol(WQUnsavedEditing)] || [asked containsObject:vc]) continue;
        UIViewController<WQUnsavedEditing> *editor = (UIViewController<WQUnsavedEditing> *)vc;
        if (editor.wq_needsLeaveConfirmation) return editor;
    }
    return nil;
}

- (void)goHome
{
    [self wq_goHomeHavingAsked:[NSHashTable weakObjectsHashTable]];
}

// A tab other than Home (Apps, Clean, Backups): its own start is not Home.
- (BOOL)wq_isOtherTab
{
    UITabBarController *tabs = self.tabBarController;
    return tabs && tabs.viewControllers.count && tabs.viewControllers.firstObject != self;
}

// Each screen that has something to lose is brought to the front and asks,
// from the top down; Home happens once none is left. A screen is asked once,
// so one that still reports changes after "Discard" can't loop.
- (void)wq_goHomeHavingAsked:(NSHashTable *)asked
{
    UIViewController<WQUnsavedEditing> *editor = [self wq_editorToAskBeforeHomeSkipping:asked];
    if (!editor) {
        [self popToRootViewControllerAnimated:YES];
        // Apps, Clean and Backups: on to the Home tab, back at its start screen.
        UITabBarController *tabs = self.tabBarController;
        WQNavigationController *home = (WQNavigationController *)tabs.viewControllers.firstObject;
        if (self.wq_isOtherTab && [home isKindOfClass:WQNavigationController.class]) {
            tabs.selectedViewController = home;
            [home goHome];
        }
        return;
    }
    [asked addObject:editor];
    __weak typeof(self) weakSelf = self;
    void (^ask)(void) = ^{
        [editor confirmLeaveThen:^{ [weakSelf wq_goHomeHavingAsked:asked]; }];
    };
    if (self.topViewController == editor) { ask(); return; }
    // The screens above it hold no changes of their own: leaving them is what
    // Back does. Its question can only be shown once it is in front.
    [self popToViewController:editor animated:NO];
    dispatch_async(dispatch_get_main_queue(), ask);
}

@end

#pragma mark - Root

#pragma mark - Recently Deleted

// Backed-up files whose original is gone (WQTrash): view, restore to where
// they were, or delete them from Backups for good.
@interface WQRecentlyDeletedViewController : UITableViewController
@end

@implementation WQRecentlyDeletedViewController {
    NSArray<WQDeletedItem *> *_items;
    NSString *_problem;   // Backups could not be read (completely)
    NSDictionary<NSString *, NSString *> *_places;   // original path -> "App · folder"
    BOOL _loading;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQLocalizedNullable(@"Recently Deleted");
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(load) forControlEvents:UIControlEventValueChanged];
    [self load];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (_items) [self load];
}

// "App · Library/Preferences": the app owning the container, and the folder
// inside it.
static NSString *wq_deleted_place(NSString *original)
{
    NSArray<NSString *> *parts = original.stringByDeletingLastPathComponent.pathComponents;
    NSUInteger containersAt = [parts indexOfObject:@"Containers"];
    if (containersAt == NSNotFound) containersAt = [parts indexOfObject:@"containers"];
    if (containersAt != NSNotFound && parts.count > containersAt + 3) {
        NSString *container = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, containersAt + 4)]];
        NSString *bid = wq_container_label(container);
        NSString *app = wq_display_name(bid) ?: bid ?: container.lastPathComponent;
        NSArray *inside = [parts subarrayWithRange:NSMakeRange(containersAt + 4, parts.count - containersAt - 4)];
        return inside.count ? [NSString stringWithFormat:@"%@ · %@", app, [inside componentsJoinedByString:@"/"]] : app;
    }
    return original.stringByDeletingLastPathComponent;
}

- (void)load
{
    if (_loading) return;
    _loading = YES;
    if (!_items) [self.tableView reloadData];
    dispatch_async(wq_io(), ^{
        NSString *problem = nil;
        NSArray<WQDeletedItem *> *items = wq_recently_deleted_checked(&problem) ?: @[];
        NSMutableDictionary *places = [NSMutableDictionary new];
        for (WQDeletedItem *item in items) places[item.originalPath] = wq_deleted_place(item.originalPath);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_loading = NO;
            self->_items = items;
            self->_problem = problem;
            self->_places = places;
            [self.refreshControl endRefreshing];
            [self.tableView reloadData];
            [self updateButtons];
        });
    });
}

- (void)updateButtons
{
    if (!_items.count || !wq_deleting_allowed()) { self.navigationItem.rightBarButtonItem = nil; return; }
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Delete Backups…")
        style:UIBarButtonItemStylePlain target:self action:@selector(confirmDeleteAll)];
    self.navigationItem.rightBarButtonItem.tintColor = UIColor.systemRedColor;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return _items.count ? (NSInteger)_items.count : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    NSString *text = WQLocalized(@"Restore returns a file to its original location. Delete Backup removes the selected copy. Older copies may still be available.");
    return _problem && _items.count ? [NSString stringWithFormat:@"%@\n\n%@", _problem, text] : text;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"d"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"d"];
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    cell.accessoryType = UITableViewCellAccessoryNone;
    if (!_items.count) {
        c.text = !_items ? WQLocalized(@"Looking through Backups…") : _problem ?: WQLocalized(@"Nothing deleted");
        c.textProperties.color = UIColor.secondaryLabelColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        WQDeletedItem *item = _items[(NSUInteger)indexPath.row];
        c.text = item.originalPath.lastPathComponent;
        c.image = [UIImage systemImageNamed:@"doc"];
        NSString *when = [NSDateFormatter localizedStringFromDate:item.date dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
        c.secondaryText = [NSString stringWithFormat:@"%@\n%@ · %@", _places[item.originalPath] ?: @"", when, wq_size_text(item.size)];
        c.secondaryTextProperties.numberOfLines = 2;
        c.secondaryTextProperties.lineBreakMode = NSLineBreakByTruncatingMiddle;
        c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.contentConfiguration = c;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row >= _items.count) return;
    wq_open_file(self.navigationController, _items[(NSUInteger)indexPath.row].backupPath, YES, WQOpenAuto);
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ((NSUInteger)indexPath.row >= _items.count) return nil;
    WQDeletedItem *item = _items[(NSUInteger)indexPath.row];
    NSMutableArray *actions = [NSMutableArray new];
    if (wq_deleting_allowed()) {
        UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
            title:WQLocalizedNullable(@"Delete") handler:^(UIContextualAction *__unused a, UIView *__unused v, void (^done)(BOOL)) {
            done(NO);
            [self confirmDelete:@[item]];
        }];
        [actions addObject:del];
    }
    UIContextualAction *restore = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
        title:WQLocalizedNullable(@"Restore") handler:^(UIContextualAction *__unused a, UIView *__unused v, void (^done)(BOOL)) {
        done(NO);
        [self restore:item];
    }];
    restore.backgroundColor = UIColor.systemBlueColor;
    [actions addObject:restore];
    UISwipeActionsConfiguration *config = [UISwipeActionsConfiguration configurationWithActions:actions];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    if ((NSUInteger)indexPath.row >= _items.count) return nil;
    WQDeletedItem *item = _items[(NSUInteger)indexPath.row];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *__unused suggested) {
        NSMutableArray *actions = [NSMutableArray arrayWithObjects:
            [UIAction actionWithTitle:WQLocalizedNullable(@"Restore") image:[UIImage systemImageNamed:@"arrow.uturn.backward"]
                           identifier:nil handler:^(UIAction *__unused a) { [weakSelf restore:item]; }],
            [UIAction actionWithTitle:WQLocalizedNullable(@"Share") image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                           identifier:nil handler:^(UIAction *__unused a) {
                UITableViewCell *cell = [weakSelf.tableView cellForRowAtIndexPath:indexPath];
                if (weakSelf) wq_share(weakSelf, item.backupPath, cell);
            }],
            [UIAction actionWithTitle:WQLocalizedNullable(@"Copy Original Path") image:[UIImage systemImageNamed:@"doc.on.doc"]
                           identifier:nil handler:^(UIAction *__unused a) { UIPasteboard.generalPasteboard.string = item.originalPath; }],
            nil];
        if (wq_deleting_allowed()) {
            UIAction *del = [UIAction actionWithTitle:WQLocalizedNullable(@"Delete Backup…") image:[UIImage systemImageNamed:@"trash"]
                                           identifier:nil handler:^(UIAction *__unused a) { [weakSelf confirmDelete:@[item]]; }];
            del.attributes = UIMenuElementAttributesDestructive;
            [actions addObject:del];
        }
        return [UIMenu menuWithChildren:actions];
    }];
}

- (void)restore:(WQDeletedItem *)item
{
    UIAlertController *alert = wq_alert_controller(@"Restore", WQVerbatim(WQLocalizedFormat(@"Put %@ back in\n%@?",
        item.originalPath.lastPathComponent, item.originalPath.stringByDeletingLastPathComponent)), UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Restore", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        dispatch_async(wq_io(), ^{
            NSString *error = nil;
            BOOL ok = wq_restore_deleted(item, &error);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!ok) wq_alert(self, @"Restore failed", error ?: @"?");
                [self load];
            });
        });
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmDeleteAll { [self confirmDelete:_items]; }

// Deletes the backup units holding these files. A deleted folder's files
// share one unit, so the message says when more goes with it.
- (void)confirmDelete:(NSArray<WQDeletedItem *> *)items
{
    if (!items.count || !wq_deleting_allowed()) return;
    NSMutableOrderedSet<NSString *> *units = [NSMutableOrderedSet new];
    NSUInteger files = 0;
    for (WQDeletedItem *item in items) if (![units containsObject:item.unitPath]) { [units addObject:item.unitPath]; files += item.unitFileCount; }
    NSString *message = items.count == 1 && files == 1
        ? WQLocalizedFormat(@"This removes the selected backup of %@. Older copies may still be available.", items.firstObject.originalPath.lastPathComponent)
        : WQLocalizedFormat(@"This removes %lu backed-up files, including other files in the selected backups. Older copies may still be available.", (unsigned long)files);
    UIAlertController *alert = wq_alert_controller(@"Delete backup?", message, UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alert addAction:wq_alert_action(@"Delete", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
        NSArray *paths = units.array;
        dispatch_async(wq_io(), ^{
            NSMutableArray *failed = [NSMutableArray new];
            for (NSString *unit in paths) {
                NSString *error = nil;
                if (!wq_delete_backup(unit, &error)) [failed addObject:[NSString stringWithFormat:@"%@: %@", unit.lastPathComponent, error ?: @"?"]];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (failed.count) wq_alert(self, @"Not everything was deleted", [failed componentsJoinedByString:@"\n"]);
                [self load];
            });
        });
    })];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

@interface WQHealthViewController : UITableViewController
- (instancetype)initWithChecks:(NSArray<WQHealthCheck *> *)checks;
@property (nonatomic, copy, nullable) void (^onPassed)(NSArray<WQHealthCheck *> *checks);
@end

#define kWQLanguagePref WQLanguageDefaultsKey

// The language picked in WQ Files, or nil for the device's.
static NSString *wq_chosen_language(void)
{
    NSString *code = [NSUserDefaults.standardUserDefaults stringForKey:kWQLanguagePref];
    return code.length ? code : nil;
}

// Each language in its own name, so it can be found whatever is shown now.
static NSString *wq_language_name(NSString *code)
{
    if (!code.length) return WQLocalized(@"System Default");
    // A regional table (pt-BR) is named with its region: "Português (Brasil)".
    NSLocale *own = [NSLocale localeWithLocaleIdentifier:code];
    NSString *name = [code containsString:@"-"] && ![code isEqualToString:@"zh-Hans"]
        ? [own localizedStringForLocaleIdentifier:code] : [own localizedStringForLanguageCode:code];
    if ([code isEqualToString:@"zh-Hans"]) name = @"简体中文";
    return name.length ? [[name substringToIndex:1].uppercaseString stringByAppendingString:[name substringFromIndex:1]] : code;
}

// A flag for each shipped language, drawn as an image so the names line up.
// Languages are spoken in many countries; the flag is the usual pick for
// language menus (English: UK, Arabic: Saudi Arabia, Portuguese: Brazil as
// shipped). System Default gets a globe.
static UIImage *wq_language_flag(NSString *code)
{
    if (!code.length) {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightRegular];
        return [UIImage systemImageNamed:@"globe" withConfiguration:cfg];
    }
    static NSDictionary<NSString *, NSString *> *regions;
    static NSCache *images;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regions = @{ @"en": @"GB", @"de": @"DE", @"it": @"IT", @"es": @"ES", @"pt-BR": @"BR", @"pl": @"PL",
                     @"ru": @"RU", @"ko": @"KR", @"zh-Hans": @"CN", @"ar": @"SA", @"tr": @"TR", @"th": @"TH", @"vi": @"VN",
                     @"ja": @"JP", @"fr": @"FR", @"nl": @"NL", @"sv": @"SE", @"da": @"DK", @"nb": @"NO", @"fi": @"FI",
                     @"cs": @"CZ", @"sk": @"SK", @"hu": @"HU", @"ro": @"RO", @"el": @"GR", @"he": @"IL", @"uk": @"UA",
                     @"id": @"ID", @"ms": @"MY", @"hi": @"IN", @"bn": @"BD", @"ta": @"LK", @"ur": @"PK", @"fa": @"IR",
                     @"bg": @"BG", @"hr": @"HR", @"sr": @"RS", @"sl": @"SI", @"et": @"EE", @"lv": @"LV", @"lt": @"LT",
                     @"is": @"IS", @"ca": @"AD", @"fil": @"PH" };
        images = [NSCache new];
    });
    NSString *region = regions[code];
    if (!region) region = [[NSLocale localeWithLocaleIdentifier:code] objectForKey:NSLocaleCountryCode];
    if (region.length != 2) return nil;
    UIImage *cached = [images objectForKey:region];
    if (cached) return cached;
    // Regional indicator symbols: A = U+1F1E6.
    NSMutableString *flag = [NSMutableString new];
    for (NSUInteger i = 0; i < 2; i++) {
        UTF32Char scalar = 0x1F1E6 + ([region.uppercaseString characterAtIndex:i] - 'A');
        UTF32Char be = NSSwapHostIntToBig(scalar);
        [flag appendString:[[NSString alloc] initWithBytes:&be length:4 encoding:NSUTF32BigEndianStringEncoding]];
    }
    NSDictionary *attrs = @{ NSFontAttributeName: [UIFont systemFontOfSize:24] };
    CGSize size = [flag sizeWithAttributes:attrs];
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *__unused ctx) {
        [flag drawAtPoint:CGPointZero withAttributes:attrs];
    }];
    [images setObject:image forKey:region];
    return image;
}

// iOS only offers Settings → WQ Files → Language when the device has more
// than one preferred language, so WQ Files has its own list, built from the
// languages the app ships. The choice takes effect when WQ Files restarts:
// WQLocalized reads the picked language's table itself, and the AppleLanguages
// default makes iOS use it too (system buttons, right-to-left layout). Inside
// LiveContainer iOS doesn't apply that default, so the table is what counts
// (#77); main() then sets the layout direction.
@interface WQLanguageViewController : UITableViewController
@end

@implementation WQLanguageViewController {
    NSArray<NSString *> *_codes;
}

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        self.title = WQLocalized(@"Language");
        // localizations can name a language twice (the .lproj folder and the
        // CFBundleLocalizations entry, sometimes spelled differently): one
        // row per language.
        NSMutableArray *codes = [NSMutableArray new];
        NSMutableSet *seen = [NSMutableSet new];
        for (NSString *code in NSBundle.mainBundle.localizations) {
            NSString *canonical = [NSLocale canonicalLanguageIdentifierFromString:code];
            if ([code isEqualToString:@"Base"] || [seen containsObject:canonical]) continue;
            [seen addObject:canonical];
            [codes addObject:code];
        }
        [codes sortUsingComparator:^NSComparisonResult(NSString *x, NSString *y) {
            return [wq_language_name(x) localizedCaseInsensitiveCompare:wq_language_name(y)];
        }];
        _codes = codes;
    }
    return self;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return section == 0 ? 1 : (NSInteger)_codes.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return section == 1 ? WQLocalized(@"The new language is used the next time WQ Files starts.") : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"l"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"l"];
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    NSString *code = indexPath.section == 0 ? @"" : _codes[(NSUInteger)indexPath.row];
    c.text = wq_language_name(code);
    c.image = wq_language_flag(code);
    c.imageProperties.reservedLayoutSize = CGSizeMake(34, 0);
    if (!code.length) c.imageProperties.tintColor = UIColor.secondaryLabelColor;
    // Like iOS: each language in its own name, and in the one shown now.
    NSString *shownLanguage = WQLanguageInUse();
    if (code.length) {
        NSLocale *shown = [NSLocale localeWithLocaleIdentifier:shownLanguage];
        NSString *here = [code containsString:@"-"] && ![code isEqualToString:@"zh-Hans"]
            ? [shown localizedStringForLocaleIdentifier:code] : [shown localizedStringForLanguageCode:code];
        if (here.length && [here localizedCaseInsensitiveCompare:c.text] != NSOrderedSame) c.secondaryText = here;
    } else {
        NSString *device = [NSLocale preferredLanguages].firstObject;
        if (device.length) c.secondaryText = [[NSLocale localeWithLocaleIdentifier:shownLanguage] localizedStringForLanguageCode:device];
    }
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    cell.contentConfiguration = c;
    cell.accessoryType = [code isEqualToString:wq_chosen_language() ?: @""] ? UITableViewCellAccessoryCheckmark
                                                                          : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *code = indexPath.section == 0 ? @"" : _codes[(NSUInteger)indexPath.row];
    if ([code isEqualToString:wq_chosen_language() ?: @""]) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (code.length) {
        [defaults setObject:code forKey:kWQLanguagePref];
        [defaults setObject:@[code] forKey:@"AppleLanguages"];
    } else {
        [defaults removeObjectForKey:kWQLanguagePref];
        [defaults removeObjectForKey:@"AppleLanguages"];
    }
    [tableView reloadData];
    UIAlertController *restart = wq_alert_controller(@"Restart WQ Files",
        @"The new language is used the next time WQ Files starts.", UIAlertControllerStyleAlert);
    [restart addAction:wq_alert_action(@"Later", UIAlertActionStyleCancel, nil)];
    [restart addAction:wq_alert_action(@"Quit Now", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        [NSUserDefaults.standardUserDefaults synchronize];
        exit(0);
    })];
    [self presentViewController:restart animated:YES completion:nil];
}

@end

#pragma mark - Release notes (#75)

// The notes of every version are in the app (build.sh copies
// RELEASE_NOTES_<version>.md into ReleaseNotes), so they can be read offline.
static NSString *wq_release_notes_dir(void)
{
    return [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"ReleaseNotes"];
}

// Newest first; 0.9.10 comes after 0.9.9, and 0.9 before 0.9.1.
static NSArray<NSString *> *wq_release_note_versions(void)
{
    NSMutableArray<NSString *> *versions = [NSMutableArray new];
    NSString *prefix = @"RELEASE_NOTES_";
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:wq_release_notes_dir() error:nil] ?: @[]) {
        if (![name hasPrefix:prefix] || ![name.pathExtension isEqualToString:@"md"]) continue;
        NSString *version = [name.stringByDeletingPathExtension substringFromIndex:prefix.length];
        if (version.length) [versions addObject:version];
    }
    [versions sortUsingComparator:^NSComparisonResult(NSString *x, NSString *y) {
        return [y compare:x options:NSNumericSearch];
    }];
    return versions;
}

static NSString *wq_release_notes_text(NSString *version)
{
    NSString *file = [NSString stringWithFormat:@"RELEASE_NOTES_%@.md", version];
    return [NSString stringWithContentsOfFile:[wq_release_notes_dir() stringByAppendingPathComponent:file]
                                     encoding:NSUTF8StringEncoding error:nil];
}

// The sentence under the title that says what the version is about.
static NSString *wq_release_notes_summary(NSString *markdown)
{
    BOOL afterTitle = NO;
    for (NSString *raw in [markdown componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!afterTitle) { afterTitle = [line hasPrefix:@"# "]; continue; }
        if (!line.length) continue;
        if ([line hasPrefix:@"#"] || [line hasPrefix:@"-"] || [line hasPrefix:@">"]) return nil;
        NSAttributedString *plain = [[NSAttributedString alloc] initWithMarkdownString:line options:nil baseURL:nil error:nil];
        return plain.string.length ? plain.string : line;
    }
    return nil;
}

// One line's bold, code and links, in the given font.
static NSAttributedString *wq_release_notes_inline(NSString *text, UIFont *font, UIColor *color)
{
    NSAttributedStringMarkdownParsingOptions *options = [NSAttributedStringMarkdownParsingOptions new];
    options.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
    NSAttributedString *parsed = [[NSAttributedString alloc] initWithMarkdownString:text options:options baseURL:nil error:nil];
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] initWithString:parsed ? parsed.string : text
                                                                           attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color }];
    if (!parsed) return out;
    UIFontDescriptor *boldDescriptor = [font.fontDescriptor fontDescriptorWithSymbolicTraits:font.fontDescriptor.symbolicTraits | UIFontDescriptorTraitBold];
    UIFont *bold = boldDescriptor ? [UIFont fontWithDescriptor:boldDescriptor size:0] : font;
    UIFont *code = [UIFont monospacedSystemFontOfSize:font.pointSize * 0.92 weight:UIFontWeightRegular];
    [parsed enumerateAttributesInRange:NSMakeRange(0, parsed.length) options:0
                            usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs, NSRange range, BOOL *__unused stop) {
        NSUInteger intent = [attrs[NSInlinePresentationIntentAttributeName] unsignedIntegerValue];
        if (intent & NSInlinePresentationIntentCode) [out addAttribute:NSFontAttributeName value:code range:range];
        else if (intent & NSInlinePresentationIntentStronglyEmphasized) [out addAttribute:NSFontAttributeName value:bold range:range];
        NSURL *link = attrs[NSLinkAttributeName];
        if ([link isKindOfClass:NSURL.class] && ([link.scheme isEqualToString:@"https"] || [link.scheme isEqualToString:@"http"]))
            [out addAttribute:NSLinkAttributeName value:link range:range];
    }];
    return out;
}

// The notes are written for the GitHub release page: titles, bullets (two
// levels), the "> Requires" lines, bold, code and links. That much is shown
// as on the page; the notes are in English, so they stay left to right.
static NSAttributedString *wq_release_notes_attributed(NSString *markdown)
{
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    UIFont *body = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    for (NSString *raw in [markdown componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        // The IPA can't hold its own hash; that line belongs to the release page.
        if (!line.length || [line hasPrefix:@"SHA-256 of WQFiles.ipa"]) continue;
        NSUInteger indent = [raw rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet.invertedSet].location;
        UIFont *font = body;
        UIColor *color = UIColor.labelColor;
        NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
        style.baseWritingDirection = NSWritingDirectionLeftToRight;
        style.alignment = NSTextAlignmentLeft;
        style.paragraphSpacing = 8;
        NSString *bullet = nil;
        if ([line hasPrefix:@"### "]) {
            line = [line substringFromIndex:4];
            font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            UIFontDescriptor *d = [font.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold];
            if (d) font = [UIFont fontWithDescriptor:d size:0];
            style.paragraphSpacingBefore = 10;
        } else if ([line hasPrefix:@"## "]) {
            line = [line substringFromIndex:3];
            font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
            style.paragraphSpacingBefore = 14;
        } else if ([line hasPrefix:@"# "]) {
            line = [line substringFromIndex:2];
            font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
            UIFontDescriptor *d = [font.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold];
            if (d) font = [UIFont fontWithDescriptor:d size:0];
            style.paragraphSpacingBefore = 6;
        } else if ([line hasPrefix:@"> "]) {
            line = [line substringFromIndex:2];
            font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
            color = UIColor.secondaryLabelColor;
        } else if ([line hasPrefix:@"- "]) {
            line = [line substringFromIndex:2];
            BOOL nested = indent >= 2;
            bullet = nested ? @"◦" : @"•";
            CGFloat lead = nested ? 20 : 0;
            style.firstLineHeadIndent = lead;
            style.headIndent = lead + 16;
            style.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:lead + 16 options:@{}]];
            style.paragraphSpacing = 5;
        }
        NSMutableAttributedString *paragraph = [NSMutableAttributedString new];
        if (bullet)
            [paragraph appendAttributedString:[[NSAttributedString alloc] initWithString:[bullet stringByAppendingString:@"\t"]
                attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor }]];
        [paragraph appendAttributedString:wq_release_notes_inline(line, font, color)];
        [paragraph appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{ NSFontAttributeName: font }]];
        [paragraph addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(0, paragraph.length)];
        [out appendAttributedString:paragraph];
    }
    return out;
}

@interface WQReleaseNoteViewController : UIViewController
- (instancetype)initWithVersion:(NSString *)version;
@end

@implementation WQReleaseNoteViewController {
    NSString *_version;
}

- (instancetype)initWithVersion:(NSString *)version
{
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _version = [version copy];
        self.title = version;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UITextView *text = [[UITextView alloc] initWithFrame:self.view.bounds];
    text.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    text.editable = NO;
    text.backgroundColor = UIColor.clearColor;
    text.textContainerInset = UIEdgeInsetsMake(16, 14, 24, 14);
    text.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    text.attributedText = wq_release_notes_attributed(wq_release_notes_text(_version) ?: @"");
    [self.view addSubview:text];
}

@end

@interface WQReleaseNotesViewController : UITableViewController
@end

@implementation WQReleaseNotesViewController {
    NSArray<NSString *> *_versions;
    NSMutableDictionary<NSString *, NSString *> *_summaries;
}

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        self.title = WQLocalized(@"Release Notes");
        _versions = wq_release_note_versions();
        _summaries = [NSMutableDictionary new];
    }
    return self;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_versions.count; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"n"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"n"];
    NSString *version = _versions[(NSUInteger)indexPath.row];
    NSString *summary = _summaries[version];
    if (!summary) {
        summary = wq_release_notes_summary(wq_release_notes_text(version) ?: @"") ?: @"";
        _summaries[version] = summary;
    }
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    BOOL installed = [version isEqualToString:NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"]];
    c.text = installed ? [NSString stringWithFormat:@"%@ (%@)", version, WQLocalized(@"Installed")] : version;
    c.secondaryText = summary.length ? summary : nil;
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    c.secondaryTextProperties.numberOfLines = 3;
    cell.contentConfiguration = c;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self.navigationController pushViewController:[[WQReleaseNoteViewController alloc] initWithVersion:_versions[(NSUInteger)indexPath.row]]
                                         animated:YES];
}

@end

// A build without the notes (built by hand from a partial checkout) shows the
// release page instead of an empty list.
static void wq_open_release_notes(UINavigationController *nav)
{
    if (wq_release_note_versions().count) {
        [nav pushViewController:[WQReleaseNotesViewController new] animated:YES];
        return;
    }
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://github.com/kolbicz/WQFiles/releases"] options:@{} completionHandler:nil];
}

#pragma mark - Recent

// Opens a Recent entry: a folder in the browser, a file in its viewer. A
// missing item is taken off the list.
static void wq_open_recent(UIViewController *host, NSDictionary *entry)
{
    NSString *path = entry[@"path"], *title = entry[@"title"];
    BOOL readOnly = [entry[@"readOnly"] boolValue];
    __weak UIViewController *weakHost = host;
    dispatch_async(wq_io(), ^{
        struct stat st;
        BOOL exists = wq_stat(path, &st);
        BOOL directory = exists && S_ISDIR(st.st_mode);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *current = weakHost;
            if (!current) return;
            if (!exists) {
                wq_remove_recent(path);
                wq_alert(current, @"Not found", WQVerbatim(path));
                return;
            }
            if (directory) {
                WQDirViewController *folder = [[WQDirViewController alloc] initWithPath:path title:title];
                folder.readOnly = readOnly;
                [current.navigationController pushViewController:folder animated:YES];
            } else {
                wq_open_file(current.navigationController, path, readOnly, WQOpenAuto);
            }
        });
    });
}

static UIMenu *wq_recent_menu(NSDictionary *entry)
{
    NSString *path = entry[@"path"];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray new];
    if ([entry[@"dir"] boolValue] && wq_favorite_index(wq_favorites(), path) == NSNotFound) {
        [items addObject:[UIAction actionWithTitle:WQLocalized(@"Add to Favorites") image:[UIImage systemImageNamed:@"star"] identifier:nil
                                           handler:^(UIAction *__unused a) {
            wq_set_favorite(path, entry[@"title"], [entry[@"readOnly"] boolValue], YES);
            [NSNotificationCenter.defaultCenter postNotificationName:kWQRecentsChanged object:nil];
        }]];
    }
    [items addObject:[UIAction actionWithTitle:WQLocalized(@"Copy Path") image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil
                                       handler:^(UIAction *__unused a) { UIPasteboard.generalPasteboard.string = path; }]];
    [items addObject:[UIAction actionWithTitle:WQLocalized(@"Remove from Recent") image:[UIImage systemImageNamed:@"minus.circle"] identifier:nil
                                       handler:^(UIAction *__unused a) { wq_remove_recent(path); }]];
    UIAction *clear = [UIAction actionWithTitle:WQLocalized(@"Clear Recent") image:[UIImage systemImageNamed:@"clock.badge.xmark"] identifier:nil
                                        handler:^(UIAction *__unused a) { wq_save_recents(@[]); }];
    clear.attributes = UIMenuElementAttributesDestructive;
    [items addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[clear]]];
    return [UIMenu menuWithTitle:WQVerbatim(wq_recent_subtitle(entry)) children:items];
}

@interface WQRecentsViewController : UITableViewController
@end

@implementation WQRecentsViewController {
    NSArray<NSDictionary *> *_recents;
}

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) self.title = WQLocalized(@"Recent");
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    if (wq_prism_enabled()) {
        wq_prism_install_background(self);
        self.tableView.backgroundColor = UIColor.clearColor;
    }
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalized(@"Clear")
        style:UIBarButtonItemStylePlain target:self action:@selector(clear)];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:kWQRecentsChanged object:nil];
    [self reload];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)reload
{
    _recents = wq_recents();
    self.navigationItem.rightBarButtonItem.enabled = _recents.count > 0;
    [self.tableView reloadData];
}

- (void)clear
{
    wq_save_recents(@[]);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)_recents.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return _recents.count ? nil : WQLocalized(@"Folders and files you open show up here.");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSDictionary *entry = _recents[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"recent"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"recent"];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.text = WQVerbatim(entry[@"title"]);
    content.secondaryText = WQVerbatim(wq_recent_subtitle(entry));
    content.secondaryTextProperties.lineBreakMode = NSLineBreakByTruncatingMiddle;
    content.secondaryTextProperties.numberOfLines = 1;
    content.image = [UIImage systemImageNamed:[entry[@"dir"] boolValue] ? @"folder" : @"doc"];
    cell.contentConfiguration = content;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    wq_open_recent(self, _recents[(NSUInteger)indexPath.row]);
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    NSDictionary *entry = _recents[(NSUInteger)indexPath.row];
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *__unused suggested) {
        return wq_recent_menu(entry);
    }];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSString *path = _recents[(NSUInteger)indexPath.row][@"path"];
    UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
        title:WQLocalized(@"Remove from Recent") handler:^(UIContextualAction *__unused action, UIView *__unused view, void (^completion)(BOOL)) {
            wq_remove_recent(path);
            completion(YES);
        }];
    remove.backgroundColor = UIColor.systemGrayColor;
    UISwipeActionsConfiguration *config = [UISwipeActionsConfiguration configurationWithActions:@[remove]];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}

@end

// Clock button for the start screens: a dropdown with the recent folders and
// files (rebuilt each time it opens), Show All and Clear Recent. Keeps the
// start screen's height fixed however long the list gets.
static UIBarButtonItem *wq_recent_bar_button(UIViewController *host)
{
    __weak UIViewController *weakHost = host;
    UIDeferredMenuElement *items = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        NSArray<NSDictionary *> *recents = wq_recents();
        if (!recents.count) {
            UIAction *none = [UIAction actionWithTitle:WQLocalized(@"Folders and files you open show up here.") image:nil identifier:nil
                                               handler:^(UIAction *__unused a) {}];
            none.attributes = UIMenuElementAttributesDisabled;
            completion(@[none]);
            return;
        }
        NSMutableArray<UIMenuElement *> *list = [NSMutableArray new];
        for (NSDictionary *entry in recents) {
            BOOL directory = [entry[@"dir"] boolValue];
            UIAction *open = [UIAction actionWithTitle:WQVerbatim(entry[@"title"]) image:[UIImage systemImageNamed:directory ? @"folder" : @"doc"]
                                            identifier:nil handler:^(UIAction *__unused a) {
                UIViewController *current = weakHost;
                if (current) wq_open_recent(current, entry);
            }];
            open.subtitle = WQVerbatim(wq_recent_subtitle(entry));
            [list addObject:open];
        }
        UIAction *all = [UIAction actionWithTitle:WQLocalized(@"Show All") image:[UIImage systemImageNamed:@"list.bullet"] identifier:nil
                                          handler:^(UIAction *__unused a) {
            [weakHost.navigationController pushViewController:[WQRecentsViewController new] animated:YES];
        }];
        UIAction *clear = [UIAction actionWithTitle:WQLocalized(@"Clear Recent") image:[UIImage systemImageNamed:@"clock.badge.xmark"] identifier:nil
                                            handler:^(UIAction *__unused a) { wq_save_recents(@[]); }];
        clear.attributes = UIMenuElementAttributesDestructive;
        [list addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[all, clear]]];
        completion(list);
    }];
    UIBarButtonItem *button = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"clock.arrow.circlepath"]
                                                                menu:[UIMenu menuWithTitle:WQLocalized(@"Recent") children:@[items]]];
    button.accessibilityLabel = WQLocalized(@"Recent");
    return button;
}

@interface WQFavoritesViewController : UITableViewController
@end

@implementation WQFavoritesViewController {
    NSArray<NSDictionary *> *_favorites;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    self.title = WQLocalized(@"Favorites");
    [self reloadFavorites];
}

- (void)reloadFavorites
{
    _favorites = wq_favorites();
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)_favorites.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return _favorites.count ? nil : WQLocalized(@"Add a folder from its More menu.");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSDictionary *favorite = _favorites[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"favorite"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"favorite"];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.text = favorite[@"title"];
    content.secondaryText = favorite[@"path"];
    content.image = [UIImage systemImageNamed:@"star"];
    cell.contentConfiguration = content;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *favorite = _favorites[(NSUInteger)indexPath.row];
    NSString *path = favorite[@"path"];
    dispatch_async(wq_io(), ^{
        struct stat st;
        BOOL directory = wq_stat(path, &st) && S_ISDIR(st.st_mode);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.navigationController.topViewController != self) return;
            if (!directory) { wq_alert(self, @"Not found", WQVerbatim(path)); return; }
            WQDirViewController *folder = [[WQDirViewController alloc] initWithPath:path title:favorite[@"title"]];
            folder.readOnly = [favorite[@"readOnly"] boolValue];
            [self.navigationController pushViewController:folder animated:YES];
        });
    });
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSString *path = _favorites[(NSUInteger)indexPath.row][@"path"];
    UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
        title:WQLocalized(@"Remove from Favorites") handler:^(UIContextualAction *__unused action, UIView *__unused view, void (^completion)(BOOL)) {
            wq_set_favorite(path, nil, NO, NO);
            completion(YES);
            [self reloadFavorites];
        }];
    remove.backgroundColor = UIColor.systemGrayColor;
    UISwipeActionsConfiguration *config = [UISwipeActionsConfiguration configurationWithActions:@[remove]];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    if ((NSUInteger)indexPath.row >= _favorites.count) return nil;
    NSString *path = _favorites[(NSUInteger)indexPath.row][@"path"];
    if (![path isKindOfClass:NSString.class]) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *__unused suggested) {
        UIAction *copy = [UIAction actionWithTitle:WQLocalizedNullable(@"Copy Path") image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil
                                           handler:^(UIAction *__unused a) { UIPasteboard.generalPasteboard.string = path; }];
        UIAction *remove = [UIAction actionWithTitle:WQLocalized(@"Remove from Favorites") image:[UIImage systemImageNamed:@"star.slash"] identifier:nil
                                             handler:^(UIAction *__unused a) {
            wq_set_favorite(path, nil, NO, NO);
            [weakSelf reloadFavorites];
        }];
        remove.attributes = UIMenuElementAttributesDestructive;
        return [UIMenu menuWithChildren:@[copy, remove]];
    }];
}

@end

#pragma mark - WQ Prism UI

// ---------------------------------------------------------------------------
// WQ Prism: the first UIKit layer of the redesign. The data and safety logic
// stays in the existing controllers; these views only present it.
// ---------------------------------------------------------------------------

static NSArray<UIColor *> *WQPrismTone(NSString *tone)
{
    NSArray<UIColor *> *themed = wq_theme_tile_colors(tone ?: @"blue");
    if (themed.count == 2) return themed;
    if ([tone isEqualToString:@"violet"]) return @[[UIColor colorWithRed:0.71 green:0.61 blue:1.00 alpha:1], [UIColor colorWithRed:0.43 green:0.31 blue:0.91 alpha:1]];
    if ([tone isEqualToString:@"mint"])   return @[[UIColor colorWithRed:0.38 green:0.92 blue:0.80 alpha:1], [UIColor colorWithRed:0.04 green:0.67 blue:0.55 alpha:1]];
    if ([tone isEqualToString:@"amber"])  return @[[UIColor colorWithRed:1.00 green:0.84 blue:0.54 alpha:1], [UIColor colorWithRed:0.88 green:0.55 blue:0.09 alpha:1]];
    if ([tone isEqualToString:@"pink"])   return @[[UIColor colorWithRed:1.00 green:0.62 blue:0.80 alpha:1], [UIColor colorWithRed:0.87 green:0.23 blue:0.53 alpha:1]];
    if ([tone isEqualToString:@"sky"])    return @[[UIColor colorWithRed:0.54 green:0.85 blue:1.00 alpha:1], [UIColor colorWithRed:0.17 green:0.58 blue:0.91 alpha:1]];
    if ([tone isEqualToString:@"orange"]) return @[[UIColor colorWithRed:1.00 green:0.73 blue:0.49 alpha:1], [UIColor colorWithRed:0.89 green:0.42 blue:0.12 alpha:1]];
    if ([tone isEqualToString:@"indigo"]) return @[[UIColor colorWithRed:0.55 green:0.55 blue:1.00 alpha:1], [UIColor colorWithRed:0.26 green:0.25 blue:0.79 alpha:1]];
    if ([tone isEqualToString:@"gray"])   return @[[UIColor colorWithRed:0.67 green:0.71 blue:0.80 alpha:1], [UIColor colorWithRed:0.35 green:0.40 blue:0.49 alpha:1]];
    return @[[UIColor colorWithRed:0.50 green:0.65 blue:1.00 alpha:1], [UIColor colorWithRed:0.24 green:0.38 blue:0.90 alpha:1]];
}

@interface WQPrismGlassView : UIView
@property (nonatomic, readonly) UIView *contentView;
// Flow and Minimal Home: the hero drops the blur and uses its own color.
@property (nonatomic, strong, nullable) UIColor *plainBackground;
- (instancetype)initWithRadius:(CGFloat)radius;
@end

@implementation WQPrismGlassView {
    UIVisualEffectView *_effect;
}

- (void)themeChanged
{
    self.backgroundColor = _plainBackground ?: wq_theme_card() ?: [UIColor colorWithWhite:0.42 alpha:0.055];
}

- (void)setPlainBackground:(UIColor *)color
{
    _plainBackground = color;
    _effect.hidden = color != nil;
    [self themeChanged];
}

- (instancetype)initWithRadius:(CGFloat)radius
{
    if ((self = [super initWithFrame:CGRectZero])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.layer.cornerRadius = radius;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.backgroundColor = wq_theme_card() ?: [UIColor colorWithWhite:0.42 alpha:0.055];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(themeChanged)
                                                   name:WQThemeChangedNotification object:nil];

        _effect = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        _effect.translatesAutoresizingMaskIntoConstraints = NO;
        _effect.userInteractionEnabled = NO;
        [self addSubview:_effect];
        [NSLayoutConstraint activateConstraints:@[
            [_effect.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_effect.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_effect.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_effect.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];

        _contentView = [UIView new];
        _contentView.translatesAutoresizingMaskIntoConstraints = NO;
        _contentView.backgroundColor = [UIColor clearColor];
        [self addSubview:_contentView];
        [NSLayoutConstraint activateConstraints:@[
            [_contentView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_contentView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_contentView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_contentView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];
        [self updateBorder];
        if (@available(iOS 17.0, *))
            [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class, UITraitDisplayScale.class]
                               withAction:@selector(updateBorder)];
    }
    return self;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous
{
    [super traitCollectionDidChange:previous];
    if (previous && (previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle ||
                     previous.displayScale != self.traitCollection.displayScale)) [self updateBorder];
}

- (void)updateBorder
{
    BOOL dark = self.traitCollection.userInterfaceStyle != UIUserInterfaceStyleLight;
    CGFloat scale = self.traitCollection.displayScale;
    if (scale <= 0) scale = 3.0;
    self.layer.borderWidth = 1.0 / scale;
    self.layer.borderColor = [UIColor colorWithWhite:(dark ? 1.0 : 0.0) alpha:(dark ? 0.14 : 0.08)].CGColor;
}

@end

@interface WQPrismIconTile : UIView
- (instancetype)initWithSymbol:(NSString *)symbol tone:(NSString *)tone size:(CGFloat)size;
@end

@implementation WQPrismIconTile {
    CAGradientLayer *_gradient;
    UIImageView *_imageView;
    NSString *_tone;
}

- (void)themeChanged
{
    NSArray<UIColor *> *colors = WQPrismTone(_tone);
    _gradient.colors = @[(id)colors[0].CGColor, (id)colors[1].CGColor];
}

- (instancetype)initWithSymbol:(NSString *)symbol tone:(NSString *)tone size:(CGFloat)size
{
    if ((self = [super initWithFrame:CGRectZero])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.userInteractionEnabled = NO;
        self.layer.cornerRadius = size * 0.29;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        _tone = [tone copy];
        _gradient = [CAGradientLayer layer];
        _gradient.startPoint = CGPointMake(0.0, 0.0);
        _gradient.endPoint = CGPointMake(1.0, 1.0);
        [self.layer addSublayer:_gradient];
        [self themeChanged];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(themeChanged)
                                                   name:WQThemeChangedNotification object:nil];

        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size * 0.44
                                                                                         weight:UIImageSymbolWeightSemibold];
        _imageView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:cfg]];
        _imageView.translatesAutoresizingMaskIntoConstraints = NO;
        _imageView.tintColor = UIColor.whiteColor;
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        [self addSubview:_imageView];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:size],
            [self.heightAnchor constraintEqualToConstant:size],
            [_imageView.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_imageView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_imageView.widthAnchor constraintEqualToConstant:size * 0.60],
            [_imageView.heightAnchor constraintEqualToConstant:size * 0.60],
        ]];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    _gradient.frame = self.bounds;
}

@end

@interface WQPrismCardView : UIControl
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIButton *moreButton;
- (instancetype)initWithTitle:(NSString *)title
                         meta:(NSString *)meta
                       symbol:(NSString *)symbol
                         tone:(NSString *)tone
                      compact:(BOOL)compact;
@end

// Cap the brightness under white text, including for a custom Card Color.
static UIColor *WQCardShade(UIColor *color, CGFloat strength)
{
    CGFloat r = 0, g = 0, b = 0;
    [color getRed:&r green:&g blue:&b alpha:NULL];
    CGFloat luminanceBound = 0.2126 * r * r + 0.7152 * g * g + 0.0722 * b * b;
    CGFloat scale = strength * MIN(1, sqrt(0.14 / MAX(0.01, luminanceBound)));
    return [UIColor colorWithRed:r * scale green:g * scale blue:b * scale alpha:1];
}

// Flow's wave lines, for a w × h card (left to right; mirror for RTL).
static CGPathRef WQFlowWavesPath(CGFloat w, CGFloat h)
{
    UIBezierPath *lines = [UIBezierPath bezierPath];
    for (NSInteger i = 0; i < 14; i++) {
        [lines moveToPoint:CGPointMake(w * (0.40 + 0.018 * i), h * 1.28)];
        [lines addCurveToPoint:CGPointMake(w * (1.03 + 0.008 * i), -h * 0.23)
                 controlPoint1:CGPointMake(w * (0.79 + 0.008 * i), h * (1.02 - 0.07 * i))
                 controlPoint2:CGPointMake(w * (0.61 + 0.018 * i), h * (-0.49 + 0.07 * i))];
    }
    return lines.CGPath;
}

// Flow's card background, also used by the hero.
static UIColor *WQFlowCardBackground(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.085 green:0.12 blue:0.18 alpha:1]
                                                                : [UIColor colorWithWhite:0.99 alpha:1];
    }];
}

// Flow on a tall screen (iPad in portrait): taller cards, so Home fills the
// screen as the Default layout's cards do. Set by Home before it makes cards.
static BOOL gWQTallHome;

@implementation WQPrismCardView {
    WQHomeLayout _layout;
    UIImageView *_symbol;
    CAShapeLayer *_waves;
    CALayer *_separator;
    WQPrismGlassView *_glass;
    WQPrismIconTile *_icon;
    UIImageView *_chevron;
    CAGradientLayer *_tint;   // Colored Cards: the icon's color, fading across the card
    NSString *_tone;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous
{
    [super traitCollectionDidChange:previous];
    if (previous && previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle) [self updateTint];
}

- (void)configureHorizontalCard:(NSString *)symbol compact:(BOOL)compact
{
    BOOL flow = _layout == WQHomeLayoutFlow;
    BOOL toolButton = flow && compact;
    CGFloat iconSize = compact ? 22 : 26;
    BOOL minimalTool = !flow && compact;
    _symbol = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    _symbol.contentMode = UIViewContentModeScaleAspectFit;
    _symbol.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_symbol];
    _titleLabel.numberOfLines = 0;
    _titleLabel.adjustsFontSizeToFitWidth = NO;
    _metaLabel.hidden = toolButton;
    UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _metaLabel]];
    labels.axis = UILayoutConstraintAxisVertical;
    labels.spacing = 3;
    labels.userInteractionEnabled = NO;
    labels.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:labels];
    CGFloat inset = flow ? (compact ? 12 : 18) : 10;
    CGFloat trailing = compact ? (minimalTool ? 32 : 12) : 48;
    [NSLayoutConstraint activateConstraints:@[
        [_symbol.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:inset],
        [_symbol.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_symbol.widthAnchor constraintEqualToConstant:iconSize],
        [_symbol.heightAnchor constraintEqualToConstant:iconSize],
        [labels.leadingAnchor constraintEqualToAnchor:_symbol.trailingAnchor constant:12],
        [labels.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-trailing],
        [labels.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [labels.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor constant:12],
        [self.heightAnchor constraintGreaterThanOrEqualToConstant:flow ? (compact ? (gWQTallHome ? 76 : 52) : (gWQTallHome ? 132 : 86))
                                                                       : (gWQTallHome ? 88 : 68)],
    ]];
    if (_moreButton) {
        [NSLayoutConstraint activateConstraints:@[
            [_moreButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_moreButton.widthAnchor constraintEqualToConstant:44],
            [_moreButton.heightAnchor constraintEqualToConstant:44],
            flow ? [_moreButton.topAnchor constraintEqualToAnchor:self.topAnchor]
                 : [_moreButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    if (flow) {
        self.layer.cornerRadius = compact ? 14 : 18;
        self.layer.borderWidth = 0.5;
        self.clipsToBounds = YES;
        [self.layer insertSublayer:_tint atIndex:0];
        if (!compact) {
            _waves = [CAShapeLayer layer];
            _waves.fillColor = nil;
            _waves.lineWidth = 0.85;
            [_tint addSublayer:_waves];
        }
    } else {
        if (minimalTool) {
            _chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward"]];
            _chevron.tintColor = UIColor.secondaryLabelColor;
            _chevron.translatesAutoresizingMaskIntoConstraints = NO;
            _chevron.contentMode = UIViewContentModeScaleAspectFit;
            [self addSubview:_chevron];
            [NSLayoutConstraint activateConstraints:@[
                [_chevron.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
                [_chevron.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
                [_chevron.widthAnchor constraintEqualToConstant:12],
                [_chevron.heightAnchor constraintEqualToConstant:14],
            ]];
        }
        _separator = [CALayer layer];
        [self.layer addSublayer:_separator];
    }
}

- (void)updateHorizontalColors
{
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    BOOL colored = wq_colored_cards();
    UIColor *accent = [wq_theme_accent() resolvedColorWithTraitCollection:self.traitCollection];
    UIColor *picked = wq_card_color();
    UIColor *tone = picked ?: WQPrismTone(_tone)[dark ? 0 : 1];
    _moreButton.tintColor = UIColor.secondaryLabelColor;
    UIColor *iconColor = _waves ? tone : (picked ?: accent);
    _symbol.tintColor = _moreButton && colored ? iconColor : UIColor.labelColor;
    UIColor *edge = [UIColor colorWithWhite:dark ? 1 : 0 alpha:0.14];
    _separator.backgroundColor = edge.CGColor;
    if (_layout != WQHomeLayoutFlow) return;
    self.layer.borderColor = edge.CGColor;
    self.backgroundColor = WQFlowCardBackground();
    _tint.hidden = !_waves || !colored;
    _tint.colors = @[(id)[tone colorWithAlphaComponent:0.02].CGColor,
                     (id)[tone colorWithAlphaComponent:dark ? 0.28 : 0.16].CGColor];
    _waves.strokeColor = [tone colorWithAlphaComponent:dark ? 0.38 : 0.30].CGColor;
}

- (void)layoutWaves
{
    CGFloat w = CGRectGetWidth(self.bounds), h = CGRectGetHeight(self.bounds);
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _tint.startPoint = CGPointMake(rtl ? 1 : 0, 0.5);
    _tint.endPoint = CGPointMake(rtl ? 0 : 1, 0.5);
    if (CGSizeEqualToSize(_waves.bounds.size, self.bounds.size) && _waves.path &&
        (_waves.transform.m11 < 0) == rtl) return;
    _waves.bounds = self.bounds;
    _waves.position = CGPointMake(w / 2, h / 2);
    _waves.transform = CATransform3DMakeScale(rtl ? -1 : 1, 1, 1);
    _waves.path = WQFlowWavesPath(w, h);
}

- (void)updateTint
{
    if (_layout != WQHomeLayoutDefault) {
        [self updateHorizontalColors];
        return;
    }
    _tint.hidden = !wq_colored_cards();
    BOOL vivid = !_tint.hidden && wq_active_theme().vividCards;
    _titleLabel.textColor = vivid ? UIColor.whiteColor : UIColor.labelColor;
    _metaLabel.textColor = vivid ? [UIColor colorWithWhite:1 alpha:0.94] : UIColor.secondaryLabelColor;
    _moreButton.tintColor = vivid ? UIColor.whiteColor : UIColor.tertiaryLabelColor;
    _moreButton.backgroundColor = vivid ? [UIColor colorWithWhite:0 alpha:0.34] : UIColor.clearColor;
    _moreButton.layer.cornerRadius = vivid ? 15 : 0;
    _chevron.tintColor = vivid ? [UIColor colorWithWhite:1 alpha:0.85] : UIColor.quaternaryLabelColor;
    if (_tint.hidden) return;
    UIColor *picked = wq_card_color();
    NSArray<UIColor *> *colors = picked ? @[picked, picked] : WQPrismTone(_tone);
    if (vivid) {
        // Place the brightest color opposite the text, mirroring for RTL.
        BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
        _tint.startPoint = CGPointMake(rtl ? 1 : 0, 1);
        _tint.endPoint = CGPointMake(rtl ? 0 : 1, 0);
        _tint.locations = @[@0, @0.56, @1];
        _tint.colors = @[(id)WQCardShade(colors[1], 0.69).CGColor,
                         (id)WQCardShade(colors[1], 1).CGColor,
                         (id)[colors[0] colorWithAlphaComponent:1].CGColor];
        return;
    }
    _tint.startPoint = CGPointMake(0, 0);
    _tint.endPoint = CGPointMake(1, 1);
    _tint.locations = @[@0, @0.45, @1];
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    _tint.colors = @[(id)[colors[1] colorWithAlphaComponent:dark ? 0.34 : 0.22].CGColor,
                     (id)[colors[0] colorWithAlphaComponent:dark ? 0.12 : 0.08].CGColor,
                     (id)UIColor.clearColor.CGColor];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _tint.frame = self.bounds;
    if (_waves) [self layoutWaves];
    if (_separator) _separator.frame = CGRectMake(0, CGRectGetHeight(self.bounds) - 0.5, CGRectGetWidth(self.bounds), 0.5);
    [CATransaction commit];
}

- (instancetype)initWithTitle:(NSString *)title
                         meta:(NSString *)meta
                       symbol:(NSString *)symbol
                         tone:(NSString *)tone
                      compact:(BOOL)compact
{
    if ((self = [super initWithFrame:CGRectZero])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.layer.cornerRadius = compact ? 20 : 24;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        _layout = wq_home_layout();
        _tone = [tone copy];
        _tint = [CAGradientLayer layer];
        if (_layout == WQHomeLayoutDefault) {
            _glass = [[WQPrismGlassView alloc] initWithRadius:compact ? 20 : 24];
            _glass.userInteractionEnabled = NO;
            [self addSubview:_glass];
            [NSLayoutConstraint activateConstraints:@[
                [_glass.topAnchor constraintEqualToAnchor:self.topAnchor],
                [_glass.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
                [_glass.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
                [_glass.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            ]];
            _tint.cornerRadius = compact ? 20 : 24;
            _tint.cornerCurve = kCACornerCurveContinuous;
            [_glass.layer addSublayer:_tint];   // over the blur, under the content
        }
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateTint)
                                                   name:WQThemeChangedNotification object:nil];
        if (@available(iOS 17.0, *))
            [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(updateTint)];

        if (_layout == WQHomeLayoutDefault) {
            _icon = [[WQPrismIconTile alloc] initWithSymbol:symbol tone:tone size:compact ? 30 : 36];
            [self addSubview:_icon];
        }
        CGFloat titleSize = compact ? 13 : 15;
        CGFloat metaSize = compact ? 9.5 : 10.5;
        if (_layout != WQHomeLayoutDefault) {
            titleSize = compact && _layout == WQHomeLayoutFlow ? 14 : 16;
            metaSize = _layout == WQHomeLayoutMinimal ? 13 : 12;
        }
        UIFont *titleFont = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
            scaledFontForFont:[UIFont systemFontOfSize:titleSize weight:UIFontWeightSemibold]];
        UIFont *metaFont = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
            scaledFontForFont:[UIFont systemFontOfSize:metaSize weight:UIFontWeightRegular]];

        _titleLabel = [UILabel new];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = titleFont;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.text = title;
        _titleLabel.numberOfLines = compact ? 2 : 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.8;
        _titleLabel.userInteractionEnabled = NO;
        if (_layout == WQHomeLayoutDefault) [self addSubview:_titleLabel];

        _metaLabel = [UILabel new];
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _metaLabel.font = metaFont;
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.textColor = UIColor.secondaryLabelColor;
        _metaLabel.text = meta;
        _metaLabel.numberOfLines = 1;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _metaLabel.userInteractionEnabled = NO;
        if (_layout == WQHomeLayoutDefault) [self addSubview:_metaLabel];

        if (!compact) {
            _moreButton = [UIButton buttonWithType:UIButtonTypeSystem];
            _moreButton.translatesAutoresizingMaskIntoConstraints = NO;
            [_moreButton setImage:[UIImage systemImageNamed:@"ellipsis"] forState:UIControlStateNormal];
            _moreButton.tintColor = UIColor.tertiaryLabelColor;
            _moreButton.showsMenuAsPrimaryAction = YES;
            _moreButton.accessibilityLabel = WQLocalizedNullable(@"More");
            [self addSubview:_moreButton];

            if (_layout == WQHomeLayoutDefault) {
                _chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
                _chevron.translatesAutoresizingMaskIntoConstraints = NO;
                _chevron.tintColor = UIColor.quaternaryLabelColor;
                _chevron.image = [_chevron.image imageFlippedForRightToLeftLayoutDirection];
                _chevron.userInteractionEnabled = NO;
                [self addSubview:_chevron];
            }
        }

        if (_layout == WQHomeLayoutDefault) {
            CGFloat top = compact ? 10.0 : 13.0;
            CGFloat side = compact ? 11.0 : 13.0;
            [NSLayoutConstraint activateConstraints:@[
                [_icon.topAnchor constraintEqualToAnchor:self.topAnchor constant:top],
                [_icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:side],
                [_titleLabel.topAnchor constraintEqualToAnchor:_icon.bottomAnchor constant:(compact ? 8 : 11)],
                [_titleLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:side],
                [_titleLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-side],
                [_metaLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
                [_metaLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:side],
                [_metaLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-side],
                [self.heightAnchor constraintGreaterThanOrEqualToConstant:(compact ? 104 : 140)],
                [self.bottomAnchor constraintGreaterThanOrEqualToAnchor:_metaLabel.bottomAnchor constant:(compact ? 10 : 13)],
            ]];
            if (_moreButton) {
                [NSLayoutConstraint activateConstraints:@[
                    [_moreButton.topAnchor constraintEqualToAnchor:self.topAnchor constant:5],
                    [_moreButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-5],
                    [_moreButton.widthAnchor constraintEqualToConstant:30],
                    [_moreButton.heightAnchor constraintEqualToConstant:30],
                    [_chevron.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-13],
                    [_chevron.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
                    [_chevron.widthAnchor constraintEqualToConstant:11],
                    [_chevron.heightAnchor constraintEqualToConstant:11],
                ]];
            }
        } else {
            [self configureHorizontalCard:symbol compact:compact];
        }
        [self updateTint];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityLabel = meta.length ? [NSString stringWithFormat:@"%@, %@", title, meta] : title;
    }
    return self;
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.16 animations:^{
        self.alpha = highlighted ? 0.82 : 1.0;
        self.transform = highlighted ? CGAffineTransformMakeScale(0.985, 0.985) : CGAffineTransformIdentity;
    }];
}

@end

static NSAttributedString *WQPrismButtonTitle(NSString *title)
{
    return [[NSAttributedString alloc] initWithString:title
        attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold]}];
}

// Who found the two ways in. Names and handles, so the line reads the same in
// every language.
static NSString *wq_credit_line(void)
{
    return WQLocalized(@"Sandbox escapes: worse_query by @forcequitOS and hotd0g by @lost_fnm");
}

// The credit under the start screens: two people now, so tapping it offers both.
static UIButton *wq_credit_button(UIButtonConfiguration *configuration)
{
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    UIAction *(^link)(NSString *, NSString *) = ^UIAction *(NSString *title, NSString *handle) {
        return [UIAction actionWithTitle:title image:[UIImage systemImageNamed:@"at"] identifier:nil handler:^(UIAction *__unused a) {
            NSURL *url = [NSURL URLWithString:[@"https://x.com/" stringByAppendingString:handle]];
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        }];
    };
    button.menu = [UIMenu menuWithChildren:@[link(@"worse_query: @forcequitOS", @"forcequitOS"),
                                             link(@"hotd0g: @lost_fnm", @"lost_fnm")]];
    button.showsMenuAsPrimaryAction = YES;
    button.titleLabel.numberOfLines = 0;
    return button;
}

static UIView *WQPrismSectionHeaderView(NSString *title, NSString *detail)
{
    UILabel *label = [UILabel new];
    label.text = title;
    UIFontDescriptor *heading = [[UIFontDescriptor preferredFontDescriptorWithTextStyle:UIFontTextStyleTitle3]
        fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold];
    label.font = [UIFont fontWithDescriptor:heading size:0];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = UIColor.labelColor;
    label.numberOfLines = 1;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8;
    if (detail.length) {
        UILabel *right = [UILabel new];
        right.text = detail;
        right.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
        right.textColor = UIColor.tertiaryLabelColor;
        right.textAlignment = NSTextAlignmentNatural;
        [row addArrangedSubview:right];
    }
    return row;
}

// Set once the startup check ran (in either design), so switching designs
// doesn't run it again or reopen the last folder.
// Check for Updates, for both start screens: at most every 12 hours, one
// request for the public source.json on GitHub (no data about the device is
// sent). `show` runs on the main thread with a version newer than this one:
// at once for one found earlier, and again when the request finds one.
static void wq_check_for_update(void (^show)(NSString *version))
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults boolForKey:kWQUpdateCheckOffPref]) return;
    NSDate *last = [defaults objectForKey:kWQUpdateCheckedPref];
    NSString *known = [defaults stringForKey:@"WQUpdateAvailable"];
    NSString *mine = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"0";
    BOOL knownNewer = WQVersionIsNewer(known, mine);
    if (knownNewer) show(known);
    // The banner names a version. While it is up, ask again each time the
    // start screen loads (five minutes apart at most, which is how long
    // GitHub's own cache holds the file): a newer release may be out, and
    // the banner would go on naming the one found last time.
    NSTimeInterval interval = knownNewer ? 5 * 60 : 12 * 3600;
    if ([last isKindOfClass:NSDate.class] && -last.timeIntervalSinceNow < interval) return;
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 15;
    config.HTTPCookieStorage = nil;
    NSURL *url = [NSURL URLWithString:@"https://raw.githubusercontent.com/kolbicz/WQFiles/main/source.json"];
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;   // never an answer kept from before
    config.URLCache = nil;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    [[session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (error || status != 200 || data.length > 1024 * 1024) {
            wq_log(@"update check: failed (%@)", error.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)status]);
            return;
        }
        NSString *version = WQUpdateVersionInSource(data);
        if (!version) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [defaults setObject:NSDate.date forKey:kWQUpdateCheckedPref];
            [defaults setObject:version forKey:@"WQUpdateAvailable"];
            BOOL newer = WQVersionIsNewer(version, mine);
            wq_log(@"update check: latest %@, this is %@%@", version, mine, newer ? @" (update available)" : @"");
            if (newer) show(version);
        });
    }] resume];
    [session finishTasksAndInvalidate];   // or the session lives until the app quits
}

// Shared by both start screens (new design in a tab bar, classic without).

// Whether the start screen is in front with nothing over it, so an alert or
// a pushed folder lands where the user is looking.
static BOOL wq_start_screen_can_present(UIViewController *screen)
{
    if (!screen.view.window) return NO;
    if (screen.tabBarController && screen.tabBarController.selectedViewController != screen.navigationController) return NO;
    if (screen.navigationController && screen.navigationController.topViewController != screen) return NO;
    UIViewController *host = screen.tabBarController ?: screen.navigationController ?: screen;
    if (host.presentedViewController) return NO;
    return UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}

// Each set of warnings once per build, so the same notice doesn't repeat on
// every launch. YES when the notice is shown; `then` runs after its OK.
static BOOL wq_start_screen_show_warnings(UIViewController *screen, NSArray<WQHealthCheck *> *checks, void (^then)(void))
{
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    for (WQHealthCheck *c in checks)
        if (c.state == WQHealthWarning) [lines addObject:[NSString stringWithFormat:@"%@: %@", c.title, c.detail]];
    NSString *text = [lines componentsJoinedByString:@"\n\n"];
    NSString *key = [NSString stringWithFormat:@"%@|%@", NSBundle.mainBundle.infoDictionary[@"CFBundleVersion"], text];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([[defaults stringForKey:@"WQHealthWarned"] isEqualToString:key]) return NO;
    [defaults setObject:key forKey:@"WQHealthWarned"];
    UIAlertController *alert = wq_alert_controller(@"Not everything works here", text, UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"OK", UIAlertActionStyleCancel, ^(UIAlertAction *__unused a) { if (then) then(); })];
    UIViewController *host = screen.tabBarController ?: screen.navigationController ?: screen;
    while (host.presentedViewController) host = host.presentedViewController;
    [host presentViewController:alert animated:YES completion:nil];
    return YES;
}

// Reopens the folder that was in front when WQ Files was last used, but only
// while the start screen is still idle (if the user already went somewhere,
// they're not interrupted).
static void wq_start_screen_reopen(UIViewController *screen, NSDictionary *last)
{
    NSString *path = last[@"path"];
    if (![path isKindOfClass:NSString.class]) return;
    __weak UIViewController *weakScreen = screen;
    dispatch_async(wq_io(), ^{
        struct stat st;
        BOOL folder = wq_stat(path, &st) && S_ISDIR(st.st_mode);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *front = weakScreen;
            if (!folder) { wq_log(@"reopen: %@ is gone", path); return; }
            if (!front || !wq_start_screen_can_present(front)) return;
            WQDirViewController *dir = [[WQDirViewController alloc] initWithPath:path
                title:[last[@"title"] isKindOfClass:NSString.class] ? last[@"title"] : path.lastPathComponent];
            dir.readOnly = [last[@"readOnly"] boolValue];
            [front.navigationController pushViewController:dir animated:YES];
        });
    });
}

static BOOL wq_startup_checked;
// The last access check failed. A start screen built later (New Design
// switched) didn't run the check itself and must not show "passed".
static BOOL gHealthFailed;
static void wq_apply_design(void);
static BOOL wq_design_switch_allowed(UIViewController *host, UISwitch *toggle);

@interface WQPrismHomeViewController : UIViewController
@end

@interface WQPrismSettingsViewController : UITableViewController
@end

@interface WQPrismVaultViewController : UITableViewController
@end

// Home's container folders. Each entry is title, path, symbol.
static NSArray<NSArray<NSString *> *> *wq_container_locations(void)
{
    NSMutableArray<NSArray<NSString *> *> *locations = [@[
        @[@"App Data", @"/private/var/mobile/Containers/Data/Application", @"square.grid.2x2"],
        @[@"App Groups", @"/private/var/mobile/Containers/Shared/AppGroup", @"square.stack.3d.up"],
        @[@"Extension Data", @"/private/var/mobile/Containers/Data/PluginKitPlugin", @"puzzlepiece.extension"],
        @[@"Internal Daemons", @"/private/var/mobile/Containers/Data/InternalDaemon", @"gearshape.2"],
    ] mutableCopy];
    // Bundle containers open on some iOS versions only (found by the
    // startup check); System Data on iOS 27.
    if (wq_app_bundles_reachable())
        [locations addObject:@[@"App Bundles", @"/private/var/containers/Bundle/Application", @"app.badge"]];
    if (wq_system_areas_reachable())
        [locations addObject:@[@"System Data", @"/private/var/containers/Data/System", @"cpu"]];
    return locations;
}

// Go to Path's locations: the roots the escapes are documented to reach,
// not Home's shortcuts again. An empty title shows the folder's own name.
static NSArray<NSArray<NSString *> *> *wq_go_to_path_locations(void)
{
    NSMutableArray<NSArray<NSString *> *> *locations = [NSMutableArray new];
    [locations addObject:@[@"", @"/private/var/mobile/Containers", @"shippingbox"]];
    [locations addObject:@[@"", @"/private/var/mobile/Media", @"photo.on.rectangle"]];
    // Library is refused up to iOS 18 (see the note on Home); after 18
    // comes iOS 26.
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion > 18)
        [locations addObject:@[@"", @"/private/var/mobile/Library", @"building.columns"]];
    return locations;
}

// Go to Path's history: the paths opened there, newest first. Each one can be
// removed on its own (× or swipe). Older versions kept only the last path.
static NSString *const kWQGoToPathHistoryPref = @"WQGoToPathHistory";
static const NSUInteger kWQGoToPathHistoryMax = 20;

static NSArray<NSString *> *wq_go_to_path_history(void)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id stored = [defaults objectForKey:kWQGoToPathHistoryPref];
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    if ([stored isKindOfClass:NSArray.class]) {
        for (id path in stored)
            if ([path isKindOfClass:NSString.class] && [path hasPrefix:@"/"] && ![paths containsObject:path]) [paths addObject:path];
    } else {
        NSString *last = [defaults stringForKey:kWQLastGoToPathPref];
        if ([last hasPrefix:@"/"]) [paths addObject:last];
    }
    return paths;
}

static void wq_go_to_path_store(NSArray<NSString *> *paths)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:paths forKey:kWQGoToPathHistoryPref];
    if (paths.firstObject) [defaults setObject:paths.firstObject forKey:kWQLastGoToPathPref];
    else [defaults removeObjectForKey:kWQLastGoToPathPref];
}

static void wq_go_to_path_remember(NSString *path)
{
    // The fixed locations are always listed: they need no history entry.
    for (NSArray<NSString *> *location in wq_go_to_path_locations())
        if ([WQCanonicalVarPath(location[1]) isEqualToString:WQCanonicalVarPath(path)]) return;
    NSMutableArray<NSString *> *paths = [wq_go_to_path_history() mutableCopy];
    [paths removeObject:path];
    [paths insertObject:path atIndex:0];
    if (paths.count > kWQGoToPathHistoryMax) [paths removeObjectsInRange:NSMakeRange(kWQGoToPathHistoryMax, paths.count - kWQGoToPathHistoryMax)];
    wq_go_to_path_store(paths);
}

static void wq_go_to_path_forget(NSString *path)
{
    NSMutableArray<NSString *> *paths = [wq_go_to_path_history() mutableCopy];
    [paths removeObject:path];
    wq_go_to_path_store(paths);
}

// Opens what Go to Path was given: a folder through `openFolder`, a file in
// its viewer. A path that exists goes into the history.
static void wq_go_to_path_open(UIViewController *host, NSString *path, void (^openFolder)(NSString *path))
{
    path = path.stringByStandardizingPath;
    if (![path hasPrefix:@"/"]) return;
    __weak UIViewController *weakHost = host;
    dispatch_async(wq_io(), ^{
        struct stat st;
        BOOL exists = wq_stat(path, &st);
        BOOL isDir = exists && S_ISDIR(st.st_mode);
        if (exists && S_ISLNK(st.st_mode)) {
            struct stat target;
            isDir = stat(path.fileSystemRepresentation, &target) == 0 && S_ISDIR(target.st_mode);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *strongHost = weakHost;
            if (!strongHost) return;
            if (!exists) { wq_alert(strongHost, @"Not found", WQVerbatim(path)); return; }
            wq_go_to_path_remember(path);
            if (!isDir) { wq_open_file(strongHost.navigationController, path, NO, WQOpenAuto); return; }
            openFolder(path);
        });
    });
}

// Go to Path as a sheet: the path field, and under it the earlier paths.
@interface WQGoToPathViewController : UITableViewController <UITextFieldDelegate>
- (instancetype)initWithOpen:(void (^)(NSString *path))open;
@end

@implementation WQGoToPathViewController {
    void (^_open)(NSString *);
    UITextField *_field;
    NSArray<NSString *> *_history;
    NSArray<NSArray<NSString *> *> *_locations;
    UIBarButtonItem *_openItem;
}

- (instancetype)initWithOpen:(void (^)(NSString *path))open
{
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    _open = [open copy];
    _history = wq_go_to_path_history();
    _locations = wq_go_to_path_locations();
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQLocalized(@"Go to Path");
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                          target:self action:@selector(cancel)];
    _openItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalized(@"Open") style:UIBarButtonItemStyleDone
                                                target:self action:@selector(openTyped)];
    self.navigationItem.rightBarButtonItem = _openItem;
    // The keyboard covers the lists: dragging them puts it away.
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _field = [UITextField new];
    _field.translatesAutoresizingMaskIntoConstraints = NO;
    wq_go_to_path_prefill(_field);
    _field.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular]];
    _field.adjustsFontForContentSizeCategory = YES;
    _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.spellCheckingType = UITextSpellCheckingTypeNo;
    _field.clearButtonMode = UITextFieldViewModeAlways;
    _field.returnKeyType = UIReturnKeyGo;
    _field.delegate = self;
    [_field addTarget:self action:@selector(updateOpenItem) forControlEvents:UIControlEventEditingChanged];
    [self updateOpenItem];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [_field becomeFirstResponder];
}

- (void)updateOpenItem
{
    NSString *text = [_field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _openItem.enabled = [text hasPrefix:@"/"];
}

- (void)cancel
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)openPath:(NSString *)path
{
    void (^open)(NSString *) = _open;
    [self dismissViewControllerAnimated:YES completion:^{ open(path); }];
}

- (void)openTyped
{
    NSString *text = [_field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([text hasPrefix:@"/"]) [self openPath:text];
}

- (BOOL)textFieldShouldReturn:(UITextField *__unused)textField
{
    [self openTyped];
    return NO;
}

- (NSInteger)recentSection { return _history.count ? 1 : NSNotFound; }
- (NSInteger)locationsSection { return _history.count ? 2 : 1; }

- (void)forget:(NSString *)path
{
    NSUInteger row = [_history indexOfObject:path];
    if (row == NSNotFound) return;
    wq_go_to_path_forget(path);
    _history = wq_go_to_path_history();
    if (_history.count) [self.tableView deleteRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:(NSInteger)row inSection:self.recentSection]]
                                              withRowAnimation:UITableViewRowAnimationAutomatic];
    else [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *__unused)tableView
{
    return _history.count ? 3 : 2;
}

- (NSInteger)tableView:(UITableView *__unused)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section == 0) return 1;
    return section == self.recentSection ? (NSInteger)_history.count : (NSInteger)_locations.count;
}

- (NSString *)tableView:(UITableView *__unused)tableView titleForHeaderInSection:(NSInteger)section
{
    if (section == self.recentSection) return WQLocalized(@"Recent");
    if (section == self.locationsSection) return WQLocalized(@"Locations");
    return nil;
}

- (NSString *)tableView:(UITableView *__unused)tableView titleForFooterInSection:(NSInteger)section
{
    return section == 0 ? WQLocalized(@"A folder or file path") : nil;
}

- (UITableViewCell *)tableView:(UITableView *__unused)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (indexPath.section == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        [cell.contentView addSubview:_field];
        UILayoutGuide *g = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [_field.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
            [_field.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
            [_field.topAnchor constraintEqualToAnchor:g.topAnchor],
            [_field.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
            [_field.heightAnchor constraintGreaterThanOrEqualToConstant:30],
        ]];
        return cell;
    }
    if (indexPath.section == self.locationsSection) {
        NSArray<NSString *> *location = _locations[(NSUInteger)indexPath.row];
        UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
        c.text = location[0].length ? WQLocalizedNullable(location[0]) : WQVerbatim(location[1].lastPathComponent);
        c.secondaryText = location[1];
        c.secondaryTextProperties.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
            scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular]];
        c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
        c.image = [UIImage systemImageNamed:location[2]];
        cell.contentConfiguration = c;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    NSString *path = _history[(NSUInteger)indexPath.row];
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.text = path.lastPathComponent.length ? path.lastPathComponent : path;
    c.secondaryText = path;
    c.secondaryTextProperties.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular]];
    c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    c.secondaryTextProperties.numberOfLines = 2;
    c.secondaryTextProperties.lineBreakMode = NSLineBreakByTruncatingMiddle;
    c.image = [UIImage systemImageNamed:@"clock.arrow.circlepath"];
    c.imageProperties.tintColor = UIColor.secondaryLabelColor;
    cell.contentConfiguration = c;
    UIButtonConfiguration *xcfg = [UIButtonConfiguration plainButtonConfiguration];
    xcfg.image = [UIImage systemImageNamed:@"xmark.circle.fill"];
    xcfg.baseForegroundColor = UIColor.tertiaryLabelColor;
    xcfg.contentInsets = NSDirectionalEdgeInsetsMake(8, 8, 8, 0);
    __weak typeof(self) weakSelf = self;
    UIButton *remove = [UIButton buttonWithConfiguration:xcfg primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
        [weakSelf forget:path];
    }]];
    remove.accessibilityLabel = WQLocalized(@"Remove from Recent");
    [remove sizeToFit];
    cell.accessoryView = remove;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == self.recentSection) [self openPath:_history[(NSUInteger)indexPath.row]];
    else if (indexPath.section == self.locationsSection) [self openPath:_locations[(NSUInteger)indexPath.row][1]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *__unused)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section != self.recentSection) return nil;
    NSString *path = _history[(NSUInteger)indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                         title:WQLocalized(@"Remove from Recent")
                                                                       handler:^(UIContextualAction *__unused a, UIView *__unused v, void (^done)(BOOL)) {
        [weakSelf forget:path];
        done(YES);
    }];
    remove.image = [UIImage systemImageNamed:@"xmark"];
    return [UISwipeActionsConfiguration configurationWithActions:@[remove]];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *__unused)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint __unused)point
{
    if (indexPath.section != self.recentSection) return nil;
    NSString *path = _history[(NSUInteger)indexPath.row];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *__unused suggested) {
        UIAction *copy = [UIAction actionWithTitle:WQLocalized(@"Copy Path") image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil
                                           handler:^(UIAction *__unused a) { UIPasteboard.generalPasteboard.string = path; }];
        UIAction *remove = [UIAction actionWithTitle:WQLocalized(@"Remove from Recent") image:[UIImage systemImageNamed:@"xmark"] identifier:nil
                                             handler:^(UIAction *__unused a) { [weakSelf forget:path]; }];
        remove.attributes = UIMenuElementAttributesDestructive;
        return [UIMenu menuWithChildren:@[copy, remove]];
    }];
}

@end

static void wq_present_go_to_path(UIViewController *host, void (^openFolder)(NSString *path))
{
    __weak UIViewController *weakHost = host;
    WQGoToPathViewController *picker = [[WQGoToPathViewController alloc] initWithOpen:^(NSString *path) {
        UIViewController *strongHost = weakHost;
        if (strongHost) wq_go_to_path_open(strongHost, path, openFolder);
    }];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet = nav.sheetPresentationController;
    // Full height from the start: the keyboard comes up right away and would
    // push a medium sheet up to full height a moment later.
    sheet.detents = @[UISheetPresentationControllerDetent.largeDetent];
    sheet.prefersGrabberVisible = YES;
    [host presentViewController:nav animated:YES completion:nil];
}

// A favorite on Flow's Home: a small card like the Tools buttons (Flow's card
// background, hairline edge, 14 pt corners), with an amber star.
@interface WQFlowFavoriteButton : UIButton
- (instancetype)initWithTitle:(NSString *)title;
@end

@implementation WQFlowFavoriteButton {
    UILabel *_label;
}

- (instancetype)initWithTitle:(NSString *)title
{
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.layer.cornerRadius = 14;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 0.5;
    self.backgroundColor = WQFlowCardBackground();
    UIImageView *star = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"star.fill"]];
    star.translatesAutoresizingMaskIntoConstraints = NO;
    star.contentMode = UIViewContentModeScaleAspectFit;
    star.tintColor = WQPrismTone(@"amber")[1];
    _label = [UILabel new];
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    _label.text = title;
    self.accessibilityLabel = title;
    _label.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
        scaledFontForFont:[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]];
    _label.adjustsFontForContentSizeCategory = YES;
    _label.textColor = UIColor.labelColor;
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    // As wide as the name, up to the maximum below.
    [_label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_label setContentCompressionResistancePriority:UILayoutPriorityRequired - 1 forAxis:UILayoutConstraintAxisHorizontal];
    for (UIView *v in @[star, _label]) { v.userInteractionEnabled = NO; [self addSubview:v]; }
    NSLayoutConstraint *maxWidth = [self.widthAnchor constraintLessThanOrEqualToConstant:220];
    [NSLayoutConstraint activateConstraints:@[
        [star.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
        [star.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [star.widthAnchor constraintEqualToConstant:18],
        [star.heightAnchor constraintEqualToConstant:18],
        [_label.leadingAnchor constraintEqualToAnchor:star.trailingAnchor constant:10],
        [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [self.widthAnchor constraintGreaterThanOrEqualToConstant:96],
        maxWidth,
    ]];
    [self updateEdge];
    if (@available(iOS 17.0, *))
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(updateEdge)];
    return self;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous
{
    [super traitCollectionDidChange:previous];
    if (previous && previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle) [self updateEdge];
}

- (void)updateEdge
{
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    self.layer.borderColor = [UIColor colorWithWhite:dark ? 1 : 0 alpha:0.14].CGColor;
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.15 animations:^{ self.alpha = highlighted ? 0.6 : 1; }];
}

@end

@implementation WQPrismHomeViewController {
    NSArray<NSArray<NSString *> *> *_locations;
    UIScrollView *_scroll;
    UIStackView *_contentStack;
    UIStackView *_containersStack;
    UIStackView *_favoritesStack;
    UIStackView *_homeSections;
    WQHomeLayout _homeLayout;
    BOOL _wideHome, _tallHome;
    UIView *_favoritesHeader, *_favoritesRail;
    NSLayoutConstraint *_favoritesRailHeight;   // 38: pills; 52: Flow cards
    UIStackView *_systemRows;
    UIView *_systemSection;
    UIView *_systemGlass;             // Default layout: rows in one glass panel
    UIStackView *_systemCards;        // Flow and Minimal: cards like Containers
    UIView *_heroView;
    CAGradientLayer *_heroTint;       // Flow and Minimal: the theme accent over the hero
    CAShapeLayer *_heroWaves;         // Flow only
    UIView *_updateBanner;
    UIView *_statusPill;
    UILabel *_statusLabel;
    UILabel *_heroSubtitle;
    UIButton *_quickButton;
    NSString *_appGroupName;
    BOOL _checkingAccess;
    NSArray<WQHealthCheck *> *_pendingHealthFailure;
    BOOL _sawStartup;
    BOOL _healthRetryScheduled;
    NSDictionary *_reopenFolder;
    NSString *_availableVersion;
}

- (instancetype)init
{
    if ((self = [super initWithNibName:nil bundle:nil])) {
        self.title = WQLocalizedNullable(@"WQ Files");
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    wq_prism_install_background(self);
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.navigationController.navigationBar.prefersLargeTitles = YES;

    UIBarButtonItem *gear = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
                                                            style:UIBarButtonItemStylePlain
                                                           target:self
                                                           action:@selector(openSettings)];
    gear.accessibilityLabel = WQLocalizedNullable(@"Settings");
    self.navigationItem.rightBarButtonItems = @[gear, wq_recent_bar_button(self)];

    [self buildInterface];
    [self rebuildLocations];
    [self rebuildContainers];
    [self rebuildFavorites];
    [self rebuildSystem];
    [self updateHealthUI];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(recentsChanged)
                                               name:kWQRecentsChanged object:nil];

    __weak typeof(self) weakSelf = self;
    dispatch_async(wq_io(), ^{
        NSString *recovery = wq_recover_interrupted_restore();
        if (recovery) {
            dispatch_async(dispatch_get_main_queue(), ^{
                wq_alert(weakSelf, @"Restore recovery", recovery);
            });
        }
        NSString *group = wq_app_group();   // resolves (and logs) the group off the main thread
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf->_appGroupName = group;
            [strongSelf updateHealthUI];
        });
    });
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self rebuildFavorites];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [self presentPendingHealthFailure];
    if (wq_startup_checked) {
        if (!_sawStartup) {   // built by a design switch: the banner is per screen
            _sawStartup = YES;
            [self checkForUpdate];
            [self updateHealthUI];
        }
        _reopenFolder = nil;
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQLastFolderPref];
        return;
    }
    wq_startup_checked = YES;
    _sawStartup = YES;
    NSDictionary *last = [NSUserDefaults.standardUserDefaults dictionaryForKey:kWQLastFolderPref];
    if (![NSUserDefaults.standardUserDefaults boolForKey:kWQReopenOffPref] && [last[@"path"] isKindOfClass:NSString.class])
        _reopenFolder = last;
    [self checkForUpdate];
    [self runHealthCheck];
}

- (void)buildInterface
{
    _scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.alwaysBounceVertical = YES;
    _scroll.showsVerticalScrollIndicator = NO;
    // The bottom inset follows the tab bar; see viewDidLayoutSubviews.
    [self.view addSubview:_scroll];
    [self setContentScrollView:_scroll forEdge:NSDirectionalRectEdgeTop];

    _contentStack = [[UIStackView alloc] initWithFrame:CGRectZero];
    _contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    _contentStack.axis = UILayoutConstraintAxisVertical;
    _contentStack.alignment = UIStackViewAlignmentFill;
    _contentStack.spacing = 14;
    [_scroll addSubview:_contentStack];

    [NSLayoutConstraint activateConstraints:@[
        [_scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_contentStack.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:10],
        [_contentStack.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-20],
        [_contentStack.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:16],
        [_contentStack.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor constant:-16],
        [_contentStack.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-32],
    ]];

    [self buildHero];
    [_contentStack setCustomSpacing:20 afterView:_heroView];

    _homeSections = [UIStackView new];
    [_contentStack addArrangedSubview:_homeSections];
    [self buildHomeSections];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshHomeLayout)
                                               name:WQThemeChangedNotification object:nil];

    _favoritesHeader = [self buildFavoritesHeader];
    _favoritesRail = [self buildFavoritesRail];
    [self placeFavorites];

    [self buildSystemSection];
    [_contentStack addArrangedSubview:[self buildFooter]];

    _contentStack.spacing = 12;
    [_contentStack setCustomSpacing:22 afterView:[_contentStack.arrangedSubviews lastObject]];
}

- (void)buildHero
{
    WQPrismGlassView *glass = [[WQPrismGlassView alloc] initWithRadius:26];
    _heroView = glass;

    _statusPill = [UIView new];
    _statusPill.translatesAutoresizingMaskIntoConstraints = NO;
    _statusPill.layer.cornerRadius = 9;
    _statusPill.layer.cornerCurve = kCACornerCurveContinuous;

    _statusLabel = [UILabel new];
    _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _statusLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold];
    _statusLabel.textColor = UIColor.systemGreenColor;
    _statusLabel.text = WQLocalizedNullable(@"Checking access…");
    [_statusPill addSubview:_statusLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_statusLabel.topAnchor constraintEqualToAnchor:_statusPill.topAnchor constant:4],
        [_statusLabel.bottomAnchor constraintEqualToAnchor:_statusPill.bottomAnchor constant:-4],
        [_statusLabel.leadingAnchor constraintEqualToAnchor:_statusPill.leadingAnchor constant:9],
        [_statusLabel.trailingAnchor constraintEqualToAnchor:_statusPill.trailingAnchor constant:-9],
    ]];

    UILabel *title = [UILabel new];
    title.text = WQLocalizedNullable(@"All your containers, in one place.");
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    title.adjustsFontForContentSizeCategory = YES;
    title.textColor = UIColor.labelColor;
    title.numberOfLines = 0;
    title.maximumContentSizeCategory = UIContentSizeCategoryAccessibilityLarge;

    _heroSubtitle = [UILabel new];
    _heroSubtitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _heroSubtitle.adjustsFontForContentSizeCategory = YES;
    _heroSubtitle.textColor = UIColor.secondaryLabelColor;
    _heroSubtitle.numberOfLines = 2;
    _heroSubtitle.text = wq_device_line();

    UIButtonConfiguration *quickCfg = [UIButtonConfiguration tintedButtonConfiguration];
    quickCfg.attributedTitle = WQPrismButtonTitle(WQLocalizedNullable(@"Quick Check"));
    quickCfg.image = [UIImage systemImageNamed:@"arrow.clockwise"];
    quickCfg.imagePadding = 5;
    quickCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    quickCfg.buttonSize = UIButtonConfigurationSizeSmall;
    __weak typeof(self) weakSelf = self;
    _quickButton = [UIButton buttonWithConfiguration:quickCfg primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
        [weakSelf runHealthCheck];
    }]];
    _quickButton.tintColor = wq_theme_accent();
    [NSNotificationCenter.defaultCenter addObserverForName:WQThemeChangedNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *__unused n) {
        typeof(self) me = weakSelf;
        if (me) me->_quickButton.tintColor = wq_theme_accent();
    }];

    UIButtonConfiguration *logCfg = [UIButtonConfiguration plainButtonConfiguration];
    logCfg.attributedTitle = WQPrismButtonTitle(WQLocalizedNullable(@"Log"));
    logCfg.image = [UIImage systemImageNamed:@"doc.plaintext"];
    logCfg.imagePadding = 5;
    logCfg.buttonSize = UIButtonConfigurationSizeSmall;
    logCfg.baseForegroundColor = UIColor.secondaryLabelColor;
    UIButton *logButton = [UIButton buttonWithConfiguration:logCfg primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
        [weakSelf openLog];
    }]];

    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[_quickButton, logButton]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 8;
    buttons.alignment = UIStackViewAlignmentCenter;

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_statusPill, title, _heroSubtitle, buttons]];
    text.axis = UILayoutConstraintAxisVertical;
    text.alignment = UIStackViewAlignmentLeading;
    text.spacing = 8;

    WQPrismIconTile *shield = [[WQPrismIconTile alloc] initWithSymbol:@"checkmark.shield.fill" tone:@"mint" size:58];
    [shield setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[text, shield]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [glass.contentView addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:16],
        [row.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-16],
        [row.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-16],
    ]];

    [_contentStack addArrangedSubview:glass];
    [self updateHealthUI];
}

// The hero in the Home layout's own look: Default keeps the glass; Flow is a
// Flow card (solid, accent gradient, wave lines); Minimal is a light accent
// wash without blur. Colors follow the theme accent and light/dark.
- (void)styleHero
{
    WQPrismGlassView *glass = (WQPrismGlassView *)_heroView;
    if (![glass isKindOfClass:WQPrismGlassView.class]) return;
    WQHomeLayout layout = wq_home_layout();
    if (!_heroTint) {
        _heroTint = [CAGradientLayer layer];
        [glass.layer insertSublayer:_heroTint atIndex:1];   // over the blur, under the content
        _heroWaves = [CAShapeLayer layer];
        _heroWaves.fillColor = nil;
        _heroWaves.lineWidth = 0.85;
        [_heroTint addSublayer:_heroWaves];
    }
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *accent = [wq_theme_accent() resolvedColorWithTraitCollection:self.traitCollection];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _heroTint.hidden = layout == WQHomeLayoutDefault;
    _heroWaves.hidden = layout != WQHomeLayoutFlow;
    if (layout == WQHomeLayoutDefault) {
        glass.plainBackground = nil;
        glass.layer.cornerRadius = 26;
    } else if (layout == WQHomeLayoutFlow) {
        glass.plainBackground = WQFlowCardBackground();
        glass.layer.cornerRadius = 18;
        _heroTint.locations = nil;
        _heroTint.colors = @[(id)[accent colorWithAlphaComponent:0.02].CGColor,
                             (id)[accent colorWithAlphaComponent:dark ? 0.28 : 0.16].CGColor];
        _heroWaves.strokeColor = [accent colorWithAlphaComponent:dark ? 0.38 : 0.30].CGColor;
    } else {
        glass.plainBackground = UIColor.clearColor;
        glass.layer.cornerRadius = 14;
        _heroTint.locations = nil;
        _heroTint.colors = @[(id)[accent colorWithAlphaComponent:dark ? 0.22 : 0.12].CGColor,
                             (id)[accent colorWithAlphaComponent:0.03].CGColor];
    }
    [CATransaction commit];
    [self layoutHero];
}

- (void)layoutHero
{
    if (!_heroTint || _heroTint.hidden) return;
    CGRect bounds = _heroView.bounds;
    BOOL rtl = _heroView.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    BOOL flow = !_heroWaves.hidden;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _heroTint.frame = bounds;
    _heroTint.startPoint = flow ? CGPointMake(rtl ? 1 : 0, 0.5) : CGPointMake(rtl ? 1 : 0, 0);
    _heroTint.endPoint = flow ? CGPointMake(rtl ? 0 : 1, 0.5) : CGPointMake(rtl ? 0 : 1, 1);
    if (flow) {
        _heroWaves.bounds = bounds;
        _heroWaves.position = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
        _heroWaves.transform = CATransform3DMakeScale(rtl ? -1 : 1, 1, 1);
        _heroWaves.path = WQFlowWavesPath(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    }
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous
{
    [super traitCollectionDidChange:previous];
    if (previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle) [self styleHero];
}

- (BOOL)hasWideHome
{
    CGFloat scale = [UIFontMetrics.defaultMetrics scaledValueForValue:1 compatibleWithTraitCollection:self.traitCollection];
    return CGRectGetWidth(self.view.bounds) >= 760 * MAX(1, scale);
}

// A wide screen that is taller than wide and has regular height: iPad portrait.
- (BOOL)hasTallHome
{
    CGSize size = self.view.bounds.size;
    return self.hasWideHome && size.height > size.width
        && self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassRegular;
}

- (void)refreshHomeLayout
{
    [self styleHero];   // the accent may have changed with the theme
    if (_homeLayout == wq_home_layout() && (_homeLayout == WQHomeLayoutDefault
            || (_wideHome == self.hasWideHome && _tallHome == self.hasTallHome))) return;
    [self buildHomeSections];
    [self rebuildContainers];
    [self rebuildSystem];
    [self rebuildFavorites];   // pills or Flow cards
}

- (void)buildHomeSections
{
    _homeLayout = wq_home_layout();
    _wideHome = self.hasWideHome;
    _tallHome = self.hasTallHome;
    gWQTallHome = _homeLayout != WQHomeLayoutDefault && _tallHome;
    for (UIView *section in _homeSections.arrangedSubviews) [section removeFromSuperview];
    BOOL split = _homeLayout == WQHomeLayoutMinimal && _wideHome;
    _homeSections.axis = split ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    _homeSections.alignment = split ? UIStackViewAlignmentTop : UIStackViewAlignmentFill;
    _homeSections.distribution = split ? UIStackViewDistributionFillEqually : UIStackViewDistributionFill;
    _homeSections.spacing = split ? 32 : 12;

    _containersStack = [UIStackView new];
    _containersStack.axis = UILayoutConstraintAxisVertical;
    _containersStack.spacing = _homeLayout == WQHomeLayoutMinimal ? 0 : 10;
    UIView *containers = WQPrismSectionHeaderView(WQLocalizedNullable(@"Containers"), nil);
    UIView *tools = WQPrismSectionHeaderView(WQLocalizedNullable(@"Tools"), nil);
    UIStackView *containerSection = [[UIStackView alloc] initWithArrangedSubviews:@[containers, _containersStack]];
    UIStackView *toolSection = [[UIStackView alloc] initWithArrangedSubviews:@[tools, [self buildToolsRail]]];
    containerSection.axis = toolSection.axis = UILayoutConstraintAxisVertical;
    containerSection.spacing = 10;
    toolSection.spacing = _homeLayout == WQHomeLayoutDefault ? 16 : 10;
    [_homeSections addArrangedSubview:containerSection];
    [_homeSections addArrangedSubview:toolSection];
    [self styleHero];
}

- (UIView *)buildToolsRail
{
    UIStackView *grid = [[UIStackView alloc] initWithFrame:CGRectZero];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = _homeLayout == WQHomeLayoutMinimal ? 0 : 10;
    NSUInteger columns = _homeLayout == WQHomeLayoutFlow && _wideHome && !_tallHome ? 4 : 2;
    UIStackView *row = nil;
    NSArray<NSArray<NSString *> *> *tools = @[
        @[@"Apps", @"square.grid.3x3.fill", @"sky", @"App Data"],
        @[@"Cache Cleaner", @"sparkles", @"mint", @"Library/Caches"],
        @[@"Go to Path…", @"arrow.right.circle.fill", @"violet", @"Path"],
        @[@"Backups", @"clock.arrow.circlepath", @"amber", @"App Backups"],
        @[@"Patches", @"bandage.fill", @"rose", @"Apply & Restore"],
    ];
    for (NSUInteger i = 0; i < tools.count; i++) {
        NSArray *t = tools[i];
        WQPrismCardView *card = [[WQPrismCardView alloc] initWithTitle:WQLocalizedNullable(t[0])
                                                                  meta:WQLocalizedNullable(t[3])
                                                                symbol:t[1]
                                                                  tone:t[2]
                                                               compact:YES];
        card.tag = (NSInteger)i;
        [card addTarget:self action:@selector(openToolCard:) forControlEvents:UIControlEventTouchUpInside];
        if (_homeLayout == WQHomeLayoutMinimal) {
            [grid addArrangedSubview:card];
            continue;
        }
        if (i % columns == 0) {
            row = [[UIStackView alloc] initWithFrame:CGRectZero];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.spacing = 10;
            row.distribution = UIStackViewDistributionFillEqually;
            [grid addArrangedSubview:row];
        }
        [row addArrangedSubview:card];
    }
    return grid;
}

// Favorites sit under Tools, or right under the top card for those who
// start from them: the header's menu moves the section.
- (UIView *)buildFavoritesHeader
{
    UIStackView *header = (UIStackView *)WQPrismSectionHeaderView(WQLocalizedNullable(@"Favorites"), nil);
    UIView *spacer = [UIView new];
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [header addArrangedSubview:spacer];
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.image = [UIImage systemImageNamed:@"ellipsis.circle"];
    cfg.buttonSize = UIButtonConfigurationSizeSmall;
    cfg.baseForegroundColor = UIColor.secondaryLabelColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsZero;
    UIButton *more = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    more.accessibilityLabel = WQLocalizedNullable(@"Favorites");
    __weak typeof(self) weakSelf = self;
    more.menu = [UIMenu menuWithChildren:@[[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        BOOL onTop = [NSUserDefaults.standardUserDefaults boolForKey:kWQFavoritesOnTopPref];
        UIAction *top = [UIAction actionWithTitle:WQLocalizedNullable(@"Show at the Top") image:[UIImage systemImageNamed:@"arrow.up.to.line"]
                                       identifier:nil handler:^(UIAction *__unused a) {
            [NSUserDefaults.standardUserDefaults setBool:!onTop forKey:kWQFavoritesOnTopPref];
            [UIView animateWithDuration:0.25 animations:^{
                [weakSelf placeFavorites];
                [weakSelf.view layoutIfNeeded];
            }];
        }];
        top.state = onTop ? UIMenuElementStateOn : UIMenuElementStateOff;
        completion(@[top]);
    }]]];
    more.showsMenuAsPrimaryAction = YES;
    [header addArrangedSubview:more];
    return header;
}

- (void)placeFavorites
{
    if (!_favoritesHeader || !_favoritesRail) return;
    for (UIView *view in @[_favoritesHeader, _favoritesRail]) {
        [_contentStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    BOOL onTop = [NSUserDefaults.standardUserDefaults boolForKey:kWQFavoritesOnTopPref];
    NSUInteger index = [_contentStack.arrangedSubviews indexOfObject:_homeSections];
    if (index == NSNotFound) index = _contentStack.arrangedSubviews.count;
    else if (!onTop) index++;   // after Tools, or before Containers
    [_contentStack insertArrangedSubview:_favoritesHeader atIndex:index];
    [_contentStack insertArrangedSubview:_favoritesRail atIndex:index + 1];
    [_contentStack setCustomSpacing:16 afterView:_favoritesHeader];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    if (_homeLayout != WQHomeLayoutDefault && (_wideHome != self.hasWideHome || _tallHome != self.hasTallHome)) [self refreshHomeLayout];
    [self layoutHero];
    CGFloat bottom = wq_content_bottom_inset(self);
    if (fabs(_scroll.contentInset.bottom - bottom) < 0.5) return;
    _scroll.contentInset = UIEdgeInsetsMake(0, 0, bottom, 0);
    _scroll.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, bottom, 0);
}

- (UIView *)buildFavoritesRail
{
    UIScrollView *rail = [[UIScrollView alloc] initWithFrame:CGRectZero];
    rail.translatesAutoresizingMaskIntoConstraints = NO;
    rail.showsHorizontalScrollIndicator = NO;
    _favoritesStack = [[UIStackView alloc] initWithFrame:CGRectZero];
    _favoritesStack.translatesAutoresizingMaskIntoConstraints = NO;
    _favoritesStack.axis = UILayoutConstraintAxisHorizontal;
    _favoritesStack.spacing = 7;
    _favoritesStack.alignment = UIStackViewAlignmentCenter;
    [rail addSubview:_favoritesStack];
    _favoritesRailHeight = [rail.heightAnchor constraintEqualToConstant:38];
    [NSLayoutConstraint activateConstraints:@[
        _favoritesRailHeight,
        [_favoritesStack.topAnchor constraintEqualToAnchor:rail.contentLayoutGuide.topAnchor],
        [_favoritesStack.bottomAnchor constraintEqualToAnchor:rail.contentLayoutGuide.bottomAnchor],
        [_favoritesStack.leadingAnchor constraintEqualToAnchor:rail.contentLayoutGuide.leadingAnchor],
        [_favoritesStack.trailingAnchor constraintEqualToAnchor:rail.contentLayoutGuide.trailingAnchor],
        [_favoritesStack.heightAnchor constraintEqualToAnchor:rail.frameLayoutGuide.heightAnchor],
    ]];
    return rail;
}

- (void)recentsChanged
{
    [self rebuildFavorites];   // "Add to Favorites" from a Recent menu
}

- (void)buildSystemSection
{
    _systemSection = [[UIStackView alloc] initWithFrame:CGRectZero];
    UIStackView *stack = (UIStackView *)_systemSection;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    [stack addArrangedSubview:WQPrismSectionHeaderView(WQLocalizedNullable(@"System"), nil)];

    WQPrismGlassView *glass = [[WQPrismGlassView alloc] initWithRadius:22];
    UIStackView *rows = [[UIStackView alloc] initWithFrame:CGRectZero];
    rows.translatesAutoresizingMaskIntoConstraints = NO;
    rows.axis = UILayoutConstraintAxisVertical;
    rows.spacing = 0;
    [glass.contentView addSubview:rows];
    [NSLayoutConstraint activateConstraints:@[
        [rows.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:4],
        [rows.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-4],
        [rows.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:10],
        [rows.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-10],
    ]];
    _systemRows = rows;
    _systemGlass = glass;
    [stack addArrangedSubview:glass];
    _systemCards = [UIStackView new];
    _systemCards.axis = UILayoutConstraintAxisVertical;
    [stack addArrangedSubview:_systemCards];
    [_contentStack addArrangedSubview:stack];
    [_contentStack setCustomSpacing:16 afterView:stack];
}

- (UIView *)buildFooter
{
    UILabel *version = [UILabel new];
    version.text = wq_app_version_line();
    // One step above the credits and the empty Favorites hint (Footnote).
    version.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular]];
    version.adjustsFontForContentSizeCategory = YES;
    version.textColor = UIColor.tertiaryLabelColor;
    version.textAlignment = NSTextAlignmentCenter;

    UIButtonConfiguration *linkCfg = [UIButtonConfiguration plainButtonConfiguration];
    linkCfg.title = @"GitHub";
    linkCfg.image = [UIImage systemImageNamed:@"chevron.left.forwardslash.chevron.right"];
    linkCfg.imagePadding = 4;
    linkCfg.buttonSize = UIButtonConfigurationSizeSmall;
    linkCfg.baseForegroundColor = UIColor.secondaryLabelColor;
    UIButton *github = [UIButton buttonWithConfiguration:linkCfg primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://github.com/kolbicz"] options:@{} completionHandler:nil];
    }]];

    UIButtonConfiguration *xcfg = [UIButtonConfiguration plainButtonConfiguration];
    xcfg.title = @"@_kolbicz";
    xcfg.image = [UIImage systemImageNamed:@"at"];
    xcfg.imagePadding = 4;
    xcfg.buttonSize = UIButtonConfigurationSizeSmall;
    xcfg.baseForegroundColor = UIColor.secondaryLabelColor;
    UIButton *x = [UIButton buttonWithConfiguration:xcfg primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://x.com/_kolbicz"] options:@{} completionHandler:nil];
    }]];

    UIStackView *links = [[UIStackView alloc] initWithArrangedSubviews:@[github, x]];
    links.axis = UILayoutConstraintAxisHorizontal;
    links.spacing = 12;
    links.alignment = UIStackViewAlignmentCenter;

    UIButtonConfiguration *creditCfg = [UIButtonConfiguration plainButtonConfiguration];
    creditCfg.attributedTitle = [[NSAttributedString alloc] initWithString:wq_credit_line()
        attributes:@{NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]}];
    creditCfg.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
    creditCfg.buttonSize = UIButtonConfigurationSizeSmall;
    creditCfg.baseForegroundColor = UIColor.tertiaryLabelColor;
    UIButton *credit = wq_credit_button(creditCfg);

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[version, links, credit]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 7;
    return stack;
}

- (void)rebuildLocations
{
    _locations = wq_container_locations();
}

- (NSString *)shortPath:(NSString *)path
{
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    NSMutableArray<NSString *> *tail = [NSMutableArray new];
    for (NSString *part in [parts reverseObjectEnumerator]) {
        if (!part.length) continue;
        [tail insertObject:part atIndex:0];
        if (tail.count == 2) break;
    }
    return [tail componentsJoinedByString:@"/"];
}

- (NSString *)toneForContainer:(NSString *)title
{
    if ([title isEqualToString:@"App Data"]) return @"blue";
    if ([title isEqualToString:@"App Groups"]) return @"violet";
    if ([title isEqualToString:@"Extension Data"]) return @"orange";
    if ([title isEqualToString:@"Internal Daemons"]) return @"mint";
    if ([title isEqualToString:@"App Bundles"]) return @"sky";
    if ([title isEqualToString:@"System Data"]) return @"pink";
    return @"blue";
}

- (UIMenu *)containerMenuForIndex:(NSUInteger)index
{
    NSArray<NSString *> *location = _locations[index];
    NSString *title = WQLocalizedNullable(location[0]);
    NSString *path = location[1];
    NSString *canonical = WQCanonicalVarPath(path);
    BOOL saved = wq_favorite_index(wq_favorites(), canonical) != NSNotFound;
    __weak typeof(self) weakSelf = self;

    UIAction *open = [UIAction actionWithTitle:WQLocalizedNullable(@"Open")
                                        image:[UIImage systemImageNamed:@"folder"]
                                   identifier:nil
                                      handler:^(UIAction *__unused a) {
        [weakSelf openPath:path title:title];
    }];
    UIAction *favorite = [UIAction actionWithTitle:WQLocalizedNullable(saved ? @"Remove from Favorites" : @"Add to Favorites")
                                            image:[UIImage systemImageNamed:saved ? @"star.slash" : @"star"]
                                       identifier:nil
                                          handler:^(UIAction *__unused a) {
        wq_set_favorite(canonical, title, NO, !saved);
        [weakSelf rebuildFavorites];
    }];
    UIAction *copy = [UIAction actionWithTitle:WQLocalizedNullable(@"Copy Path")
                                        image:[UIImage systemImageNamed:@"doc.on.doc"]
                                   identifier:nil
                                      handler:^(UIAction *__unused a) {
        UIPasteboard.generalPasteboard.string = path;
    }];
    UIAction *info = [UIAction actionWithTitle:WQLocalizedNullable(@"Info")
                                        image:[UIImage systemImageNamed:@"info.circle"]
                                   identifier:nil
                                      handler:^(UIAction *__unused a) {
        wq_alert(weakSelf, title, WQVerbatim(path));
    }];
    return [UIMenu menuWithTitle:@"" children:@[open, favorite, copy, info]];
}

- (void)rebuildContainers
{
    for (UIView *view in _containersStack.arrangedSubviews) {
        [_containersStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    NSMutableArray<WQPrismCardView *> *cards = [NSMutableArray new];
    for (NSUInteger i = 0; i < _locations.count; i++) {
        NSArray<NSString *> *location = _locations[i];
        if ([location[0] isEqualToString:@"System Data"]) continue;
        NSString *title = WQLocalizedNullable(location[0]);
        WQPrismCardView *card = [[WQPrismCardView alloc] initWithTitle:title
                                                                  meta:[self shortPath:location[1]]
                                                                symbol:location[2]
                                                                  tone:[self toneForContainer:location[0]]
                                                               compact:NO];
        card.tag = (NSInteger)i;
        [card addTarget:self action:@selector(openContainerCard:) forControlEvents:UIControlEventTouchUpInside];
        card.moreButton.menu = [self containerMenuForIndex:i];
        card.metaLabel.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
        card.metaLabel.textAlignment = NSTextAlignmentLeft;
        [cards addObject:card];
    }
    BOOL singleColumn = _homeLayout == WQHomeLayoutMinimal || (_homeLayout == WQHomeLayoutFlow && !_wideHome);
    for (NSUInteger i = 0; i < cards.count; i += singleColumn ? 1 : 2) {
        if (singleColumn || (_homeLayout == WQHomeLayoutFlow && i + 1 == cards.count)) {
            [_containersStack addArrangedSubview:cards[i]];
            continue;
        }
        WQPrismCardView *left = cards[i];
        UIView *right = (i + 1 < cards.count) ? cards[i + 1] : [UIView new];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[left, right]];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 10;
        row.distribution = UIStackViewDistributionFillEqually;
        [_containersStack addArrangedSubview:row];
    }
    NSString *areasNote = wq_unreachable_areas_note();
    if (areasNote) {
        UILabel *note = [UILabel new];
        note.text = areasNote;
        note.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        note.adjustsFontForContentSizeCategory = YES;
        note.textColor = UIColor.secondaryLabelColor;
        note.numberOfLines = 0;
        [_containersStack addArrangedSubview:note];
    }
}

- (void)rebuildFavorites
{
    for (UIView *view in _favoritesStack.arrangedSubviews) {
        [_favoritesStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    NSArray<NSDictionary *> *favorites = wq_favorites();
    if (!favorites.count) {
        UILabel *empty = [UILabel new];
        empty.text = WQLocalizedNullable(@"Add a folder from its More menu.");
        empty.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        empty.numberOfLines = 0;
        empty.textColor = UIColor.tertiaryLabelColor;
        [_favoritesStack addArrangedSubview:empty];
        return;
    }
    __weak typeof(self) weakSelf = self;
    BOOL flow = _homeLayout == WQHomeLayoutFlow;
    _favoritesStack.spacing = flow ? 10 : 7;
    _favoritesRailHeight.constant = flow ? 52 : 38;
    for (NSDictionary *entry in favorites) {
        NSString *path = entry[@"path"];
        if (![path isKindOfClass:NSString.class]) continue;
        UIAction *tap = [UIAction actionWithHandler:^(UIAction *__unused a) {
            [weakSelf openPath:path title:entry[@"title"] ?: path.lastPathComponent];
        }];
        UIButton *button;
        if (flow) {
            button = [[WQFlowFavoriteButton alloc] initWithTitle:entry[@"title"] ?: path.lastPathComponent];
            [button addAction:tap forControlEvents:UIControlEventTouchUpInside];
            [button.heightAnchor constraintEqualToConstant:52].active = YES;
        } else {
            UIButtonConfiguration *cfg = [UIButtonConfiguration tintedButtonConfiguration];
            cfg.title = entry[@"title"] ?: path.lastPathComponent;
            cfg.image = [UIImage systemImageNamed:@"star.fill"];
            cfg.imagePadding = 4;
            cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
            cfg.buttonSize = UIButtonConfigurationSizeSmall;
            button = [UIButton buttonWithConfiguration:cfg primaryAction:tap];
            button.tintColor = UIColor.systemOrangeColor;
        }
        // Long press: the menu; a tap still opens the folder.
        NSString *title = entry[@"title"] ?: path.lastPathComponent;
        UIAction *open = [UIAction actionWithTitle:WQLocalizedNullable(@"Open") image:[UIImage systemImageNamed:@"folder"] identifier:nil
                                           handler:^(UIAction *__unused a) { [weakSelf openPath:path title:title]; }];
        UIAction *copy = [UIAction actionWithTitle:WQLocalizedNullable(@"Copy Path") image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil
                                           handler:^(UIAction *__unused a) { UIPasteboard.generalPasteboard.string = path; }];
        UIAction *remove = [UIAction actionWithTitle:WQLocalized(@"Remove from Favorites") image:[UIImage systemImageNamed:@"star.slash"] identifier:nil
                                             handler:^(UIAction *__unused a) {
            wq_set_favorite(path, nil, NO, NO);
            [weakSelf rebuildFavorites];
        }];
        remove.attributes = UIMenuElementAttributesDestructive;
        button.menu = [UIMenu menuWithTitle:title children:@[open, copy, remove]];
        button.showsMenuAsPrimaryAction = NO;
        [_favoritesStack addArrangedSubview:button];
    }
}

- (void)rebuildSystem
{
    for (UIStackView *stack in @[_systemRows, _systemCards]) {
        for (UIView *view in stack.arrangedSubviews) {
            [stack removeArrangedSubview:view];
            [view removeFromSuperview];
        }
    }
    BOOL hasRows = NO;
    BOOL cards = _homeLayout != WQHomeLayoutDefault;
    _systemGlass.hidden = cards;
    _systemCards.hidden = !cards;
    if (cards && wq_system_areas_reachable()) {
        // The same cards as Containers, so the layout reads as one list.
        hasRows = YES;
        NSArray<NSArray *> *items = @[
            @[WQLocalizedNullable(@"System Data"), @"/containers/Data/System", @"cpu", @"pink", NSStringFromSelector(@selector(openSystemData))],
            @[WQLocalizedNullable(@"System Groups"), @"MobileGestalt · Supervision", @"lock.square.stack", @"amber", NSStringFromSelector(@selector(openSystemGroups))],
        ];
        NSMutableArray<WQPrismCardView *> *made = [NSMutableArray new];
        for (NSArray *item in items) {
            WQPrismCardView *card = [[WQPrismCardView alloc] initWithTitle:item[0] meta:item[1] symbol:item[2] tone:item[3] compact:NO];
            card.moreButton.hidden = YES;
            [card addTarget:self action:NSSelectorFromString(item[4]) forControlEvents:UIControlEventTouchUpInside];
            [made addObject:card];
        }
        _systemCards.spacing = _homeLayout == WQHomeLayoutMinimal ? 0 : 10;
        if (_wideHome) {
            // Two columns, lined up with Containers | Tools (Minimal) or the card grid (Flow).
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:made];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.alignment = UIStackViewAlignmentTop;
            row.spacing = _homeLayout == WQHomeLayoutMinimal ? 32 : 10;
            row.distribution = UIStackViewDistributionFillEqually;
            [_systemCards addArrangedSubview:row];
        } else {
            for (WQPrismCardView *card in made) [_systemCards addArrangedSubview:card];
        }
    } else if (wq_system_areas_reachable()) {
        hasRows = YES;
        [_systemRows addArrangedSubview:[self systemRowWithTitle:WQLocalizedNullable(@"System Data")
                                                         subtitle:@"/containers/Data/System"
                                                           symbol:@"cpu"
                                                             tone:@"pink"
                                                         selector:@selector(openSystemData)]];
        [_systemRows addArrangedSubview:[self systemRowWithTitle:WQLocalizedNullable(@"System Groups")
                                                         subtitle:@"MobileGestalt · Supervision"
                                                           symbol:@"lock.square.stack"
                                                             tone:@"amber"
                                                         selector:@selector(openSystemGroups)]];
    }
    _systemSection.hidden = !hasRows;
}

- (UIControl *)systemRowWithTitle:(NSString *)title
                         subtitle:(NSString *)subtitle
                           symbol:(NSString *)symbol
                             tone:(NSString *)tone
                         selector:(SEL)selector
{
    UIControl *row = [UIControl new];
    row.translatesAutoresizingMaskIntoConstraints = NO;

    WQPrismIconTile *icon = [[WQPrismIconTile alloc] initWithSymbol:symbol tone:tone size:30];
    [row addSubview:icon];

    UILabel *name = [UILabel new];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.text = title;
    name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    name.textColor = UIColor.labelColor;
    name.numberOfLines = 1;
    [row addSubview:name];

    UILabel *sub = [UILabel new];
    sub.translatesAutoresizingMaskIntoConstraints = NO;
    sub.text = subtitle;
    sub.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption2];
    sub.textColor = UIColor.secondaryLabelColor;
    sub.numberOfLines = 1;
    sub.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [row addSubview:sub];

    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    chevron.translatesAutoresizingMaskIntoConstraints = NO;
    chevron.tintColor = UIColor.tertiaryLabelColor;
    chevron.image = [chevron.image imageFlippedForRightToLeftLayoutDirection];
    [row addSubview:chevron];

    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintEqualToConstant:54],
        [icon.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [name.topAnchor constraintEqualToAnchor:row.topAnchor constant:7],
        [name.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:9],
        [name.trailingAnchor constraintEqualToAnchor:chevron.leadingAnchor constant:-8],
        [sub.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:1],
        [sub.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],
        [sub.trailingAnchor constraintEqualToAnchor:name.trailingAnchor],
        [chevron.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-6],
        [chevron.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [chevron.widthAnchor constraintEqualToConstant:11],
        [chevron.heightAnchor constraintEqualToConstant:11],
    ]];
    [row addTarget:self action:selector forControlEvents:UIControlEventTouchUpInside];
    return row;
}

- (void)openContainerCard:(WQPrismCardView *)sender
{
    if (sender.tag < 0 || (NSUInteger)sender.tag >= _locations.count) return;
    NSArray<NSString *> *location = _locations[(NSUInteger)sender.tag];
    if ([location[0] isEqualToString:@"System Data"]) {
        [self openSystemData];
        return;
    }
    [self openPath:location[1] title:WQLocalizedNullable(location[0])];
}

- (void)openToolCard:(WQPrismCardView *)sender
{
    switch (sender.tag) {
        case 0: [self openTab:1]; break;
        case 1: [self openTab:2]; break;
        case 2: [self goToPath]; break;
        case 3: [self openTab:3]; break;
        case 4: [self.navigationController pushViewController:[WQPatchViewController new] animated:YES]; break;
        default: break;
    }
}

- (void)openTab:(NSInteger)index
{
    if (self.tabBarController) {
        self.tabBarController.selectedIndex = index;
        return;
    }
    if (index == 1) [self.navigationController pushViewController:[WQAppsViewController new] animated:YES];
    else if (index == 2) [self.navigationController pushViewController:[WQCacheCleanerViewController new] animated:YES];
    else if (index == 3) [self.navigationController pushViewController:[WQPrismVaultViewController new] animated:YES];
}

- (void)openPath:(NSString *)path title:(NSString *)title
{
    WQDirViewController *dir = [[WQDirViewController alloc] initWithPath:path title:title];
    [self.navigationController pushViewController:dir animated:YES];
}

- (void)openSystemData
{
    [self openPath:@"/private/var/containers/Data/System" title:WQLocalizedNullable(@"System Data")];
}

- (void)openSystemGroups
{
    [self.navigationController pushViewController:[WQSystemGroupsViewController new] animated:YES];
}

- (void)openLog
{
    [self.navigationController pushViewController:[WQLogViewController new] animated:YES];
}

- (void)openSettings
{
    WQPrismSettingsViewController *settings = [WQPrismSettingsViewController new];
    WQNavigationController *nav = [[WQNavigationController alloc] initWithRootViewController:settings];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet = nav.sheetPresentationController;
    if (sheet) {
        sheet.detents = @[UISheetPresentationControllerDetent.largeDetent];
        sheet.prefersGrabberVisible = YES;
        sheet.preferredCornerRadius = 32;
    }
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)goToPath
{
    __weak typeof(self) weakSelf = self;
    wq_present_go_to_path(self, ^(NSString *path) { [weakSelf openPath:path title:nil]; });
}

// MARK: Access check

- (void)runHealthCheck
{
    if (_checkingAccess) return;
    _checkingAccess = YES;
    [self updateHealthUI];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQHealthCheck *> *checks = wq_health_run(nil);
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf healthCheckFinished:checks];
        });
    });
}

- (void)healthCheckFinished:(NSArray<WQHealthCheck *> *)checks
{
    _checkingAccess = NO;
    _pendingHealthFailure = nil;
    [self rebuildLocations];
    [self rebuildContainers];
    [self rebuildSystem];
    WQHealthState worst = wq_health_worst(checks);
    if (worst >= WQHealthFailed) _pendingHealthFailure = checks;
    gHealthFailed = worst >= WQHealthFailed;
    [self updateHealthUI];
    if (worst >= WQHealthFailed) _reopenFolder = nil;
    if (worst == WQHealthWarning) {
        // Reopen Last Folder waits for the notice: pushed under an alert it
        // was dropped (and already forgotten).
        __weak typeof(self) weakReopen = self;
        if (![self showHealthWarnings:checks then:^{ [weakReopen reopenLastFolder]; }]) [self reopenLastFolder];
        return;
    }
    if (worst < WQHealthFailed) { [self reopenLastFolder]; return; }
    [self presentPendingHealthFailure];
}

- (void)updateHealthUI
{
    UIColor *tint;
    if (_checkingAccess) {
        tint = UIColor.systemOrangeColor;
        _statusLabel.text = WQLocalizedNullable(@"Checking access…");
    } else if (!_appGroupName.length) {
        tint = UIColor.systemOrangeColor;
        _statusLabel.text = WQLocalizedNullable(@"No App Group");
    } else if (_pendingHealthFailure.count || gHealthFailed) {
        tint = UIColor.systemRedColor;
        _statusLabel.text = WQLocalizedNullable(@"Access check failed.");
    } else {
        tint = UIColor.systemGreenColor;
        _statusLabel.text = WQLocalizedNullable(@"Access check passed.");
    }
    _statusLabel.textColor = tint;
    _statusPill.backgroundColor = [tint colorWithAlphaComponent:0.13];
    _heroSubtitle.text = _appGroupName.length
        ? [NSString stringWithFormat:@"%@\n%@", wq_device_line(), _appGroupName]
        : [NSString stringWithFormat:@"%@\n%@", wq_device_line(), WQLocalizedNullable(@"No App Group")];
    _quickButton.enabled = !_checkingAccess;
    UIButtonConfiguration *cfg = _quickButton.configuration;
    cfg.attributedTitle = WQPrismButtonTitle(_checkingAccess ? WQLocalizedNullable(@"Checking access…") : WQLocalizedNullable(@"Quick Check"));
    _quickButton.configuration = cfg;
}

- (BOOL)healthFailureCanPresent
{
    return wq_start_screen_can_present(self);
}

- (void)presentPendingHealthFailure
{
    NSArray<WQHealthCheck *> *checks = _pendingHealthFailure;
    if (!checks) return;
    if (![self healthFailureCanPresent]) {
        if (_healthRetryScheduled) return;
        _healthRetryScheduled = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf->_healthRetryScheduled = NO;
            [strongSelf presentPendingHealthFailure];
        });
        return;
    }
    _pendingHealthFailure = nil;
    WQHealthViewController *health = [[WQHealthViewController alloc] initWithChecks:checks];
    __weak typeof(self) weakSelf = self;
    health.onPassed = ^(NSArray<WQHealthCheck *> *passed) {
        gHealthFailed = NO;
        [weakSelf rebuildLocations];
        [weakSelf rebuildContainers];
        [weakSelf rebuildSystem];
        [weakSelf updateHealthUI];
        if (wq_health_worst(passed) == WQHealthWarning) [weakSelf showHealthWarnings:passed then:nil];
    };
    WQNavigationController *nav = [[WQNavigationController alloc] initWithRootViewController:health];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    nav.modalInPresentation = YES;
    [(self.tabBarController ?: self.navigationController ?: self) presentViewController:nav animated:YES completion:nil];
}

// Each set of warnings once per build, so the same notice doesn't repeat on
// every launch.
// YES when the notice is shown; `then` runs after its OK.
- (BOOL)showHealthWarnings:(NSArray<WQHealthCheck *> *)checks then:(void (^)(void))then
{
    return wq_start_screen_show_warnings(self, checks, then);
}

- (void)reopenLastFolder
{
    NSDictionary *last = _reopenFolder;
    _reopenFolder = nil;
    wq_start_screen_reopen(self, last);
}

// MARK: Update check

- (void)checkForUpdate
{
    __weak typeof(self) weakSelf = self;
    wq_check_for_update(^(NSString *version) { [weakSelf showUpdateBanner:version]; });
}

- (void)showUpdateBanner:(NSString *)version
{
    if ([_availableVersion isEqualToString:version] && _updateBanner) return;
    _availableVersion = version;
    if (_updateBanner) {
        [_contentStack removeArrangedSubview:_updateBanner];
        [_updateBanner removeFromSuperview];
        _updateBanner = nil;
    }
    UIButtonConfiguration *cfg = [UIButtonConfiguration tintedButtonConfiguration];
    cfg.title = WQLocalizedFormat(@"WQ Files %@ is available", version);
    cfg.image = [UIImage systemImageNamed:@"arrow.down.circle"];
    cfg.imagePadding = 8;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    UIButton *button = [UIButton buttonWithConfiguration:cfg primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://github.com/kolbicz/WQFiles/releases/latest"] options:@{} completionHandler:nil];
    }]];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.heightAnchor constraintEqualToConstant:46].active = YES;
    _updateBanner = button;
    NSUInteger index = [_contentStack.arrangedSubviews indexOfObject:_heroView];
    if (index == NSNotFound) index = 0;
    [_contentStack insertArrangedSubview:button atIndex:index + 1];
}

@end

#pragma mark - Reset Access Cache

// Shared by Settings (both designs) and the startup check screen. `done` runs
// after a successful reset (the startup check retries; Settings tells the user).
static void wq_confirm_reset_access_cache(UIViewController *host, void (^done)(void))
{
    UIAlertController *alert = wq_alert_controller(@"Reset Access Cache?",
        @"Another app that shares WQ Files' App Group (for example one signed with the same tool) can leave its cache folder in a state that blocks sandbox access. This puts it back; nothing is deleted.",
        UIAlertControllerStyleAlert);
    [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    __weak UIViewController *weakHost = host;
    [alert addAction:wq_alert_action(@"Reset", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        NSString *error = nil;
        UIViewController *h = weakHost;
        if (wq_reset_access_cache(&error)) {
            if (done) done();
            else if (h) wq_alert(h, @"Access Cache Reset", @"The access cache was repaired. If folders still stay empty, send the Log.");
            return;
        }
        if (h) wq_alert(h, @"Reset failed", error ?: @"see Log");
    })];
    [host presentViewController:alert animated:YES completion:nil];
}

static NSString *const kWQTroubleshootingHotdogFooter =
    @"hotd0g Local Setup: on iOS 18 and iOS 27 hotd0g needs a FileProvider bookmark; iOS 16/17 need none. With iCloud Drive off, choose a folder under On My iPhone once; the selected folder is not read. Where worse_query already works, this is optional — only for hotd0g's faster direct listing. On iOS 18 and patched iOS 27.3, WQ Files lists app folders through hotd0g instead of scanning all files.";
static NSString *const kWQTroubleshootingResetFooter =
    @"Reset Access Cache: use it when folders stay empty or the startup check says sandbox access failed. It repairs WQ Files' own cache folder in its App Group; nothing is deleted.";

// Two keys: the Reset paragraph is already translated in every table.
static NSString *wq_troubleshooting_footer(void)
{
    return [NSString stringWithFormat:@"%@\n\n%@",
            WQLocalized(kWQTroubleshootingHotdogFooter), WQLocalized(kWQTroubleshootingResetFooter)];
}

// The sandbox-escape route names, for the Troubleshooting row and its chooser.
// They are localization keys; wq_access_route_label keeps the raw names for
// the Log.
static NSString *wq_access_route_name(WQAccessRoute route)
{
    return route == WQAccessRoutePreferHotdog ? WQLocalized(@"Prefer hotd0g")
         : route == WQAccessRouteWorseQueryOnly ? WQLocalized(@"worse_query only")
         : WQLocalized(@"Automatic");
}

static UIViewController *wq_top_view_controller(void);
// On iOS 16/17/18 worse_query does not exist, so a persisted "worse_query only"
// preference is shown (and treated) as Automatic: hotd0g is the only route.
static WQAccessRoute wq_effective_access_route(void)
{
    WQAccessRoute route = wq_access_route();
    if (!wq_worse_query_available() && route == WQAccessRouteWorseQueryOnly) return WQAccessRouteAuto;
    return route;
}

static void wq_setup_hotdog_carrier(UIViewController *host, UIView *source, void (^done)(void));
static void wq_test_hotdog_carrier(UIViewController *host, void (^finish)(BOOL ok, NSUInteger count, NSString *status));

// Access Route chooser (Settings → Troubleshooting, both designs). Lets a
// tester force hotd0g on a device where worse_query would otherwise win, so
// its grant can actually be exercised. `source` anchors the popover on iPad;
// `done` refreshes the row's shown value.
static void wq_choose_access_route(UIViewController *host, UIView *source, void (^done)(void))
{
    UIAlertController *sheet = wq_alert_controller(@"Access Route",
        @"Which sandbox-escape primitive reaches files. Automatic uses worse_query and falls back to hotd0g; Prefer hotd0g tries hotd0g first; worse_query only never uses it. On iOS 16/17/18 worse_query does not exist, so hotd0g is always used (on iOS 18 it needs a FileProvider carrier; iOS 16/17 need none). Where worse_query works, Prefer hotd0g keeps using worse_query if hotd0g has no carrier, so it never asks for a folder.",
        UIAlertControllerStyleActionSheet);
    WQAccessRoute current = wq_effective_access_route();
    BOOL canUseWorseQuery = wq_worse_query_available();
    const WQAccessRoute routes[] = { WQAccessRouteAuto, WQAccessRoutePreferHotdog, WQAccessRouteWorseQueryOnly };
    for (NSUInteger i = 0; i < sizeof(routes) / sizeof(routes[0]); i++) {
        WQAccessRoute r = routes[i];
        if (r == WQAccessRouteWorseQueryOnly && !canUseWorseQuery) continue;   // it cannot work below iOS 26
        NSString *title = r == current ? [wq_access_route_name(r) stringByAppendingString:@"  ✓"] : wq_access_route_name(r);
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *__unused a) {
            wq_set_access_route(r);
            if (done) done();
            // hotd0g is the only route on iOS 18/17 (and patched 27.3+), and
            // Prefer hotd0g needs it everywhere: run the setup or a real test
            // now, instead of leaving the user with an unexplained empty list.
            BOOL needsHotdog = r != WQAccessRouteWorseQueryOnly &&
                (r == WQAccessRoutePreferHotdog || !wq_worse_query_available());
            if (!needsHotdog) return;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIViewController *top = wq_top_view_controller();
                if (!top) return;
                // Test first: the automatic carrier (iCloud Drive) or, on iOS
                // 16/17, no carrier at all may be enough. The folder picker is
                // forced only where hotd0g is the ONLY route (worse_query
                // unavailable). Where worse_query works, hotd0g is just a
                // speed-up, so a missing carrier silently keeps worse_query's
                // listing instead of nagging for a folder.
                BOOL essential = !wq_worse_query_available();
                wq_test_hotdog_carrier(top, ^(BOOL ok, NSUInteger count, NSString *status) {
                    UIViewController *presenter = wq_top_view_controller();
                    if (!presenter) return;
                    (void)count;
                    if (ok) {
                        // Success is silent: the folder lists refreshing is
                        // confirmation enough. Only failures need an alert.
                    } else if (essential && !wq_hotdog_has_carrier()) {
                        wq_setup_hotdog_carrier(presenter, nil, done);
                    } else if (essential) {
                        wq_alert(presenter, @"hotd0g Can't Connect",
                            WQVerbatim(WQLocalizedFormat(@"%@\n\nSee Log for details.", status)));
                    } else {
                        // worse_query still provides access; don't ask for a folder.
                        wq_alert(presenter, @"Using worse_query",
                            @"hotd0g couldn't list the folders without a carrier, so WQ Files keeps using worse_query, which already works here. For the faster direct listing, set up a folder in hotd0g Local Setup.");
                    }
                });
            });
        }]];
    }
    [sheet addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    sheet.popoverPresentationController.sourceView = source ?: host.view;
    sheet.popoverPresentationController.sourceRect = (source ?: host.view).bounds;
    [host presentViewController:sheet animated:YES completion:nil];
}

// The picker needs a delegate that outlives the alert which introduced it.
// Only one setup picker can be active; selecting another item simply replaces
// the saved carrier after the previous picker has finished.
@interface WQHotdogCarrierPicker : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, copy, nullable) void (^completion)(BOOL saved, NSString *error);
@end

static WQHotdogCarrierPicker *gHotdogCarrierPicker;

@implementation WQHotdogCarrierPicker

- (void)finish:(BOOL)saved error:(NSString *)error
{
    void (^completion)(BOOL, NSString *) = self.completion;
    self.completion = nil;
    if (gHotdogCarrierPicker == self) gHotdogCarrierPicker = nil;
    if (completion) completion(saved, error);
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    BOOL saved = urls.firstObject && wq_hotdog_set_carrier_url(urls.firstObject);
    NSString *error = saved ? nil : @"The selected item did not provide a FileProvider bookmark. Choose a folder under On My iPhone or another file provider. See Log for details.";
    [self finish:saved error:error];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller
{
    [self finish:NO error:nil];
}

@end

static void wq_configure_hotdog_carrier_row(UITableViewCell *cell)
{
    UIListContentConfiguration *v = [UIListContentConfiguration valueCellConfiguration];
    v.text = WQLocalized(@"hotd0g Local Setup");
    v.image = [UIImage systemImageNamed:@"folder.badge.plus"];
    // No signature check here: hotd0g connected with development and
    // distribution signatures, with and without com.apple.developer.siri
    // (iPadOS 27.0.1), so only a real connection attempt can tell.
    if (wq_hotdog_has_carrier()) v.secondaryText = WQLocalized(@"Ready");
    else v.secondaryText = WQLocalized(@"Choose On My iPhone folder");
    cell.contentConfiguration = v;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
}

// Connect, resolve a grant and list the app folders, off the main thread.
// Used right after a picker result and by the Access Route chooser so the
// answer is a real result (not "it should work").
static void wq_test_hotdog_carrier(UIViewController *host, void (^finish)(BOOL ok, NSUInteger count, NSString *status))
{
    UIAlertController *waiting = wq_alert_controller(@"Testing hotd0g", @"Connecting to Siri Shortcuts and listing the app folders…", UIAlertControllerStyleAlert);
    [host presentViewController:waiting animated:YES completion:nil];
    // The listing can get stuck in hotd0g's inode walk if the Shortcuts
    // daemon is slow to answer. Report on whichever comes first — the result
    // or a deadline — so the alert never hangs. settle runs once, on the main
    // thread; the background work still finishes and its result is dropped.
    __block BOOL settled = NO;
    void (^settle)(BOOL, NSUInteger, NSString *) = ^(BOOL ok, NSUInteger count, NSString *status) {
        if (settled) return;
        settled = YES;
        UIViewController *presenter = waiting.presentingViewController ?: host;
        [presenter dismissViewControllerAnimated:YES completion:^{ if (finish) finish(ok, count, status); }];
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSString *> *apps = wq_hotdog_list_dir(@"/private/var/mobile/Containers/Data/Application");
        NSString *status = wq_hotdog_status();
        dispatch_async(dispatch_get_main_queue(), ^{ settle(apps != nil, apps.count, status); });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        settle(NO, 0, WQLocalized(@"hotd0g didn't answer in time. The Siri Shortcuts service may be slow or stuck: restart the device (or, jailbroken, kill siriactionsd) and try again; see Log."));
    });
}

static void wq_setup_hotdog_carrier(UIViewController *host, UIView *source, void (^done)(void))
{
    NSString *body = @"Choose any folder under On My iPhone. WQ Files saves its FileProvider bookmark for hotd0g; the folder itself is not read, copied or changed. You only need to do this again if the saved bookmark stops working.";
    UIAlertController *intro = wq_alert_controller(@"Set Up hotd0g Without iCloud", body, UIAlertControllerStyleAlert);
    [intro addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
    __weak UIViewController *weakHost = host;
    [intro addAction:wq_alert_action(@"Choose Folder", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
        UIViewController *h = weakHost;
        if (!h) return;
        WQHotdogCarrierPicker *delegate = [WQHotdogCarrierPicker new];
        gHotdogCarrierPicker = delegate;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
        picker.delegate = delegate;
        picker.allowsMultipleSelection = NO;
        picker.modalPresentationStyle = UIModalPresentationFormSheet;
        delegate.completion = ^(BOOL saved, NSString *error) {
            if (done) done();
            UIViewController *presenter = weakHost;
            if (!presenter) return;
            if (!saved) {
                if (error) wq_alert(presenter, @"Local Setup Failed", error);
                return;
            }
            // A saved bookmark is not proof: exercise the whole chain.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIViewController *top = wq_top_view_controller();
                if (!top) return;
                wq_test_hotdog_carrier(top, ^(BOOL ok, NSUInteger count, NSString *status) {
                    UIViewController *resultHost = wq_top_view_controller();
                    if (!resultHost) return;
                    (void)count;
                    if (ok) {
                        // Success is silent: the saved row showing "Ready" and
                        // the folder lists filling in are confirmation enough.
                    } else wq_alert(resultHost, @"hotd0g Still Can't Connect",
                        WQVerbatim(WQLocalizedFormat(@"The carrier is saved, but hotd0g could not list a folder: %@\n\nSee Log for details.", status)));
                });
            });
        };
        [h presentViewController:picker animated:YES completion:nil];
    })];
    // An alert has no popover on iPhone; these also keep the iPad presentation
    // anchored if this changes to an action sheet later.
    intro.popoverPresentationController.sourceView = source ?: host.view;
    intro.popoverPresentationController.sourceRect = (source ?: host.view).bounds;
    [host presentViewController:intro animated:YES completion:nil];
}

#pragma mark - WQ Prism settings

@implementation WQPrismSettingsViewController {
    // Read off the main thread when the screen appears (keychain, a scan of
    // the inspectors folder), not while a cell is configured.
    NSString *_passwordSummary, *_inspectorsSummary;
}

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) self.title = WQLocalizedNullable(@"Settings");
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQLocalizedNullable(@"Done")
                                                                               style:UIBarButtonItemStylePlain
                                                                              target:self
                                                                              action:@selector(done)];
}

- (void)done
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self.tableView reloadData];
    [self refreshSummaries];
}

// The Sharing Password and Inspectors rows show a state that is read off the
// main thread: at every appearance, and after the password was edited.
- (void)refreshSummaries
{
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *password = WQLocalized(wq_sharing_password() ? @"Fixed" : @"Random each time");
        NSString *inspectors = wq_inspectors_summary();
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) me = weakSelf;
            if (!me) return;
            me->_passwordSummary = password;
            me->_inspectorsSummary = inspectors;
            [me.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    // section 2: Access Route, hotd0g Local Setup, Reset Access Cache (last, and
    // only where worse_query can run: it repairs worse_query's App Group cache)
    return section == 0 ? 11 : section == 1 ? 7 : (wq_worse_query_supported_os() ? 3 : 2);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return section == 2 ? WQLocalized(@"Troubleshooting") : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == 2) return wq_troubleshooting_footer();
    if (section == 1) return WQLocalized(@"Sharing Password: a fixed password for Wi-Fi Sharing instead of a new random one each time. It is kept in the keychain.");
    if (section != 0) return nil;
    return [NSString stringWithFormat:@"%@\n\n%@\n\n%@\n\n%@\n\n%@\n\n%@\n\n%@",
            WQLocalized(@"Allow Deleting: when off, nothing can be deleted: no Delete or swipe to delete in folders and backups, no Clear Data in Apps and no cleaning in the Cache Cleaner. Saving, moving and restoring still work.\n\nShow Item Counts: shows how many items each folder holds. Every subfolder has to be listed for this, which slows down folders with many subfolders, especially in other apps' data."),
            WQLocalized(@"Keep Data Before Restore: restoring an app or file backup first backs up what's there now, so a failed restore can be undone. When off, that backup is deleted once the restore succeeded."),
            WQLocalized(@"Reopen Last Folder: WQ Files starts in the folder you were in. Check for Updates: twice a day WQ Files reads the public release list on GitHub and shows a note when a new version is out; nothing about your device is sent."),
            WQLocalized(@"Theme: the colors of the new design: the built-in ones, a color you pick, or themes you import."),
            WQLocalized(kWQFolderSizesFooter),
            WQLocalized(kWQStoreIconsFooter),
            WQLocalized(kWQShortcutsFooter)];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"prism-settings"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"prism-settings"];
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (indexPath.section == 0 && indexPath.row == 7) {
        UIListContentConfiguration *v = [UIListContentConfiguration valueCellConfiguration];
        v.text = WQLocalizedNullable(@"Theme");
        v.image = [UIImage systemImageNamed:@"paintpalette"];
        WQTheme *theme = wq_active_theme();
        NSString *active = wq_active_theme_id();
        v.secondaryText = theme ? WQVerbatim(theme.name)
            : WQLocalized([active isEqualToString:WQThemeCustomColor] ? @"Custom Color" : @"Default");
        cell.contentConfiguration = v;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 0 && (indexPath.row == 9 || indexPath.row == 10)) {
        wq_configure_shortcuts_row(cell, c, indexPath.row == 9);
        return cell;
    }
    if (indexPath.section == 0 && indexPath.row == 8) {
        c.text = WQLocalizedNullable(@"App Store Icons");
        c.image = [UIImage systemImageNamed:@"app.badge"];
        UISwitch *toggle = [UISwitch new];
        toggle.on = wq_store_icons_enabled();
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
            wq_set_store_icons_enabled(((UISwitch *)action.sender).isOn);
        }] forControlEvents:UIControlEventValueChanged];
        cell.contentConfiguration = c;
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 0) {
        NSArray<NSString *> *titles = @[@"Allow Deleting", @"Show Item Counts", @"Keep Data Before Restore", @"Reopen Last Folder", @"Check for Updates", @"New Design", @"Show Folder Sizes"];
        NSArray<NSString *> *symbols = @[@"trash.slash", @"number", @"clock.arrow.circlepath", @"arrow.uturn.forward", @"arrow.down.circle", @"paintbrush", @"externaldrive"];
        c.text = WQLocalizedNullable(titles[(NSUInteger)indexPath.row]);
        c.image = [UIImage systemImageNamed:symbols[(NSUInteger)indexPath.row]];
        UISwitch *toggle = [UISwitch new];
        toggle.on = indexPath.row == 1 ? wq_show_item_counts()
                   : indexPath.row == 2 ? wq_keep_before_restore()
                   : indexPath.row == 3 ? ![defaults boolForKey:kWQReopenOffPref]
                   : indexPath.row == 4 ? ![defaults boolForKey:kWQUpdateCheckOffPref]
                   : indexPath.row == 5 ? wq_prism_enabled()
                   : indexPath.row == 6 ? wq_show_folder_sizes()
                   : wq_deleting_allowed();
        // The switch lives in a cell this controller owns: no strong self.
        __weak typeof(self) weakSelf = self;
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
            BOOL on = ((UISwitch *)action.sender).isOn;
            if (indexPath.row == 1) [defaults setBool:on forKey:kWQShowItemCountsPref];
            else if (indexPath.row == 6) [defaults setBool:on forKey:kWQShowFolderSizesPref];
            else if (indexPath.row == 2) wq_set_keep_before_restore(on);
            else if (indexPath.row == 3) {
                [defaults setBool:!on forKey:kWQReopenOffPref];
                if (!on) [defaults removeObjectForKey:kWQLastFolderPref];
            } else if (indexPath.row == 4) [defaults setBool:!on forKey:kWQUpdateCheckOffPref];
            else if (indexPath.row == 5) {
                if (!wq_design_switch_allowed(weakSelf, (UISwitch *)action.sender)) return;
                // Settings is a sheet over the tabs: close it, then swap the screens.
                wq_set_prism_enabled(on);
                [weakSelf dismissViewControllerAnimated:YES completion:^{ wq_apply_design(); }];
            }
            else wq_set_deleting_allowed(on);
        }] forControlEvents:UIControlEventValueChanged];
        cell.contentConfiguration = c;
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 2 && indexPath.row == 0) {
        UIListContentConfiguration *v = [UIListContentConfiguration valueCellConfiguration];
        v.text = WQLocalized(@"Access Route");
        v.image = [UIImage systemImageNamed:@"arrow.triangle.branch"];
        v.secondaryText = wq_access_route_name(wq_effective_access_route());
        cell.contentConfiguration = v;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 2 && indexPath.row == 1) {
        wq_configure_hotdog_carrier_row(cell);
        return cell;
    }
    if (indexPath.section == 2) {
        c.text = WQLocalizedNullable(@"Reset Access Cache");
        c.image = [UIImage systemImageNamed:@"arrow.counterclockwise.circle"];
        cell.contentConfiguration = c;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    NSArray<NSString *> *titles = @[@"Language", @"Sharing Password", @"Inspectors", @"Excluded Apps", @"Log", @"Release Notes", @"About"];
    NSArray<NSString *> *symbols = @[@"globe", @"key", @"curlybraces", @"eye.slash", @"doc.plaintext", @"list.bullet.rectangle", @"info.circle"];
    c.text = WQLocalizedNullable(titles[(NSUInteger)indexPath.row]);
    c.image = [UIImage systemImageNamed:symbols[(NSUInteger)indexPath.row]];
    if (indexPath.row == 0) c.secondaryText = wq_language_name(wq_chosen_language());
    if (indexPath.row == 1) c.secondaryText = _passwordSummary;
    if (indexPath.row == 2) c.secondaryText = _inspectorsSummary;
    if (indexPath.row == 3) {
        NSUInteger excluded = wq_excluded_apps().count;
        c.secondaryText = excluded ? [NSNumberFormatter localizedStringFromNumber:@(excluded) numberStyle:NSNumberFormatterDecimalStyle] : nil;
    }
    if (indexPath.row == 6) c.secondaryText = wq_app_version_line();
    cell.contentConfiguration = c;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && indexPath.row == 7) {
        [self.navigationController pushViewController:wq_theme_settings_controller() animated:YES];
        return;
    }
    if (indexPath.section == 0) return;
    if (indexPath.section == 2) {
        __weak typeof(self) weakSelf = self;
        if (indexPath.row == 0) {
            wq_choose_access_route(self, [tableView cellForRowAtIndexPath:indexPath],
                                   ^{ [weakSelf.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone]; });
        } else if (indexPath.row == 1) {
            wq_setup_hotdog_carrier(self, [tableView cellForRowAtIndexPath:indexPath],
                                    ^{ [weakSelf.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone]; });
        } else {
            wq_confirm_reset_access_cache(self, nil);
        }
        return;
    }
    if (indexPath.row == 0) {
        [self.navigationController pushViewController:[WQLanguageViewController new] animated:YES];
    } else if (indexPath.row == 1) {
        __weak typeof(self) weakSelf = self;
        wq_edit_sharing_password(self, ^{ [weakSelf refreshSummaries]; });
    } else if (indexPath.row == 2) {
        wq_open_inspectors_folder(self.navigationController);
    } else if (indexPath.row == 3) {
        [self.navigationController pushViewController:wq_excluded_apps_controller() animated:YES];
    } else if (indexPath.row == 4) {
        [self.navigationController pushViewController:[WQLogViewController new] animated:YES];
    } else if (indexPath.row == 5) {
        wq_open_release_notes(self.navigationController);
    } else {
        NSString *version = [NSString stringWithFormat:@"%@\n\n%@", wq_app_version_line(), wq_credit_line()];
        UIAlertController *alert = wq_alert_controller(@"WQ Files", WQVerbatim(version), UIAlertControllerStyleAlert);
        [alert addAction:wq_alert_action(@"GitHub", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://github.com/kolbicz/WQFiles"] options:@{} completionHandler:nil];
        })];
        [alert addAction:wq_alert_action(@"OK", UIAlertActionStyleCancel, nil)];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

@end

#pragma mark - WQ Prism vault

@implementation WQPrismVaultViewController

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) self.title = WQLocalizedNullable(@"Backups");
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    wq_prism_install_background(self);
    self.tableView.backgroundColor = [UIColor clearColor];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGFloat bottom = wq_content_bottom_inset(self);
    if (fabs(self.tableView.contentInset.bottom - bottom) < 0.5) return;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, bottom, 0);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return 4;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return section == 0 ? WQLocalized(@"Overwritten and deleted files are copied to Backups first (also visible in the Files app). Long-press a backup to restore it.") : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"prism-vault"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"prism-vault"];
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    NSArray<NSString *> *titles = @[@"App Backups", @"File Backups", @"Recently Deleted", @"Patches"];
    NSArray<NSString *> *symbols = @[@"clock.arrow.circlepath", @"archivebox", @"trash.circle", @"bandage.fill"];
    c.text = WQLocalizedNullable(titles[(NSUInteger)indexPath.row]);
    c.image = [UIImage systemImageNamed:symbols[(NSUInteger)indexPath.row]];
    cell.contentConfiguration = c;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.backgroundColor = [UIColor clearColor];
    return cell;
}

#if WQ_TOUCH_TRACE
- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    // One turn later: after the navigation controller's didShow (edge effects).
    dispatch_async(dispatch_get_main_queue(), ^{ [self traceRows]; });
}

- (void)traceRows
{
    UITableView *t = self.tableView;
    for (NSInteger row = 0; row < 3; row++) {
        CGRect r = [t convertRect:[t rectForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]] toView:nil];
        UIView *hit = [self.view.window hitTest:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)) withEvent:nil];
        wq_trace(@"backups appeared: row %ld at %@ is hit by %@", (long)row, wq_trace_rect(r), wq_trace_view(hit));
    }
    UIEdgeInsets i = t.adjustedContentInset;
    wq_trace(@"backups appeared: table %@ offset %.0f inset top %.0f", wq_trace_rect([t convertRect:t.bounds toView:nil]),
             t.contentOffset.y, i.top);
    if (self.navigationController) wq_trace_navigation_bar(self.navigationController, @"backups appeared");
}

- (void)tableView:(UITableView *)tableView didHighlightRowAtIndexPath:(NSIndexPath *)indexPath
{
    (void)tableView;
    wq_trace(@"backups: row %ld highlighted", (long)indexPath.row);
}
#endif

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
#if WQ_TOUCH_TRACE
    wq_trace(@"backups: row %ld selected; pushing (nav %@, top %@, transitioning %d)", (long)indexPath.row,
             self.navigationController ? @"yes" : @"NO", NSStringFromClass(self.navigationController.topViewController.class),
             self.navigationController.transitionCoordinator != nil);
#endif
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 0) {
        [NSFileManager.defaultManager createDirectoryAtPath:wq_app_backup_root() withIntermediateDirectories:YES attributes:nil error:nil];
        UIViewController *next = [[WQDirViewController alloc] initWithPath:wq_app_backup_root() title:WQLocalizedNullable(@"App Backups")];
        [self.navigationController pushViewController:next animated:YES];
    } else if (indexPath.row == 1) {
        [NSFileManager.defaultManager createDirectoryAtPath:wq_backup_root() withIntermediateDirectories:YES attributes:nil error:nil];
        UIViewController *next = [[WQDirViewController alloc] initWithPath:wq_backup_root() title:WQLocalizedNullable(@"File Backups")];
        [self.navigationController pushViewController:next animated:YES];
    } else if (indexPath.row == 2) {
        [self.navigationController pushViewController:[WQRecentlyDeletedViewController new] animated:YES];
    } else {
        [self.navigationController pushViewController:[WQPatchViewController new] animated:YES];
    }
}

@end

#pragma mark - WQ Prism tabs

@interface WQPrismTabController : UITabBarController <UITabBarControllerDelegate>
@end

@implementation WQPrismTabController

- (void)viewDidLoad
{
    [super viewDidLoad];
    WQPrismHomeViewController *home = [WQPrismHomeViewController new];
    WQAppsViewController *apps = [WQAppsViewController new];
    WQCacheCleanerViewController *clean = [WQCacheCleanerViewController new];
    WQPrismVaultViewController *vault = [WQPrismVaultViewController new];

    WQNavigationController *homeNav = [[WQNavigationController alloc] initWithRootViewController:home];
    WQNavigationController *appsNav = [[WQNavigationController alloc] initWithRootViewController:apps];
    WQNavigationController *cleanNav = [[WQNavigationController alloc] initWithRootViewController:clean];
    WQNavigationController *vaultNav = [[WQNavigationController alloc] initWithRootViewController:vault];

    homeNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:WQLocalizedNullable(@"Home")
        image:[UIImage systemImageNamed:@"house.fill"] tag:0];
    appsNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:WQLocalizedNullable(@"Apps")
        image:[UIImage systemImageNamed:@"square.grid.3x3.fill"] tag:1];
    cleanNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:WQLocalizedNullable(@"Clean")
        image:[UIImage systemImageNamed:@"sparkles"] tag:2];
    vaultNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:WQLocalizedNullable(@"Backups")
        image:[UIImage systemImageNamed:@"clock.arrow.circlepath"] tag:3];

    self.viewControllers = @[homeNav, appsNav, cleanNav, vaultNav];
    self.selectedIndex = 0;
    self.delegate = self;
    self.tabBar.tintColor = wq_theme_accent();
    // One bar on every tab. Home is a plain scroll view, so UIKit kept its
    // bar in the see-through "end of the content" look while the list tabs
    // showed it blurred; now it is blurred everywhere, also at the end.
    UITabBarAppearance *bar = [UITabBarAppearance new];
    [bar configureWithDefaultBackground];
    self.tabBar.standardAppearance = bar;
    self.tabBar.scrollEdgeAppearance = bar;
    __weak typeof(self) weakSelf = self;
    [NSNotificationCenter.defaultCenter addObserverForName:WQThemeChangedNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *__unused n) { weakSelf.tabBar.tintColor = wq_theme_accent(); }];
}

- (BOOL)tabBarController:(UITabBarController *)tabBarController shouldSelectViewController:(UIViewController *)viewController
{
    if (viewController != tabBarController.selectedViewController) return YES;
    if (![viewController isKindOfClass:WQNavigationController.class]) return YES;
    // It asked: the pop waits for the answer.
    return ![(WQNavigationController *)viewController wq_confirmLeavingEditorForHome];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (self.viewControllers.count > 2) {
        WQNavigationController *cleanNav = self.viewControllers[2];
        cleanNav.tabBarItem.title = WQLocalizedNullable(@"Clean");
    }
}

@end

#pragma mark - Classic start screen

// The design from before WQ Prism, kept as a choice in Settings (New Design off).
@interface WQRootViewController : UITableViewController
@end

@implementation WQRootViewController {
    NSArray<NSArray<NSString *> *> *_locations;  // title, path, symbol
    // Kept between visits so Apps and the Cache Cleaner show their last list
    // right away instead of scanning every container again.
    WQAppsViewController *_apps;
    WQCacheCleanerViewController *_cacheCleaner;
    BOOL _checkingAccess;
    // A failed startup check waits here until the start screen is in front
    // with nothing presented over it.
    NSArray<WQHealthCheck *> *_pendingHealthFailure;
    BOOL _sawStartup;
    BOOL _healthRetryScheduled;
    NSDictionary *_reopenFolder;   // the last folder, opened once the startup check passed
    NSString *_availableVersion;   // a newer release on GitHub
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    if (!_apps.parentViewController) _apps = nil;
    if (!_cacheCleaner.parentViewController) _cacheCleaner = nil;
}

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        self.title = WQLocalizedNullable(@"WQ Files");
        [self rebuildLocations];
    }
    return self;
}

- (void)rebuildLocations
{
    _locations = wq_container_locations();
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.navigationItem.leftBarButtonItem = wq_recent_bar_button(self);
    self.tableView.tableFooterView = [self authorFooter];
    dispatch_async(wq_io(), ^{
        NSString *recovery = wq_recover_interrupted_restore();
        if (recovery) {
            dispatch_async(dispatch_get_main_queue(), ^{
                wq_alert(self, @"Restore recovery", recovery);
            });
        }
        (void)wq_app_group();   // resolves (and logs) the group off the main thread
    });
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    // The Language row shows the choice made in the language list.
    if (self.isViewLoaded && self.tableView.numberOfSections > 2)
        [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:3 inSection:2]] withRowAnimation:UITableViewRowAnimationNone];
}

// The startup check (WQHealth), once the start screen is on screen: it runs
// in the background so nothing waits for it, and browsing stays possible. A
// failure covers the app with WQHealthViewController once the user is back
// on the start screen with nothing open over it (never over an action, a
// confirmation or a progress sheet); warnings are shown once per build.
- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [self presentPendingHealthFailure];
    if (wq_startup_checked) {
        if (!_sawStartup) {   // built by a design switch: the banner is per screen
            _sawStartup = YES;
            [self checkForUpdate];
        }
        // Back on the start screen: nothing to reopen next time.
        _reopenFolder = nil;
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQLastFolderPref];
        return;
    }
    wq_startup_checked = YES;
    _sawStartup = YES;
    NSDictionary *last = [NSUserDefaults.standardUserDefaults dictionaryForKey:kWQLastFolderPref];
    if (![NSUserDefaults.standardUserDefaults boolForKey:kWQReopenOffPref] && [last[@"path"] isKindOfClass:NSString.class])
        _reopenFolder = last;
    [self checkForUpdate];
    _checkingAccess = YES;
    // A spinner in the bar while it runs: unlike a text row, it doesn't move
    // the list when it goes away.
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithFrame:CGRectZero];
    [spinner sizeToFit];
    [spinner startAnimating];
    spinner.accessibilityLabel = WQLocalized(@"Checking access…");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:spinner];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQHealthCheck *> *checks = wq_health_run(nil);
        dispatch_async(dispatch_get_main_queue(), ^{ [self healthCheckFinished:checks]; });
    });
}

- (void)healthCheckFinished:(NSArray<WQHealthCheck *> *)checks
{
    _checkingAccess = NO;
    self.navigationItem.rightBarButtonItem = nil;
    [self rebuildLocations];   // App Bundles depends on the result
    [self.tableView reloadData];
    WQHealthState worst = wq_health_worst(checks);
    gHealthFailed = worst >= WQHealthFailed;
    if (worst >= WQHealthFailed) _reopenFolder = nil;
    if (worst == WQHealthWarning) {
        // Reopen Last Folder waits for the notice: pushed under an alert it
        // was dropped (and already forgotten).
        __weak typeof(self) weakReopen = self;
        if (![self showHealthWarnings:checks then:^{ [weakReopen reopenLastFolder]; }]) [self reopenLastFolder];
        return;
    }
    if (worst < WQHealthFailed) { [self reopenLastFolder]; return; }
    _pendingHealthFailure = checks;
    [self presentPendingHealthFailure];
}

// Reopens the folder that was in front when WQ Files was last used, but only
// after the startup check passed and while the start screen is still idle
// (if the user already went somewhere, they're not interrupted).
- (void)reopenLastFolder
{
    NSDictionary *last = _reopenFolder;
    _reopenFolder = nil;
    wq_start_screen_reopen(self, last);
}

// Check for Updates: at most every 12 hours, one request for the public
// source.json on GitHub (no data about the device is sent). A newer version
// shows a banner at the top of the start screen.
- (void)checkForUpdate
{
    __weak typeof(self) weakSelf = self;
    wq_check_for_update(^(NSString *version) { [weakSelf showUpdateBanner:version]; });
}

- (void)showUpdateBanner:(NSString *)version
{
    if ([_availableVersion isEqualToString:version]) return;
    _availableVersion = version;
    UIButtonConfiguration *config = [UIButtonConfiguration tintedButtonConfiguration];
    config.title = WQLocalizedFormat(@"WQ Files %@ is available", version);
    config.image = [UIImage systemImageNamed:@"arrow.down.circle"];
    config.imagePadding = 8;
    config.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://github.com/kolbicz/WQFiles/releases/latest"]
                                         options:@{} completionHandler:nil];
    }]];
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 60)];
    button.frame = CGRectMake(16, 8, width - 32, 44);
    button.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [box addSubview:button];
    self.tableView.tableHeaderView = box;
}

// Idle: the start screen is the visible screen, the app is active and
// nothing (alert, sheet, scan window) is presented.
- (BOOL)healthFailureCanPresent
{
    return wq_start_screen_can_present(self);
}

- (void)presentPendingHealthFailure
{
    NSArray<WQHealthCheck *> *checks = _pendingHealthFailure;
    if (!checks) return;
    if (![self healthFailureCanPresent]) {
        static BOOL logged;
        if (!logged) {
            logged = YES;
            wq_log(@"health: check failed; the result is shown when the start screen is back in front");
        }
        if (_healthRetryScheduled) return;
        _healthRetryScheduled = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf->_healthRetryScheduled = NO;
            [strongSelf presentPendingHealthFailure];
        });
        return;
    }
    _pendingHealthFailure = nil;
    WQHealthViewController *health = [[WQHealthViewController alloc] initWithChecks:checks];
    __weak typeof(self) weakSelf = self;
    health.onPassed = ^(NSArray<WQHealthCheck *> *passed) {
        gHealthFailed = NO;
        [weakSelf rebuildLocations];
        [weakSelf.tableView reloadData];
        if (wq_health_worst(passed) == WQHealthWarning) [weakSelf showHealthWarnings:passed then:nil];
    };
    WQNavigationController *nav = [[WQNavigationController alloc] initWithRootViewController:health];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    nav.modalInPresentation = YES;
    [(self.navigationController ?: self) presentViewController:nav animated:YES completion:nil];
}

// Each set of warnings once per build, so the same notice doesn't repeat on
// every launch.
// YES when the notice is shown; `then` runs after its OK.
- (BOOL)showHealthWarnings:(NSArray<WQHealthCheck *> *)checks then:(void (^)(void))then
{
    return wq_start_screen_show_warnings(self, checks, then);
}

// "by kolbicz" with GitHub and X links, under the last section.
- (UIView *)authorFooter
{
    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 128)];
    UILabel *by = [UILabel new];
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    by.text = WQLocalizedFormat(@"WQ Files %@ (%@) by kolbicz",
               info[@"CFBundleShortVersionString"] ?: @"?", wq_app_build_tag());
    by.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    by.textColor = UIColor.secondaryLabelColor;

    UIButton *(^link)(NSString *, NSString *, NSString *) = ^UIButton *(NSString *title, NSString *symbol, NSString *url) {
        UIButtonConfiguration *cfg = [UIButtonConfiguration tintedButtonConfiguration];
        cfg.title = title;
        cfg.image = [UIImage systemImageNamed:symbol];
        cfg.imagePadding = 6;
        cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        cfg.buttonSize = UIButtonConfigurationSizeSmall;
        return [UIButton buttonWithConfiguration:cfg primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:url] options:@{} completionHandler:nil];
        }]];
    };
    UIStackView *links = [[UIStackView alloc] initWithArrangedSubviews:@[
        link(@"GitHub", @"chevron.left.forwardslash.chevron.right", @"https://github.com/kolbicz"),
        link(@"@_kolbicz", @"at", @"https://x.com/_kolbicz"),
    ]];
    links.spacing = 12;

    UIButtonConfiguration *creditCfg = [UIButtonConfiguration plainButtonConfiguration];
    creditCfg.attributedTitle = [[NSAttributedString alloc] initWithString:wq_credit_line()
        attributes:@{NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]}];
    creditCfg.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
    creditCfg.buttonSize = UIButtonConfigurationSizeSmall;
    UIButton *credit = wq_credit_button(creditCfg);

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[by, links, credit]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:footer.centerXAnchor],
        [stack.topAnchor constraintEqualToAnchor:footer.topAnchor constant:8],
    ]];
    return footer;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 4; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    // System Groups is the extra last row, on iOS 27 only.
    if (section == 3) return wq_worse_query_supported_os() ? 3 : 2;   // Access Route, hotd0g Local Setup, Reset Access Cache (worse_query only)
    if (section == 2) return 12;   // row 7: Sharing Password, row 8: Show Folder Sizes, row 9: App Store Icons, rows 10 and 11: Shortcuts read and change
    return section == 0 ? (NSInteger)_locations.count + (wq_system_areas_reachable() ? 1 : 0) : 11;   // row 10: Release Notes
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (section == 3) return WQLocalized(@"Troubleshooting");
    return section == 0 ? WQLocalized(@"Containers") : section == 1 ? WQLocalized(@"Tools") : WQLocalized(@"Settings");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == 3) return wq_troubleshooting_footer();
    if (section == 0 && wq_unreachable_areas_note())
        return wq_unreachable_areas_note();
    if (section == 2)
        return [NSString stringWithFormat:@"%@\n\n%@",
                WQLocalized(@"Allow Deleting: when off, nothing can be deleted: no Delete or swipe to delete in folders and backups, no Clear Data in Apps and no cleaning in the Cache Cleaner. Saving, moving and restoring still work.\n\nShow Item Counts: shows how many items each folder holds. Every subfolder has to be listed for this, which slows down folders with many subfolders, especially in other apps' data."),
                [NSString stringWithFormat:@"%@\n\n%@", WQLocalized(@"Keep Data Before Restore: restoring an app or file backup first backs up what's there now, so a failed restore can be undone. When off, that backup is deleted once the restore succeeded."),
                 [NSString stringWithFormat:@"%@\n\n%@\n\n%@", WQLocalized(@"Reopen Last Folder: WQ Files starts in the folder you were in. Check for Updates: twice a day WQ Files reads the public release list on GitHub and shows a note when a new version is out; nothing about your device is sent."),
                  WQLocalized(@"Sharing Password: a fixed password for Wi-Fi Sharing instead of a new random one each time. It is kept in the keychain."),
                  [NSString stringWithFormat:@"%@\n\n%@\n\n%@", WQLocalized(kWQFolderSizesFooter), WQLocalized(kWQStoreIconsFooter), WQLocalized(kWQShortcutsFooter)]]]];
    return section == 1
        ? WQLocalized(@"Overwritten and deleted files are copied to Backups first (also visible in the Files app). Long-press a backup to restore it.")
        : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"r"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"r"];
    UIListContentConfiguration *c = cell.defaultContentConfiguration;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.section == 3 && indexPath.row == 0) {
        UIListContentConfiguration *v = [UIListContentConfiguration valueCellConfiguration];
        v.text = WQLocalized(@"Access Route");
        v.image = [UIImage systemImageNamed:@"arrow.triangle.branch"];
        v.secondaryText = wq_access_route_name(wq_effective_access_route());
        cell.contentConfiguration = v;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 3 && indexPath.row == 1) {
        wq_configure_hotdog_carrier_row(cell);
        return cell;
    }
    if (indexPath.section == 3) {
        c.text = WQLocalized(@"Reset Access Cache");
        c.image = [UIImage systemImageNamed:@"arrow.counterclockwise.circle"];
        cell.contentConfiguration = c;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    if (indexPath.section == 2 && indexPath.row == 7) {
        UIListContentConfiguration *v = [UIListContentConfiguration valueCellConfiguration];
        v.text = WQLocalized(@"Sharing Password");
        v.image = [UIImage systemImageNamed:@"key"];
        v.secondaryText = WQLocalized(wq_sharing_password() ? @"Fixed" : @"Random each time");
        cell.contentConfiguration = v;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 2 && indexPath.row == 3) {
        UIListContentConfiguration *v = [UIListContentConfiguration valueCellConfiguration];
        v.text = WQLocalized(@"Language");
        v.image = [UIImage systemImageNamed:@"globe"];
        v.secondaryText = wq_language_name(wq_chosen_language());
        cell.contentConfiguration = v;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 2 && (indexPath.row == 10 || indexPath.row == 11)) {
        wq_configure_shortcuts_row(cell, c, indexPath.row == 10);
        return cell;
    }
    if (indexPath.section == 2 && indexPath.row == 9) {
        c.text = WQLocalized(@"App Store Icons");
        c.image = [UIImage systemImageNamed:@"app.badge"];
        UISwitch *toggle = [UISwitch new];
        toggle.on = wq_store_icons_enabled();
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
            wq_set_store_icons_enabled(((UISwitch *)action.sender).isOn);
        }] forControlEvents:UIControlEventValueChanged];
        cell.contentConfiguration = c;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 2) {
        cell.accessoryType = UITableViewCellAccessoryNone;
        NSInteger row = indexPath.row;
        // Rows 0-2, 4-6 and 8 are switches; row 3 is Language, row 7 Sharing Password (above).
        NSUInteger index = (NSUInteger)(row == 8 ? 6 : row > 3 ? row - 1 : row);
        c.text = WQLocalized(@[@"Allow Deleting", @"Show Item Counts", @"Keep Data Before Restore", @"Reopen Last Folder", @"Check for Updates", @"New Design", @"Show Folder Sizes"][index]);
        c.image = [UIImage systemImageNamed:@[@"trash.slash", @"number", @"clock.arrow.circlepath", @"arrow.uturn.forward", @"arrow.down.circle", @"paintbrush", @"externaldrive"][index]];
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        UISwitch *toggle = [UISwitch new];
        toggle.on = row == 1 ? wq_show_item_counts() : row == 2 ? wq_keep_before_restore()
                  : row == 4 ? ![defaults boolForKey:kWQReopenOffPref] : row == 5 ? ![defaults boolForKey:kWQUpdateCheckOffPref]
                  : row == 6 ? wq_prism_enabled()
                  : row == 8 ? wq_show_folder_sizes()
                  : wq_deleting_allowed();
        __weak typeof(self) weakSelf = self;   // the switch lives in a cell this controller owns
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
            BOOL on = ((UISwitch *)action.sender).isOn;
            if (row == 1) [defaults setBool:on forKey:kWQShowItemCountsPref];
            else if (row == 8) [defaults setBool:on forKey:kWQShowFolderSizesPref];
            else if (row == 2) wq_set_keep_before_restore(on);
            else if (row == 4) { [defaults setBool:!on forKey:kWQReopenOffPref]; if (!on) [defaults removeObjectForKey:kWQLastFolderPref]; }
            else if (row == 5) [defaults setBool:!on forKey:kWQUpdateCheckOffPref];
            else if (row == 6) {
                if (!wq_design_switch_allowed(weakSelf, (UISwitch *)action.sender)) return;
                wq_set_prism_enabled(on); wq_apply_design();
            }
            else wq_set_deleting_allowed(on);
        }] forControlEvents:UIControlEventValueChanged];
        cell.contentConfiguration = c;
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 0) {
        if ((NSUInteger)indexPath.row < _locations.count) {
            NSArray *loc = _locations[(NSUInteger)indexPath.row];
            c.text = WQLocalizedNullable(loc[0]);
            c.image = [UIImage systemImageNamed:loc[2]];
        } else {
            c.text = WQLocalizedNullable(@"System Groups");
            c.image = [UIImage systemImageNamed:@"lock.square.stack"];
        }
    } else {
        NSArray *tools = @[@[@"Apps", @"square.grid.3x3"], @[@"Cache Cleaner", @"trash"], @[@"Go to Path…", @"arrow.right.circle"],
                           @[@"App Backups", @"clock.arrow.circlepath"], @[@"Backups", @"clock.arrow.circlepath"],
                           @[@"Recently Deleted", @"trash.circle"], @[@"Log", @"doc.plaintext"], @[@"Favorites", @"star"],
                           @[@"Recent", @"clock"], @[@"Inspectors", @"curlybraces"],
                           @[@"Patches", @"bandage.fill"], @[@"Release Notes", @"list.bullet.rectangle"]];
        c.text = WQLocalizedNullable(tools[(NSUInteger)indexPath.row][0]);
        c.image = [UIImage systemImageNamed:tools[(NSUInteger)indexPath.row][1]];
    }
    cell.contentConfiguration = c;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2 && indexPath.row == 3) {
        [self.navigationController pushViewController:[WQLanguageViewController new] animated:YES];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 7) {
        __weak UITableView *table = tableView;
        wq_edit_sharing_password(self, ^{ [table reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone]; });
        return;
    }
    if (indexPath.section == 3) {
        __weak typeof(self) weakSelf = self;
        if (indexPath.row == 0) {
            wq_choose_access_route(self, [tableView cellForRowAtIndexPath:indexPath],
                                   ^{ [weakSelf.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone]; });
        } else if (indexPath.row == 1) {
            wq_setup_hotdog_carrier(self, [tableView cellForRowAtIndexPath:indexPath],
                                    ^{ [weakSelf.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone]; });
        } else {
            wq_confirm_reset_access_cache(self, nil);
        }
        return;
    }
    if (indexPath.section == 2) return;
    UIViewController *next = nil;
    if (indexPath.section == 0) {
        if ((NSUInteger)indexPath.row < _locations.count) {
            NSArray *loc = _locations[(NSUInteger)indexPath.row];
            next = [[WQDirViewController alloc] initWithPath:loc[1] title:WQLocalizedNullable(loc[0])];
        } else {
            next = [WQSystemGroupsViewController new];
        }
    } else if (indexPath.row == 0) {
        if (!_apps || _apps.parentViewController) _apps = [WQAppsViewController new];
        next = _apps;
    } else if (indexPath.row == 1) {
        if (!_cacheCleaner || _cacheCleaner.parentViewController) _cacheCleaner = [WQCacheCleanerViewController new];
        next = _cacheCleaner;
    } else if (indexPath.row == 2) {
        [self goToPath];
        return;
    } else if (indexPath.row == 3) {
        [NSFileManager.defaultManager createDirectoryAtPath:wq_app_backup_root() withIntermediateDirectories:YES attributes:nil error:nil];
        next = [[WQDirViewController alloc] initWithPath:wq_app_backup_root() title:WQLocalizedNullable(@"App Backups")];
    } else if (indexPath.row == 4) {
        [NSFileManager.defaultManager createDirectoryAtPath:wq_backup_root() withIntermediateDirectories:YES attributes:nil error:nil];
        next = [[WQDirViewController alloc] initWithPath:wq_backup_root() title:WQLocalizedNullable(@"Backups")];
    } else if (indexPath.row == 5) {
        next = [WQRecentlyDeletedViewController new];
    } else if (indexPath.row == 7) {
        next = [WQFavoritesViewController new];
    } else if (indexPath.row == 8) {
        next = [WQRecentsViewController new];
    } else if (indexPath.row == 9) {
        wq_open_inspectors_folder(self.navigationController);
        return;
    } else if (indexPath.row == 10) {
        next = [WQPatchViewController new];
    } else if (indexPath.row == 11) {
        wq_open_release_notes(self.navigationController);
        return;
    } else {
        next = [WQLogViewController new];
    }
    [self.navigationController pushViewController:next animated:YES];
}

- (void)goToPath
{
    __weak typeof(self) weakSelf = self;
    wq_present_go_to_path(self, ^(NSString *path) {
        [weakSelf.navigationController pushViewController:[[WQDirViewController alloc] initWithPath:path title:nil] animated:YES];
    });
}

@end

#pragma mark - Startup check

// The startup check runs in the background while the start screen is up
// (WQPrismHomeViewController). When something essential fails, this screen covers
// the app with what failed; it only goes away through Try Again (when the
// check then passes) or Continue Anyway. (Declared before the start screen.)

@implementation WQHealthViewController {
    NSArray<WQHealthCheck *> *_checks;
    NSString *_stage;
    BOOL _running;
}

- (instancetype)initWithChecks:(NSArray<WQHealthCheck *> *)checks
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) _checks = [checks copy];
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQLocalizedNullable(@"WQ Files");
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.tableView.tableHeaderView = wq_device_header(self.view.bounds.size.width);
}

- (void)retry
{
    if (_running) return;
    _running = YES;
    _stage = WQLocalized(@"Checking access…");
    [self.tableView reloadData];
    wq_enumerate_invalidate();
    wq_display_names_reset_miss();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *checks = wq_health_run(^(NSString *text) {
            dispatch_async(dispatch_get_main_queue(), ^{ self->_stage = text; [self.tableView reloadData]; });
        });
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_running = NO;
            self->_checks = checks;
            if (wq_health_worst(checks) < WQHealthFailed) {
                void (^passed)(NSArray *) = self.onPassed;
                [self dismissViewControllerAnimated:YES completion:^{ if (passed) passed(checks); }];
                return;
            }
            [self.tableView reloadData];
        });
    });
}

// The buttons under the checks: 0 Try Again, 1 Log, 3 Signing Help (when
// the App Group is missing), 4 Reset Access Cache (when no folder opens),
// 5 hotd0g Local Setup (where worse_query does not exist), 2 Continue Anyway.
- (NSArray<NSNumber *> *)actions
{
    BOOL noGroup = _checks.count && _checks[0].state == WQHealthFailed;
    BOOL noAccess = NO;
    for (WQHealthCheck *c in _checks)
        if ([c.key isEqualToString:@"Sandbox access"] && c.state == WQHealthFailed) noAccess = YES;
    if (noGroup) return @[@0, @1, @3, @2];
    BOOL needsHotdog = !wq_worse_query_available();
    NSMutableArray<NSNumber *> *actions = [@[@0] mutableCopy];
    if (needsHotdog) [actions addObject:@5];
    // Resetting the access cache can't help where worse_query does not run.
    else if (noAccess && !wq_worse_query_patched()) [actions addObject:@4];
    [actions addObjectsFromArray:@[@1, @2]];
    return actions;
}

- (void)resetAccessCache
{
    __weak typeof(self) weakSelf = self;
    wq_confirm_reset_access_cache(self, ^{ [weakSelf retry]; });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return _running ? 1 : 2; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (_running) return 1;
    return section == 0 ? (NSInteger)_checks.count : (NSInteger)self.actions.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return !_running && section == 0 ? WQLocalized(@"WQ Files can't work properly here") : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (_running) return nil;
    if (section == 0)
        return WQLocalized(@"WQ Files stopped here instead of showing empty or wrong lists. A new iOS version can block its sandbox access; please send the Log with your device and iOS version.");
    return WQLocalized(@"Continue Anyway opens WQ Files as it is: lists may be empty or wrong, and nothing should be restored or deleted based on them.");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"h"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"h"];
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (_running) {
        c.text = _stage;
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithFrame:CGRectZero];
        [spinner sizeToFit];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    } else if (indexPath.section == 0) {
        WQHealthCheck *check = _checks[(NSUInteger)indexPath.row];
        NSArray *symbols = @[@"checkmark.circle.fill", @"minus.circle", @"exclamationmark.triangle.fill", @"xmark.octagon.fill"];
        NSArray *colors = @[UIColor.systemGreenColor, UIColor.secondaryLabelColor, UIColor.systemOrangeColor, UIColor.systemRedColor];
        c.text = check.title;
        c.secondaryText = check.detail;
        c.secondaryTextProperties.numberOfLines = 0;
        c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
        c.image = [UIImage systemImageNamed:symbols[(NSUInteger)check.state]];
        c.imageProperties.tintColor = colors[(NSUInteger)check.state];
    } else {
        NSArray *titles = @[@"Try Again", @"Log", @"Continue Anyway", @"Signing Help", @"Reset Access Cache", @"hotd0g Local Setup"];
        NSUInteger action = self.actions[(NSUInteger)indexPath.row].unsignedIntegerValue;
        c = [UIListContentConfiguration cellConfiguration];
        c.text = WQLocalized(titles[action]);
        c.textProperties.color = action == 2 ? UIColor.systemRedColor : self.view.tintColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    cell.contentConfiguration = c;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_running || indexPath.section != 1) return;
    switch (self.actions[(NSUInteger)indexPath.row].integerValue) {
        case 0:
            [self retry];
            break;
        case 1:
            [self.navigationController pushViewController:[WQLogViewController new] animated:YES];
            break;
        case 3:
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://github.com/kolbicz/WQFiles#signing-the-app-group"]
                                             options:@{} completionHandler:nil];
            break;
        case 4:
            [self resetAccessCache];
            break;
        case 5: {
            __weak typeof(self) weakSelf = self;
            wq_setup_hotdog_carrier(self, nil, ^{ [weakSelf retry]; });
            break;
        }
        default: {
            UIAlertController *alert = wq_alert_controller(@"Continue Anyway?",
                @"Lists may be empty or wrong. Don't restore, clean or delete anything based on them.", UIAlertControllerStyleAlert);
            [alert addAction:wq_alert_action(@"Cancel", UIAlertActionStyleCancel, nil)];
            [alert addAction:wq_alert_action(@"Continue", UIAlertActionStyleDestructive, ^(UIAlertAction *__unused a) {
                wq_log(@"health: the user continued despite failed checks");
                [self dismissViewControllerAnimated:YES completion:nil];
            })];
            [self presentViewController:alert animated:YES completion:nil];
        }
    }
}

@end

#pragma mark - App

// Sideloading tools can ignore MinimumOSVersion. Keep versions below the
// deployment minimum out of the scanning and file-access code entirely.
static BOOL wq_ios_supported(void)
{
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 15;
}

@interface WQUnsupportedViewController : UIViewController
@end

@implementation WQUnsupportedViewController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *version = os.patchVersion
        ? [NSString stringWithFormat:@"%ld.%ld.%ld", (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion]
        : [NSString stringWithFormat:@"%ld.%ld", (long)os.majorVersion, (long)os.minorVersion];

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark.triangle.fill"]];
    icon.tintColor = UIColor.systemOrangeColor;
    icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:52 weight:UIImageSymbolWeightSemibold];
    icon.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *title = [UILabel new];
    title.text = WQLocalizedFormat(@"iOS %@ isn't supported", version);
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    title.adjustsFontForContentSizeCategory = YES;
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 0;

    UILabel *body = [UILabel new];
    // This screen is reachable only when a sideloader ignores MinimumOSVersion.
    // Keep the rare legacy fallback accurate without reusing the obsolete 26/27 text.
    body.text = WQLocalized(@"WQ Files requires iOS 15 or later.");
    body.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    body.adjustsFontForContentSizeCategory = YES;
    body.textColor = UIColor.secondaryLabelColor;
    body.textAlignment = NSTextAlignmentCenter;
    body.numberOfLines = 0;

    UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
    config.title = WQLocalized(@"Cyanide on GitHub");
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *cyanide = [UIButton buttonWithConfiguration:config primaryAction:[UIAction actionWithHandler:^(UIAction *__unused a) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://github.com/kolbicz/Cyanide"] options:@{} completionHandler:nil];
    }]];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title, body, cyanide]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 16;
    [stack setCustomSpacing:28 afterView:body];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *g = self.view.readableContentGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:8],
        [stack.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-8],
        [stack.centerYAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerYAnchor],
    ]];
    wq_log(@"iOS %@ is below the iOS 16 deployment minimum; nothing is scanned", version);
}

@end

static UIViewController *wq_make_root_view_controller(void)
{
    if (!wq_ios_supported()) return [WQUnsupportedViewController new];
    if (wq_prism_enabled()) return [WQPrismTabController new];
    return [[WQNavigationController alloc] initWithRootViewController:[WQRootViewController new]];
}

static UIViewController *wq_top_view_controller(void);

@interface WQSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

static BOOL wq_crashed_last_run_take(void);

@implementation WQSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
#if WQ_TOUCH_TRACE
    UIWindow *window = [[WQTraceWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    wq_trace(@"touch trace on; LiveContainer %@; AssistiveTouch %@", getenv("LC_HOME_PATH") ? @"yes" : @"no",
             UIAccessibilityIsAssistiveTouchRunning() ? @"on" : @"off");
#else
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
#endif
    window.rootViewController = wq_make_root_view_controller();
    wq_prepare_patch_storage();
    [window makeKeyAndVisible];
    self.window = window;
    [self applyThemeTint];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applyThemeTint)
                                               name:WQThemeChangedNotification object:nil];
    if (options.URLContexts.count) [self scene:scene openURLContexts:options.URLContexts];
    if (wq_crashed_last_run_take()) {
        // Once the first screen is up; a report nobody hears of helps nobody.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *top = wq_top_view_controller();
            if (top) wq_alert(top, @"WQ Files Quit Unexpectedly",
                              @"The last run ended in a crash. The crash report is in the Log. Sharing it in a GitHub issue helps to get the cause fixed.");
        });
    }
}

// A theme's accent colors the whole window (the iPad's floating tab bar only
// follows the window); without one, the system default stays.
- (void)applyThemeTint
{
    WQTheme *theme = wq_active_theme();
    BOOL accent = [theme appearanceDark:YES].accent || [theme appearanceDark:NO].accent;
    self.window.tintColor = accent ? wq_theme_accent() : nil;
}

// A .wqtheme or inspector .zip opened with WQ Files (share sheet, Files app).
- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)contexts
{
    for (UIOpenURLContext *context in contexts) {
        NSURL *url = context.URL;
        if (!url.isFileURL) continue;
        NSString *ext = url.pathExtension.lowercaseString;
        if ([ext isEqualToString:@"wqtheme"])
            dispatch_async(dispatch_get_main_queue(), ^{ wq_import_theme_url(wq_top_view_controller(), url); });
        else if ([ext isEqualToString:@"zip"])   // a custom inspector (#45)
            dispatch_async(dispatch_get_main_queue(), ^{ wq_install_inspector_url(wq_top_view_controller(), url); });
    }
}

@end

static BOOL wq_controller_has_unsaved(UIViewController *vc)
{
    if (!vc) return NO;
    if ([vc conformsToProtocol:@protocol(WQUnsavedEditing)] &&
        [(UIViewController<WQUnsavedEditing> *)vc wq_needsLeaveConfirmation]) return YES;
    for (UIViewController *child in vc.childViewControllers)   // every tab and every screen of a stack
        if (wq_controller_has_unsaved(child)) return YES;
    return vc.presentedViewController && vc.presentedViewController.presentingViewController == vc
        && wq_controller_has_unsaved(vc.presentedViewController);
}

// An editor in any window (any tab, under any sheet) with unsaved changes or
// a save under way: switching the design would throw it away.
static BOOL wq_any_unsaved_editor(void)
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene.delegate isKindOfClass:WQSceneDelegate.class]) continue;
        if (wq_controller_has_unsaved(((WQSceneDelegate *)scene.delegate).window.rootViewController)) return YES;
    }
    return NO;
}

// The New Design switch: refused (and turned back) while an editor has
// unsaved changes, so they are saved or discarded there first.
static BOOL wq_design_switch_allowed(UIViewController *host, UISwitch *toggle)
{
    if (!wq_any_unsaved_editor()) return YES;
    [toggle setOn:wq_prism_enabled() animated:YES];
    wq_alert(host, @"Unsaved changes", nil);
    return NO;
}

// New Design switched in Settings: every window gets the other start screen.
static void wq_apply_design(void)
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene.delegate isKindOfClass:WQSceneDelegate.class]) continue;
        UIWindow *window = ((WQSceneDelegate *)scene.delegate).window;
        if (!window) continue;
        if (window.rootViewController.presentedViewController)
            [window.rootViewController dismissViewControllerAnimated:NO completion:nil];
        [UIView transitionWithView:window duration:0.3 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
            BOOL enabled = UIView.areAnimationsEnabled;
            [UIView setAnimationsEnabled:NO];
            window.rootViewController = wq_make_root_view_controller();
            [UIView setAnimationsEnabled:enabled];
        } completion:nil];
    }
}

#pragma mark - Full scan: confirmation and progress window

static UIViewController *wq_top_view_controller(void)
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.isKeyWindow) continue;
            UIViewController *top = window.rootViewController;
            while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
            return top;
        }
    }
    return nil;
}

static NSString *wq_duration_text(double seconds)
{
    if (seconds < 90) return WQLocalized(@"about a minute");
    if (seconds < 3600) return WQLocalizedFormat(@"about %.0f minutes", ceil(seconds / 60));
    return WQLocalizedFormat(@"about %.1f hours", seconds / 3600);
}

static NSString *wq_count_text(int64_t n)
{
    // Japanese counts in 万 (10,000); "%.0f million" would read "2 百万".
    if (n >= 1000000 && [WQLanguageInUse() hasPrefix:@"ja"])
        return [NSString stringWithFormat:@"%.0f万", n / 1e4];
    if (n >= 1000000) return WQLocalizedFormat(@"%.0f million", n / 1e6);
    return [NSNumberFormatter localizedStringFromNumber:@(n) numberStyle:NSNumberFormatterDecimalStyle];
}

@interface WQScanWindowController : UIViewController
- (void)updateDone:(int64_t)done total:(int64_t)total;
@end

@implementation WQScanWindowController {
    UIProgressView *_bar;
    UILabel *_status;
    CFAbsoluteTime _started;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _started = CFAbsoluteTimeGetCurrent();
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"]];
    icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightRegular];
    icon.tintColor = UIColor.tintColor;
    UILabel *title = [UILabel new];
    title.text = WQLocalizedNullable(@"Scanning all files");
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    title.adjustsFontForContentSizeCategory = YES;
    UILabel *text = [UILabel new];
    text.numberOfLines = 0;
    text.textAlignment = NSTextAlignmentCenter;
    text.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    text.textColor = UIColor.secondaryLabelColor;
    text.text = WQLocalizedNullable(@"iOS doesn't let WQ Files list these folders directly, so it checks every file on this device once. This is only slow the first time: later scans only check new files.\n\nKeep WQ Files open. Switching to another app or locking the screen pauses the scan.");
    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _status = [UILabel new];
    _status.font = [UIFont monospacedDigitSystemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize
                                                    weight:UIFontWeightRegular];
    _status.textAlignment = NSTextAlignmentCenter;
    _status.text = WQLocalizedNullable(@"Starting…");
    __weak typeof(self) weakSelf = self;   // the buttons are in this controller's view
    UIButton *hide = [UIButton buttonWithConfiguration:UIButtonConfiguration.borderedButtonConfiguration primaryAction:
        [UIAction actionWithTitle:WQLocalizedNullable(@"Hide") image:nil identifier:nil handler:^(UIAction *__unused a) {
            [weakSelf dismissViewControllerAnimated:YES completion:nil];
        }]];
    UIButtonConfiguration *stopConfig = UIButtonConfiguration.borderedButtonConfiguration;
    stopConfig.baseForegroundColor = UIColor.systemRedColor;
    UIButton *stop = [UIButton buttonWithConfiguration:stopConfig primaryAction:
        [UIAction actionWithTitle:WQLocalizedNullable(@"Stop Scan") image:nil identifier:nil handler:^(UIAction *__unused a) {
            wq_full_scan_stop();
            [weakSelf dismissViewControllerAnimated:YES completion:nil];
        }]];
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[hide, stop]];
    buttons.spacing = 12;
    buttons.distribution = UIStackViewDistributionFillEqually;
    UILabel *note = [UILabel new];
    note.numberOfLines = 0;
    note.textAlignment = NSTextAlignmentCenter;
    note.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    note.textColor = UIColor.tertiaryLabelColor;
    note.text = WQLocalizedNullable(@"Hide keeps the scan running; the list fills in when it's done.");
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title, text, _bar, _status, buttons, note]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerYAnchor constraintEqualToAnchor:g.centerYAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-24],
        [_bar.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [buttons.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [text.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [note.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
    ]];
}

- (void)updateDone:(int64_t)done total:(int64_t)total
{
    if (total <= 0) return;
    float fraction = (float)((double)done / (double)total);
    [_bar setProgress:fraction animated:NO];
    double elapsed = CFAbsoluteTimeGetCurrent() - _started;
    NSString *left = @"";
    if (elapsed > 5 && done > 0 && done < total) {
        double remaining = elapsed * (double)(total - done) / (double)done;
        left = WQLocalizedFormat(@" · %@ left", wq_duration_text(remaining));
    }
    _status.text = [NSString stringWithFormat:@"%.0f%%%@", fraction * 100, left];
}

@end

static WQScanWindowController *gScanWindow;
static UIBackgroundTaskIdentifier gScanBackgroundTask;   // 0 is UIBackgroundTaskInvalid

// Called on a scan thread: asks on the main thread and waits for the answer.
static BOOL wq_confirm_full_scan(NSString *what, int64_t ids, double seconds)
{
    dispatch_semaphore_t answered = dispatch_semaphore_create(0);
    __block BOOL start = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = wq_top_view_controller();
        if (!top) { dispatch_semaphore_signal(answered); return; }   // not in front: don't scan unasked
        NSString *message = WQLocalizedFormat(@"To list %@, WQ Files has to check every file on this device once: %@ files, %@.\n\nThis is only needed the first time; later scans only check new files and take seconds.\n\nKeep WQ Files open while it scans.", what, wq_count_text(ids), wq_duration_text(seconds));
        UIAlertController *alert = wq_alert_controller(@"Scan all files?", message, UIAlertControllerStyleAlert);
        // The scan thread waits for exactly one answer. The alert can also go
        // away with no action (it was shown over a progress alert that got
        // dismissed, or never came up): that counts as Not Now, or the scan
        // queue would wait until WQ Files is restarted.
        __block BOOL done = NO;   // main thread only
        void (^answer)(BOOL) = ^(BOOL yes) {
            if (done) return;
            done = YES;
            start = yes;
            dispatch_semaphore_signal(answered);
        };
        __block NSUInteger gone = 0;
        [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
            if (done) { [timer invalidate]; return; }
            gone = alert.presentingViewController || alert.isBeingPresented ? 0 : gone + 1;
            // Twice in a row: an action's handler runs shortly after the alert has gone.
            if (gone >= 2) { [timer invalidate]; wq_log(@"full scan: the question went away unanswered"); answer(NO); }
        }];
        [alert addAction:wq_alert_action(@"Not Now", UIAlertActionStyleCancel, ^(UIAlertAction *__unused a) {
            answer(NO);
        })];
        [alert addAction:wq_alert_action(@"Start Scan", UIAlertActionStyleDefault, ^(UIAlertAction *__unused a) {
            if (done) return;
            // A little extra time when the user switches away (iOS grants about 30 s).
            if (gScanBackgroundTask == UIBackgroundTaskInvalid) {
                gScanBackgroundTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"WQ full scan" expirationHandler:^{
                    wq_scan_pause_for_background();   // the extra time is over
                    [UIApplication.sharedApplication endBackgroundTask:gScanBackgroundTask];
                    gScanBackgroundTask = UIBackgroundTaskInvalid;
                }];
            }
            WQScanWindowController *window = [WQScanWindowController new];
            window.modalPresentationStyle = UIModalPresentationPageSheet;
            window.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.mediumDetent,
                                                          UISheetPresentationControllerDetent.largeDetent];
            window.sheetPresentationController.prefersGrabberVisible = YES;
            gScanWindow = window;
            answer(YES);
            // After the alert has gone (presenting during its dismissal fails).
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIViewController *host = wq_top_view_controller();
                if (gScanWindow == window && host && host != window) [host presentViewController:window animated:YES completion:nil];
            });
        })];
        [top presentViewController:alert animated:YES completion:nil];
    });
    dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
    return start;
}

static void wq_full_scan_progress(int64_t done, int64_t total, BOOL finished)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!finished) { [gScanWindow updateDone:done total:total]; return; }
        WQScanWindowController *window = gScanWindow;
        gScanWindow = nil;
        if (window.presentingViewController && !window.isBeingDismissed) [window dismissViewControllerAnimated:YES completion:nil];
        if (gScanBackgroundTask != UIBackgroundTaskInvalid) {
            // Finished in the background: the other scans pause now.
            if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) wq_scan_pause_for_background();
            [UIApplication.sharedApplication endBackgroundTask:gScanBackgroundTask];
            gScanBackgroundTask = UIBackgroundTaskInvalid;
        }
    });
}

static BOOL wq_full_scan_has_background_time(void)
{
    return gScanBackgroundTask != UIBackgroundTaskInvalid;
}

@interface WQAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation WQAppDelegate

- (UISceneConfiguration *)application:(UIApplication *)application
configurationForConnectingSceneSession:(UISceneSession *)session
                              options:(UISceneConnectionOptions *)options
{
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"Default" sessionRole:session.role];
    config.delegateClass = WQSceneDelegate.class;
    return config;
}

@end

// Set at launch when the previous run left a crash report; told once.
static BOOL gWQCrashedLastRun;
static BOOL wq_crashed_last_run_take(void)
{
    BOOL crashed = gWQCrashedLastRun;
    gWQCrashedLastRun = NO;
    return crashed;
}

// New installations start with Flow, Favorites at the top and without
// Reopen Last Folder. An update keeps what it had: an earlier run leaves WQ
// settings behind (the update check, the last folder, hotd0g's carrier) or
// the crash recorder's folder, and then nothing is written here.
static void wq_apply_new_install_defaults(NSString *crashDir)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *domain = NSBundle.mainBundle.bundleIdentifier;
    for (NSString *key in domain ? [defaults persistentDomainForName:domain] : defaults.dictionaryRepresentation)
        if ([key hasPrefix:@"WQ"]) return;
    BOOL isDir = NO;
    if (crashDir.length && [NSFileManager.defaultManager fileExistsAtPath:crashDir isDirectory:&isDir]) return;
    [defaults setInteger:WQHomeLayoutFlow forKey:@"WQHomeLayout"];
    [defaults setBool:YES forKey:kWQFavoritesOnTopPref];
    [defaults setBool:YES forKey:kWQReopenOffPref];
    wq_log(@"settings: new installation: Flow, Favorites at the top, Reopen Last Folder off");
}

int main(int argc, char *argv[])
{
    @autoreleasepool {
        // Before anything else writes a setting or the crash folder.
        wq_apply_new_install_defaults([NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
                                       stringByAppendingPathComponent:@"Crash"]);
        // Container folders get their bundle id from the LaunchServices database
        // when the identifier attribute can't be read (iOS 27.2).
        wq_set_container_label_resolver(wq_bundle_id_for_container);
        wq_set_group_label_resolver(wq_group_id_for_container);
        wq_set_container_list_provider(wq_ls_container_paths);
        wq_set_full_scan_ui(wq_confirm_full_scan, wq_full_scan_progress);
        wq_scan_lifecycle_install(wq_full_scan_has_background_time);
        // Scan journals nobody resumed within a week.
        WQScanJournalPrune(7 * 86400);
        // Temporary media copies and share exports left by earlier runs.
        wq_media_sweep_stale();
        wq_share_sweep_stale_exports();
        // A crash of the previous run goes into the Log, and this run records
        // its own. First of all, so a crash during startup is caught too.
        NSString *crashDir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
                              stringByAppendingPathComponent:@"Crash"];
        if (crashDir.length) {
            NSString *crashed = wq_crash_take_report(crashDir);
            NSString *started = [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterShortStyle
                                                               timeStyle:NSDateFormatterMediumStyle];
            wq_crash_install(crashDir, [NSString stringWithFormat:@"%@\n%@\nStarted %@", wq_app_version_line(), wq_device_line(), started],
                             ^NSString *{
                // The last lines only: what led up to it.
                NSArray<NSString *> *lines = [wq_log_text() componentsSeparatedByString:@"\n"];
                NSUInteger keep = MIN(lines.count, (NSUInteger)60);
                return [[lines subarrayWithRange:NSMakeRange(lines.count - keep, keep)] componentsJoinedByString:@"\n"];
            });
            if (crashed.length) {
                gWQCrashedLastRun = YES;
                wq_log(@"WQ Files crashed the last time it ran. Its crash report:\n%@\n(end of the crash report)", crashed);
            }
        }
        // The picked language when iOS launched the app in another one
        // (LiveContainer, #77): the text comes from the picked table, and the
        // layout direction has to follow it as well.
        NSString *launched = NSBundle.mainBundle.preferredLocalizations.firstObject ?: @"en";
        NSString *used = WQLanguageInUse();
        if (![used isEqualToString:launched]) {
            NSLocaleLanguageDirection want = [NSLocale characterDirectionForLanguage:used];
            if (want != [NSLocale characterDirectionForLanguage:launched])
                UIView.appearance.semanticContentAttribute = want == NSLocaleLanguageDirectionRightToLeft
                    ? UISemanticContentAttributeForceRightToLeft : UISemanticContentAttributeForceLeftToRight;
            wq_log(@"language: %@ picked in WQ Files; iOS launched the app in %@", used, launched);
        }
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(WQAppDelegate.class));
    }
}

//
//  WQLocalization.m
//  BAIJ STORE
//

#import "WQLocalization.h"

// An immutable string that the lookup helpers recognize and pass through.
@interface WQVerbatimString : NSString
@end

@implementation WQVerbatimString {
    NSString *_text;
}

- (instancetype)initWithText:(NSString *)text
{
    if ((self = [super init])) _text = [text copy];
    return self;
}

- (NSUInteger)length { return _text.length; }
- (unichar)characterAtIndex:(NSUInteger)index { return [_text characterAtIndex:index]; }
- (void)getCharacters:(unichar *)buffer range:(NSRange)range { [_text getCharacters:buffer range:range]; }
- (id)copyWithZone:(NSZone *)__unused zone { return self; }

@end

NSString *WQVerbatim(NSString *text)
{
    if (!text || [text isKindOfClass:WQVerbatimString.class]) return text;
    return [[WQVerbatimString alloc] initWithText:text];
}

BOOL WQIsVerbatim(NSString *text)
{
    return [text isKindOfClass:WQVerbatimString.class];
}

NSString *const WQLanguageDefaultsKey = @"WQLanguage";

static NSString *wq_language_in_use;

// The bundle the strings come from: the picked language's .lproj, or the main
// bundle, which answers in the language iOS launched the app in.
static NSBundle *wq_strings_bundle(void)
{
    static NSBundle *bundle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *main = NSBundle.mainBundle;
        bundle = main;
        wq_language_in_use = main.preferredLocalizations.firstObject ?: @"en";
        NSString *code = [NSUserDefaults.standardUserDefaults stringForKey:WQLanguageDefaultsKey];
        // A code is a folder name here: nothing that could leave the bundle.
        if (!code.length || [code containsString:@"/"] || [code hasPrefix:@"."]) return;
        NSString *path = [main pathForResource:code ofType:@"lproj"]
            ?: [main.resourcePath stringByAppendingPathComponent:[code stringByAppendingPathExtension:@"lproj"]];
        NSBundle *picked = path ? [NSBundle bundleWithPath:path] : nil;
        if (![picked pathForResource:@"Localizable" ofType:@"strings"]) return;   // not shipped (any more)
        bundle = picked;
        wq_language_in_use = [code copy];
    });
    return bundle;
}

NSString *WQLanguageInUse(void)
{
    wq_strings_bundle();
    return wq_language_in_use;
}

NSString *WQLocalized(NSString *key)
{
    if (!key.length || WQIsVerbatim(key)) return key;
    return [wq_strings_bundle() localizedStringForKey:key value:nil table:nil];
}

NSString *WQLocalizedNullable(NSString *text)
{
    return text ? WQLocalized(text) : nil;
}

NSString *WQLocalizedFormat(NSString *key, ...)
{
    va_list args;
    va_start(args, key);
    NSString *format = WQLocalized(key);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    return text;
}

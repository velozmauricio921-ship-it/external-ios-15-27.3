//
//  WQStoreIconsSupport.h
//  BAIJ STORE
//
//  Settings → App Store Icons (off by default). Other apps' icons can't be
//  read with worse_query, so BAIJ STORE can ask Apple's public App Store lookup
//  for them instead: https://itunes.apple.com/lookup?bundleId=a,b,c&country=xx
//  returns each app's artwork URL on mzstatic.com. Sends the bundle ids and
//  the region to Apple; sideloaded and removed apps have no entry.
//
//  Pure helpers (no UIKit, no network) so they can be tested.
//

#import <Foundation/Foundation.h>
#import "WQAppsSupport.h"

NS_ASSUME_NONNULL_BEGIN

static NSString *const WQStoreIconsPref = @"WQStoreIcons";

enum {
    WQStoreIconsBatch = 50,                     // bundle ids per lookup request
    WQStoreIconsMaxResponseBytes = 4 << 20,
    WQStoreIconsMaxIconBytes = 512 << 10,
    WQStoreIconsPixels = 120,                   // 40 pt at 3x
};
static const NSTimeInterval WQStoreIconsMissRetry = 7 * 24 * 3600;   // ask again for a missing app after a week

// App ids worth asking for: valid, and not Apple's own (those have real icons)
// or a group container's id.
static inline BOOL WQStoreIconsEligible(NSString *_Nullable bundleID)
{
    if (!WQAppsSupportBundleIDValid(bundleID)) return NO;
    NSString *lower = bundleID.lowercaseString;
    return ![lower hasPrefix:@"com.apple."] && ![lower hasPrefix:@"group."] && ![lower hasPrefix:@"systemgroup."];
}

// Two lowercase ASCII letters from a region code, "us" otherwise.
static inline NSString *WQStoreIconsCountry(NSString *_Nullable regionCode)
{
    NSString *code = [regionCode isKindOfClass:NSString.class] ? regionCode.lowercaseString : @"";
    if (code.length != 2) return @"us";
    for (NSUInteger i = 0; i < 2; i++) {
        unichar c = [code characterAtIndex:i];
        if (c < 'a' || c > 'z') return @"us";
    }
    return code;
}

// The App Store most people writing a language use, for one preferred-language
// tag ("zh-Hans-US", "ja_JP", "ko"); nil when unknown. iOS appends the device
// region to these tags, so for the languages below the region subtag only
// decides between stores of the same language (zh-Hant: hk, mo or tw).
static inline NSString *_Nullable WQStoreIconsLanguageCountry(NSString *_Nullable tag)
{
    if (![tag isKindOfClass:NSString.class] || tag.length > 64) return nil;
    NSArray<NSString *> *parts = [tag componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"-_"]];
    NSString *lang = parts.firstObject.lowercaseString;
    NSString *script = nil, *region = nil;
    for (NSUInteger i = 1; i < parts.count; i++) {
        if (parts[i].length == 4 && !script) script = parts[i].lowercaseString;
        else if (parts[i].length == 2 && !region) region = parts[i].lowercaseString;
    }
    if ([lang isEqualToString:@"zh"]) {
        BOOL traditional = [script isEqualToString:@"hant"] ||
            (!script && ([region isEqualToString:@"tw"] || [region isEqualToString:@"hk"] || [region isEqualToString:@"mo"]));
        if (!traditional) return @"cn";
        return ([region isEqualToString:@"hk"] || [region isEqualToString:@"mo"]) ? region : @"tw";
    }
    static NSDictionary<NSString *, NSString *> *stores;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        stores = @{ @"ja": @"jp", @"ko": @"kr", @"vi": @"vn", @"th": @"th", @"ru": @"ru", @"tr": @"tr",
                    @"id": @"id", @"ms": @"my", @"hi": @"in", @"uk": @"ua", @"he": @"il", @"el": @"gr",
                    @"pl": @"pl", @"cs": @"cz", @"hu": @"hu", @"ro": @"ro", @"bg": @"bg", @"fil": @"ph",
                    @"bn": @"bd", @"ur": @"pk", @"ta": @"in", @"sv": @"se", @"da": @"dk", @"nb": @"no",
                    @"fi": @"fi", @"et": @"ee", @"lv": @"lv", @"lt": @"lt", @"sk": @"sk", @"sl": @"si",
                    @"hr": @"hr", @"sr": @"rs", @"is": @"is", @"ar": @"sa", @"de": @"de", @"fr": @"fr",
                    @"it": @"it", @"nl": @"nl" };
    });
    return stores[lang ?: @""];
}

// Stores to ask, after the region's own, for apps it doesn't have: those of
// the first two preferred languages, then the US store (which has most apps).
static inline NSArray<NSString *> *WQStoreIconsFallbackCountries(NSString *_Nullable regionCode, NSArray *_Nullable preferredLanguages)
{
    NSString *home = WQStoreIconsCountry(regionCode);
    NSMutableOrderedSet<NSString *> *stores = [NSMutableOrderedSet new];
    NSUInteger looked = 0;
    for (id tag in [preferredLanguages isKindOfClass:NSArray.class] ? preferredLanguages : @[]) {
        if (looked++ == 2) break;
        NSString *store = WQStoreIconsLanguageCountry(tag);
        if (store) [stores addObject:store];
    }
    [stores addObject:@"us"];
    [stores removeObject:home];
    return stores.array;
}

static inline NSURL *_Nullable WQStoreIconsLookupURL(NSArray<NSString *> *bundleIDs, NSString *country)
{
    if (!bundleIDs.count || bundleIDs.count > WQStoreIconsBatch) return nil;
    for (NSString *bid in bundleIDs) if (!WQStoreIconsEligible(bid)) return nil;
    NSURLComponents *url = [NSURLComponents componentsWithString:@"https://itunes.apple.com/lookup"];
    url.queryItems = @[[NSURLQueryItem queryItemWithName:@"bundleId" value:[bundleIDs componentsJoinedByString:@","]],
                       [NSURLQueryItem queryItemWithName:@"country" value:WQStoreIconsCountry(country)],
                       [NSURLQueryItem queryItemWithName:@"entity" value:@"software"]];
    return url.URL;
}

// The icon URL to download: https on *.mzstatic.com only, resized to
// WQStoreIconsPixels as PNG ("…/100x100bb.jpg" -> "…/120x120bb.png").
static inline NSURL *_Nullable WQStoreIconsArtworkURL(id _Nullable value)
{
    if (![value isKindOfClass:NSString.class] || [(NSString *)value length] > 2048) return nil;
    NSURL *url = [NSURL URLWithString:value];
    NSString *host = url.host.lowercaseString;
    if (![url.scheme.lowercaseString isEqualToString:@"https"] || !host.length) return nil;
    if (![host isEqualToString:@"mzstatic.com"] && ![host hasSuffix:@".mzstatic.com"]) return nil;
    NSString *last = url.lastPathComponent;
    if (![last hasPrefix:@"100x100"]) return url;
    NSString *sized = [NSString stringWithFormat:@"%dx%dbb.png", WQStoreIconsPixels, WQStoreIconsPixels];
    return [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:sized];
}

// Bundle id (as asked) -> icon URL, from a lookup response. Ids that weren't
// asked for, and entries without a usable icon, are left out. Nil when the
// response isn't a lookup answer at all: that says nothing about which apps
// the store has, so nothing may be recorded as missing.
static inline NSDictionary<NSString *, NSURL *> *_Nullable WQStoreIconsArtwork(NSData *_Nullable json, NSArray<NSString *> *asked)
{
    NSMutableDictionary<NSString *, NSURL *> *found = [NSMutableDictionary new];
    if (json.length == 0 || json.length > WQStoreIconsMaxResponseBytes) return nil;
    id root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSArray *results = [root isKindOfClass:NSDictionary.class] ? root[@"results"] : nil;
    if (![results isKindOfClass:NSArray.class]) return nil;
    NSMutableDictionary<NSString *, NSString *> *byLower = [NSMutableDictionary new];
    for (NSString *bid in asked) byLower[bid.lowercaseString] = bid;
    for (id result in results) {
        if (![result isKindOfClass:NSDictionary.class]) continue;
        id bid = result[@"bundleId"];
        NSString *key = [bid isKindOfClass:NSString.class] ? byLower[[(NSString *)bid lowercaseString]] : nil;
        if (!key || found[key]) continue;
        NSURL *art = WQStoreIconsArtworkURL(result[@"artworkUrl100"]) ?: WQStoreIconsArtworkURL(result[@"artworkUrl60"]);
        if (art) found[key] = art;
    }
    return found;
}

// Choose Icon… (long-press an app): search one store by name, for sideloaded
// apps whose bundle id isn't in the App Store. Sends only the search text and
// the store's country.
enum { WQStoreIconsSearchLimit = 25, WQStoreIconsSearchTermMax = 100 };

static inline NSURL *_Nullable WQStoreIconsSearchURL(NSString *_Nullable term, NSString *_Nullable country)
{
    if (![term isKindOfClass:NSString.class]) return nil;
    NSString *trimmed = [term stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length || trimmed.length > WQStoreIconsSearchTermMax) return nil;
    NSURLComponents *url = [NSURLComponents componentsWithString:@"https://itunes.apple.com/search"];
    url.queryItems = @[[NSURLQueryItem queryItemWithName:@"term" value:trimmed],
                       [NSURLQueryItem queryItemWithName:@"country" value:WQStoreIconsCountry(country)],
                       [NSURLQueryItem queryItemWithName:@"entity" value:@"software"],
                       [NSURLQueryItem queryItemWithName:@"limit" value:[NSString stringWithFormat:@"%d", WQStoreIconsSearchLimit]]];
    return url.URL;
}

// Search results, in order: @{ @"name", @"seller" (may be ""), @"bundleId",
// @"artwork" (NSURL) }. Entries without a name, a bundle id or a usable icon,
// and bundle ids already listed (by an earlier store), are left out. Nil when
// the response isn't a search answer (not "no apps found").
static inline NSArray<NSDictionary *> *_Nullable WQStoreIconsSearchResults(NSData *_Nullable json, NSMutableSet<NSString *> *_Nullable seen)
{
    NSMutableArray<NSDictionary *> *found = [NSMutableArray new];
    if (json.length == 0 || json.length > WQStoreIconsMaxResponseBytes) return nil;
    id root = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    NSArray *results = [root isKindOfClass:NSDictionary.class] ? root[@"results"] : nil;
    if (![results isKindOfClass:NSArray.class]) return nil;
    NSMutableSet<NSString *> *listed = seen ?: [NSMutableSet new];
    for (id result in results) {
        if (found.count == WQStoreIconsSearchLimit) break;
        if (![result isKindOfClass:NSDictionary.class]) continue;
        id name = result[@"trackName"], bid = result[@"bundleId"], seller = result[@"sellerName"] ?: result[@"artistName"];
        if (![name isKindOfClass:NSString.class] || ![(NSString *)name length] || [(NSString *)name length] > 300) continue;
        if (![bid isKindOfClass:NSString.class] || ![(NSString *)bid length] || [(NSString *)bid length] > 300) continue;
        if ([listed containsObject:[(NSString *)bid lowercaseString]]) continue;
        NSURL *art = WQStoreIconsArtworkURL(result[@"artworkUrl100"]) ?: WQStoreIconsArtworkURL(result[@"artworkUrl60"]);
        if (!art) continue;
        if (![seller isKindOfClass:NSString.class] || [(NSString *)seller length] > 300) seller = @"";
        [listed addObject:[(NSString *)bid lowercaseString]];
        [found addObject:@{ @"name": name, @"seller": seller, @"bundleId": bid, @"artwork": art }];
    }
    return found;
}

NS_ASSUME_NONNULL_END

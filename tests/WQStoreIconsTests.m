#import <Foundation/Foundation.h>
#import "WQStoreIconsSupport.h"

static int failures;

#define WQCheck(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #condition); \
        failures++; \
    } \
} while (0)

static void TestEligible(void)
{
    WQCheck(WQStoreIconsEligible(@"com.facebook.Facebook"));
    WQCheck(WQStoreIconsEligible(@"pinterest"));
    WQCheck(!WQStoreIconsEligible(@"com.apple.mobilesafari"));
    WQCheck(!WQStoreIconsEligible(@"COM.APPLE.Music"));
    WQCheck(!WQStoreIconsEligible(@"group.net.whatsapp.WhatsApp.shared"));
    WQCheck(!WQStoreIconsEligible(@"systemgroup.com.apple.configurationprofiles"));
    WQCheck(!WQStoreIconsEligible(@"../escape"));
    WQCheck(!WQStoreIconsEligible(@"a,b"));        // would split the lookup list
    WQCheck(!WQStoreIconsEligible(nil));
}

static void TestCountry(void)
{
    WQCheck([WQStoreIconsCountry(@"DE") isEqualToString:@"de"]);
    WQCheck([WQStoreIconsCountry(@"sa") isEqualToString:@"sa"]);
    WQCheck([WQStoreIconsCountry(nil) isEqualToString:@"us"]);
    WQCheck([WQStoreIconsCountry(@"419") isEqualToString:@"us"]);
    WQCheck([WQStoreIconsCountry(@"deu") isEqualToString:@"us"]);
    WQCheck([WQStoreIconsCountry(@"d&") isEqualToString:@"us"]);
}

static void TestLanguageCountry(void)
{
    WQCheck([WQStoreIconsLanguageCountry(@"zh-Hans-US") isEqualToString:@"cn"]);
    WQCheck([WQStoreIconsLanguageCountry(@"zh-Hans") isEqualToString:@"cn"]);
    WQCheck([WQStoreIconsLanguageCountry(@"zh_CN") isEqualToString:@"cn"]);
    WQCheck([WQStoreIconsLanguageCountry(@"zh-Hant-US") isEqualToString:@"tw"]);
    WQCheck([WQStoreIconsLanguageCountry(@"zh-Hant-HK") isEqualToString:@"hk"]);
    WQCheck([WQStoreIconsLanguageCountry(@"zh-HK") isEqualToString:@"hk"]);
    WQCheck([WQStoreIconsLanguageCountry(@"ja-US") isEqualToString:@"jp"]);
    WQCheck([WQStoreIconsLanguageCountry(@"fil") isEqualToString:@"ph"]);
    WQCheck(WQStoreIconsLanguageCountry(@"en-US") == nil);
    WQCheck(WQStoreIconsLanguageCountry(@"") == nil);
    WQCheck(WQStoreIconsLanguageCountry(nil) == nil);
    WQCheck(WQStoreIconsLanguageCountry((NSString *)@42) == nil);
}

static void TestFallbackCountries(void)
{
    // US region, Chinese device language: China store, then nothing else new.
    WQCheck(([WQStoreIconsFallbackCountries(@"US", @[@"zh-Hans-US", @"en-US"]) isEqualToArray:@[@"cn"]]));
    WQCheck(([WQStoreIconsFallbackCountries(@"CN", @[@"zh-Hans-CN"]) isEqualToArray:@[@"us"]]));
    WQCheck(([WQStoreIconsFallbackCountries(@"DE", @[@"en-DE", @"ja-DE"]) isEqualToArray:@[@"jp", @"us"]]));
    WQCheck(([WQStoreIconsFallbackCountries(@"US", @[@"en-US"]) isEqualToArray:@[]]));
    WQCheck(([WQStoreIconsFallbackCountries(nil, nil) isEqualToArray:@[]]));
    // Only the first two languages count.
    WQCheck(([WQStoreIconsFallbackCountries(@"GB", @[@"en", @"fr", @"ko"]) isEqualToArray:@[@"fr", @"us"]]));
}

static void TestSearch(void)
{
    NSURL *url = WQStoreIconsSearchURL(@"  红果短剧 & co ", @"CN");
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    WQCheck([parts.host isEqualToString:@"itunes.apple.com"] && [parts.path isEqualToString:@"/search"]);
    NSMutableDictionary *query = [NSMutableDictionary new];
    for (NSURLQueryItem *item in parts.queryItems) query[item.name] = item.value;
    WQCheck(([query isEqualToDictionary:@{ @"term": @"红果短剧 & co", @"country": @"cn", @"entity": @"software", @"limit": @"25" }]));
    WQCheck(parts.queryItems.count == 4);   // "&" stayed inside the term
    WQCheck(WQStoreIconsSearchURL(@"   ", @"us") == nil);
    WQCheck(WQStoreIconsSearchURL(nil, @"us") == nil);
    WQCheck(WQStoreIconsSearchURL([@"" stringByPaddingToLength:101 withString:@"a" startingAtIndex:0], @"us") == nil);

    NSDictionary *response = @{ @"results": @[
        @{ @"trackName": @"Spotify", @"sellerName": @"Spotify AB", @"bundleId": @"com.spotify.client",
           @"artworkUrl100": @"https://is1-ssl.mzstatic.com/a/100x100bb.jpg" },
        @{ @"trackName": @"No icon", @"bundleId": @"com.example.noicon", @"artworkUrl100": @"https://evil.example.com/100x100bb.jpg" },
        @{ @"trackName": @"No id", @"artworkUrl100": @"https://is1-ssl.mzstatic.com/b/100x100bb.jpg" },
        @{ @"trackName": @"Spotify again", @"bundleId": @"COM.SPOTIFY.CLIENT", @"artworkUrl100": @"https://is1-ssl.mzstatic.com/c/100x100bb.jpg" },
        @{ @"trackName": @"Seller missing", @"bundleId": @"com.example.app", @"sellerName": @42,
           @"artworkUrl60": @"https://is2-ssl.mzstatic.com/d/60x60bb.jpg" },
        @"junk" ] };
    NSData *json = [NSJSONSerialization dataWithJSONObject:response options:0 error:NULL];
    NSMutableSet *seen = [NSMutableSet new];
    NSArray<NSDictionary *> *results = WQStoreIconsSearchResults(json, seen);
    WQCheck(results.count == 2);
    WQCheck([results.firstObject[@"name"] isEqualToString:@"Spotify"]);
    WQCheck([results.firstObject[@"seller"] isEqualToString:@"Spotify AB"]);
    WQCheck([[results.firstObject[@"artwork"] absoluteString] isEqualToString:@"https://is1-ssl.mzstatic.com/a/120x120bb.png"]);
    WQCheck([results.lastObject[@"seller"] isEqualToString:@""]);
    // A second store's answer leaves out what the first already listed.
    WQCheck(WQStoreIconsSearchResults(json, seen).count == 0);
    // Not an answer (nil) is different from no apps found (empty).
    WQCheck(WQStoreIconsSearchResults(nil, nil) == nil);
    WQCheck(WQStoreIconsSearchResults([@"{\"results\":7}" dataUsingEncoding:NSUTF8StringEncoding], nil) == nil);
    WQCheck(WQStoreIconsSearchResults([@"<html>busy</html>" dataUsingEncoding:NSUTF8StringEncoding], nil) == nil);
    NSArray *none = WQStoreIconsSearchResults([@"{\"resultCount\":0,\"results\":[]}" dataUsingEncoding:NSUTF8StringEncoding], nil);
    WQCheck(none != nil && none.count == 0);
}

static void TestLookupURL(void)
{
    NSURL *url = WQStoreIconsLookupURL(@[@"com.facebook.Facebook", @"pinterest"], @"DE");
    WQCheck([url.absoluteString isEqualToString:@"https://itunes.apple.com/lookup?bundleId=com.facebook.Facebook,pinterest&country=de&entity=software"]);
    WQCheck(WQStoreIconsLookupURL(@[], @"us") == nil);
    WQCheck(WQStoreIconsLookupURL(@[@"com.apple.mobilesafari"], @"us") == nil);
    WQCheck(WQStoreIconsLookupURL(@[@"x&country=zz"], @"us") == nil);
    NSMutableArray *many = [NSMutableArray new];
    for (int i = 0; i <= WQStoreIconsBatch; i++) [many addObject:[NSString stringWithFormat:@"com.example.app%d", i]];
    WQCheck(WQStoreIconsLookupURL(many, @"us") == nil);
}

static void TestArtworkURL(void)
{
    NSURL *url = WQStoreIconsArtworkURL(@"https://is1-ssl.mzstatic.com/image/thumb/Purple221/v4/88/ef/Icon.png/100x100bb.jpg");
    WQCheck([url.absoluteString isEqualToString:@"https://is1-ssl.mzstatic.com/image/thumb/Purple221/v4/88/ef/Icon.png/120x120bb.png"]);
    WQCheck(WQStoreIconsArtworkURL(@"http://is1-ssl.mzstatic.com/a/100x100bb.jpg") == nil);
    WQCheck(WQStoreIconsArtworkURL(@"https://evil.example.com/100x100bb.jpg") == nil);
    WQCheck(WQStoreIconsArtworkURL(@"https://mzstatic.com.evil.example/100x100bb.jpg") == nil);
    WQCheck(WQStoreIconsArtworkURL(@"https://evilmzstatic.com/100x100bb.jpg") == nil);
    WQCheck(WQStoreIconsArtworkURL(@42) == nil);
    WQCheck(WQStoreIconsArtworkURL(nil) == nil);
}

static void TestArtwork(void)
{
    NSDictionary *response = @{ @"resultCount": @4, @"results": @[
        @{ @"bundleId": @"com.facebook.Facebook", @"artworkUrl100": @"https://is1-ssl.mzstatic.com/a/100x100bb.jpg" },
        @{ @"bundleId": @"PINTEREST", @"artworkUrl100": @"https://is2-ssl.mzstatic.com/b/100x100bb.jpg" },
        @{ @"bundleId": @"com.not.asked", @"artworkUrl100": @"https://is1-ssl.mzstatic.com/c/100x100bb.jpg" },
        @{ @"bundleId": @"net.whatsapp.WhatsApp", @"artworkUrl100": @"https://evil.example.com/d/100x100bb.jpg" },
        @"junk" ] };
    NSData *json = [NSJSONSerialization dataWithJSONObject:response options:0 error:NULL];
    NSDictionary *found = WQStoreIconsArtwork(json, @[@"com.facebook.Facebook", @"pinterest", @"net.whatsapp.WhatsApp"]);
    WQCheck(found.count == 2);
    WQCheck([[found[@"com.facebook.Facebook"] absoluteString] hasSuffix:@"/a/120x120bb.png"]);
    WQCheck([[found[@"pinterest"] absoluteString] hasSuffix:@"/b/120x120bb.png"]);   // matched case-insensitively, keyed as asked
    WQCheck(found[@"net.whatsapp.WhatsApp"] == nil);
    // Not a lookup answer: nil, so nothing is recorded as missing for a week.
    WQCheck(WQStoreIconsArtwork([@"not json" dataUsingEncoding:NSUTF8StringEncoding], @[@"pinterest"]) == nil);
    WQCheck(WQStoreIconsArtwork([@"[1,2]" dataUsingEncoding:NSUTF8StringEncoding], @[@"pinterest"]) == nil);
    WQCheck(WQStoreIconsArtwork(nil, @[@"pinterest"]) == nil);
    NSDictionary *none = WQStoreIconsArtwork([@"{\"resultCount\":0,\"results\":[]}" dataUsingEncoding:NSUTF8StringEncoding], @[@"pinterest"]);
    WQCheck(none != nil && none.count == 0);
}

int main(void)
{
    @autoreleasepool {
        TestEligible();
        TestCountry();
        TestLanguageCountry();
    TestFallbackCountries();
    TestSearch();
    TestLookupURL();
        TestArtworkURL();
        TestArtwork();
    }
    if (failures) return 1;
    printf("PASS: store icon lookup helpers\n");
    return 0;
}

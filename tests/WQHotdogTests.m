//
//  WQHotdogTests.m
//  BAIJ STORE regression tests
//
//  Include the implementation so the bookmark serializer can be exercised
//  without an iOS device or an XPC service. No sandbox operation is attempted.
//

#import <Foundation/Foundation.h>
#import "WQHotdog.m"

void wq_log(NSString *format, ...) { (void)format; }

static int failures;

#define WQCheck(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #condition); \
        failures++; \
    } \
} while (0)

static void Put32(NSMutableData *data, NSUInteger offset, uint32_t value)
{
    uint32_t little = OSSwapHostToLittleInt32(value);
    [data replaceBytesInRange:NSMakeRange(offset, 4) withBytes:&little length:4];
}

static void Append32(NSMutableData *data, uint32_t value)
{
    uint32_t little = OSSwapHostToLittleInt32(value);
    [data appendBytes:&little length:4];
}

// Minimal NSURL-bookmark-shaped fixture: 16-byte header, record body and one
// two-entry TOC. The parser does not need the other platform-specific records.
static NSData *Fixture(NSString *fpid)
{
    NSMutableData *body = [NSMutableData data];
    Append32(body, 0);  // first-TOC pointer
    NSData *identifier = [fpid dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t fpOff = wq_bm_append(body, 0x0101, identifier.bytes, (uint32_t)identifier.length);
    const char other[] = "unchanged record";
    uint32_t otherOff = wq_bm_append(body, 0x0101, other, sizeof(other) - 1);

    // wq_bm_append leaves each record and the body four-byte aligned.
    NSCAssert(body.length % 4 == 0, @"unaligned fixture");

    uint32_t toc = (uint32_t)body.length;
    Append32(body, 12 + 2 * 12);
    Append32(body, 0xfffffffe);
    Append32(body, 1);
    Append32(body, 0);
    Append32(body, 2);
    Append32(body, 0x2070);
    Append32(body, fpOff);
    Append32(body, 0);
    Append32(body, 0x1000);
    Append32(body, otherOff);
    Append32(body, 0);
    Put32(body, 0, toc);

    NSMutableData *out = [NSMutableData dataWithLength:16];
    [out replaceBytesInRange:NSMakeRange(0, 4) withBytes:"book" length:4];
    Put32(out, 8, 0x100);
    Put32(out, 12, 16);
    [out appendData:body];
    Put32(out, 4, (uint32_t)out.length);
    return out;
}

static NSString *Identifier(NSData *bookmark)
{
    NSData *record = wq_bm_record(bookmark, 0x2070);
    return record ? [[NSString alloc] initWithData:record encoding:NSUTF8StringEncoding] : nil;
}

static void TestLocalCarrierAndRewrite(void)
{
    // Real LocalStorage shape: an empty domain and an fid= item. The prefix is
    // opaque to hotd0g and must survive unchanged while everything else swaps.
    NSString *local = @"fp:/biZXiDYzMIZAUlsolN9EQazrsK9kg4_kfBllhQLgvJM=/com.apple.FileProvider.LocalStorage//fid=209765590";
    NSData *source = Fixture(local);
    NSData *carrier = nil;
    NSString *blob = nil;
    WQCheck(wq_hd_carrier_from_bookmark(source, &carrier, &blob));
    WQCheck([carrier isEqualToData:source]);
    WQCheck([blob isEqualToString:@"biZXiDYzMIZAUlsolN9EQazrsK9kg4_kfBllhQLgvJM="]);

    NSString *target = @"fp:/biZXiDYzMIZAUlsolN9EQazrsK9kg4_kfBllhQLgvJM=/com.apple.mobileslideshow.PhotosFileProvider//../../../../Data/Application";
    NSData *rewritten = wq_bm_rebuild(source, 0x2070,
                                      [target dataUsingEncoding:NSUTF8StringEncoding], 0x0101);
    WQCheck(rewritten.length > source.length);
    WQCheck([Identifier(rewritten) isEqualToString:target]);
    NSData *other = wq_bm_record(rewritten, 0x1000);
    WQCheck(other.length == sizeof("unchanged record") - 1);
    WQCheck(memcmp(other.bytes, "unchanged record", other.length) == 0);

    // Re-serializing an already rewritten bookmark must remain deterministic.
    NSData *again = wq_bm_rebuild(rewritten, 0x2070,
                                  [target dataUsingEncoding:NSUTF8StringEncoding], 0x0101);
    WQCheck([again isEqualToData:rewritten]);
}

static void TestMalformedBookmarks(void)
{
    NSData *valid = Fixture(@"fp:/blob/com.apple.FileProvider.LocalStorage//fid=1");
    WQCheck(wq_bm_rebuild(valid, 0x2070, [@"x" dataUsingEncoding:NSUTF8StringEncoding], 0x0101) != nil);
    WQCheck(wq_bm_rebuild([valid subdataWithRange:NSMakeRange(0, 12)], 0x2070,
                          [@"x" dataUsingEncoding:NSUTF8StringEncoding], 0x0101) == nil);
    NSMutableData *bad = [valid mutableCopy];
    Put32(bad, 12, UINT32_MAX);
    WQCheck(wq_bm_rebuild(bad, 0x2070, [@"x" dataUsingEncoding:NSUTF8StringEncoding], 0x0101) == nil);
    WQCheck(!wq_hd_carrier_from_bookmark(Fixture(@"not-a-file-provider-identifier"), NULL, NULL));
    WQCheck(!wq_hd_carrier_from_bookmark(Fixture(@"fp:///"), NULL, NULL));
}

static void TestFpIdentifierParsing(void)
{
    NSString *blob = nil;
    // The prefix is base64 and can contain "/", so it must be split at the
    // provider ("/com."), not at the second "/".
    WQCheck(wq_hd_parse_fp_blob(@"fp:/ab/cd+ef==/com.apple.mobileslideshow.PhotosFileProvider//../../../../Data", &blob));
    WQCheck([blob isEqualToString:@"ab/cd+ef=="]);
    WQCheck(wq_hd_parse_fp_blob(@"fp:/plainblob/com.apple.FileProvider.LocalStorage//fid=42", &blob));
    WQCheck([blob isEqualToString:@"plainblob"]);
    WQCheck(!wq_hd_parse_fp_blob(@"not-a-bookmark", NULL));
    WQCheck(!wq_hd_parse_fp_blob(@"fp:///", NULL));
}

static void TestListingReturnsFullPaths(void)
{
    NSArray *children = wq_hd_child_paths(@"/private/var/mobile/Containers/Data/Application",
                                          @[@"BEEA3FEB-9112-45DB-90FE-E146A96A53D5",
                                            @"0072C909-3063-4578-B0BA-387B4EBBCE06"]);
    WQCheck(([children isEqualToArray:@[
        @"/private/var/mobile/Containers/Data/Application/0072C909-3063-4578-B0BA-387B4EBBCE06",
        @"/private/var/mobile/Containers/Data/Application/BEEA3FEB-9112-45DB-90FE-E146A96A53D5"]]));
    WQCheck([wq_hd_child_paths(@"/x", @[]) isEqualToArray:@[]]);
}

static void TestRoutes(void)
{
    WQCheck(wq_hotdog_supports(@"/private/var/mobile/Containers/Data/Application"));
    WQCheck(wq_hotdog_supports(@"/private/var/mobile/Media"));
    WQCheck(wq_hotdog_supports(@"/private/var/mobile/Library/Preferences"));
    WQCheck(!wq_hotdog_supports(@"/private/var/root"));
    WQCheck(!wq_hotdog_supports(@"/private/var/mobile/LibraryEvil"));

    WQCheck(wq_hotdog_supports(@"/private/var/mobile"));
    WQCheck(wq_hotdog_supports(@"/private/var/mobile/Library/Preferences"));
    // A caller may still hold the /var spelling; normalization must accept it.
    WQCheck(wq_hotdog_supports(@"/var/mobile/Containers/Data/Application"));
    WQCheck([wq_hd_norm(@"/var/mobile/Library/Preferences") isEqualToString:@"/private/var/mobile/Library/Preferences"]);
    WQCheck([wq_hd_norm(@"/private/var/mobile/Media") isEqualToString:@"/private/var/mobile/Media"]);
    WQCheck(!wq_hotdog_supports(@"/private/var/mobile/LibraryEvil"));
    WQCheck([wq_hd_photos_item(@"/private/var/mobile") isEqualToString:@"../../../../.."]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Media") isEqualToString:@"../../../../../Media"]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Media/DCIM") isEqualToString:@"../../../../../Media/DCIM"]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Library") isEqualToString:@"../../../../../Library"]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Library/Preferences")
             isEqualToString:@"../../../../../Library/Preferences"]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Containers") isEqualToString:@"../../../.."]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Containers/Data/Application")
             isEqualToString:@"../../../../Data/Application"]);
}

int main(void)
{
    @autoreleasepool {
        TestLocalCarrierAndRewrite();
        TestMalformedBookmarks();
        TestFpIdentifierParsing();
        TestListingReturnsFullPaths();
        TestRoutes();
        if (failures) {
            fprintf(stderr, "WQHotdogTests: %d failure(s)\n", failures);
            return 1;
        }
        puts("WQHotdogTests: all tests passed");
        return 0;
    }
}

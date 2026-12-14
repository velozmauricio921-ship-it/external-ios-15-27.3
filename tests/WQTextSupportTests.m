#import <Foundation/Foundation.h>
#import "WQTextSupport.h"

static int failures;

#define WQCheck(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #condition); \
        failures++; \
    } \
} while (0)

static NSData *utf8(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }

static NSString *decoded(NSData *data) { return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]; }

int main(void)
{
    @autoreleasepool {
        // "a中😀": 1 + 3 + 4 bytes. Every cut decodes to the complete characters before it.
        NSData *text = utf8(@"a中😀");
        WQCheck(text.length == 8);
        NSArray<NSString *> *expected = @[@"", @"a", @"a", @"a", @"a中", @"a中", @"a中", @"a中", @"a中😀"];
        for (NSUInteger cut = 0; cut <= text.length; cut++) {
            NSData *prefix = WQUTF8Prefix(text, cut);
            WQCheck([decoded(prefix) isEqualToString:expected[cut]]);
        }
        // A plain cut inside 中 doesn't decode at all: what the viewer did before.
        WQCheck(decoded([text subdataWithRange:NSMakeRange(0, 3)]) == nil);
        // Invalid bytes before the end are kept, so the decoder still rejects them.
        const uint8_t bad[] = { 'a', 0xFF, 'b', 0xE4, 0xB8 };
        NSData *badData = [NSData dataWithBytes:bad length:sizeof bad];
        WQCheck(WQUTF8CompletePrefixLength(badData) == 3);
        WQCheck(decoded(WQUTF8Prefix(badData, 4)) == nil);
        const uint8_t stray[] = { 0x80, 0x80 };
        WQCheck(WQUTF8CompletePrefixLength([NSData dataWithBytes:stray length:2]) == 2);
        WQCheck(WQUTF8CompletePrefixLength([NSData data]) == 0);
        WQCheck(WQUTF8Prefix(text, 100) == text);
    }
    if (failures) return 1;
    printf("PASS: UTF-8 preview cut\n");
    return 0;
}

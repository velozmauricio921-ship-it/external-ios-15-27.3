//
//  WQTextSupport.h
//  BAIJ STORE
//
//  Pure text helpers (no UIKit), so they can be tested.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The length of `data` without a UTF-8 character cut off at its end: a
// preview cut at a fixed byte count can end inside a multi-byte character,
// and the whole prefix then fails to decode. Only an incomplete sequence at
// the very end is dropped; invalid bytes anywhere else still fail decoding.
static inline NSUInteger WQUTF8CompletePrefixLength(NSData *data)
{
    const uint8_t *bytes = data.bytes;
    NSUInteger length = data.length, trailing = 0;
    while (trailing < 3 && trailing < length && (bytes[length - 1 - trailing] & 0xC0) == 0x80) trailing++;
    if (trailing == length) return length;   // only continuation bytes: not ours to judge
    uint8_t lead = bytes[length - 1 - trailing];
    NSUInteger needed = (lead & 0x80) == 0x00 ? 1 : (lead & 0xE0) == 0xC0 ? 2 : (lead & 0xF0) == 0xE0 ? 3 : (lead & 0xF8) == 0xF0 ? 4 : 0;
    if (needed == 0 || trailing + 1 >= needed) return length;   // invalid lead (the decoder says so) or complete
    return length - 1 - trailing;
}

// `data` cut to at most `limit` bytes, never inside a UTF-8 character.
static inline NSData *WQUTF8Prefix(NSData *data, NSUInteger limit)
{
    if (data.length <= limit) return data;
    NSData *cut = [data subdataWithRange:NSMakeRange(0, limit)];
    return [cut subdataWithRange:NSMakeRange(0, WQUTF8CompletePrefixLength(cut))];
}

NS_ASSUME_NONNULL_END

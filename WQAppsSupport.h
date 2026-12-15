#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#import "WQArchive.h"
#import "WQLocalization.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <string.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

// Portable, side-effect-free validation shared by the Apps implementation and
// its macOS fixture tests. Filesystem agreement is checked by WQApps.m.
static inline BOOL WQAppsSupportIsBool(id value)
{
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static inline BOOL WQAppsSupportBundleIDValid(NSString *bundleID)
{
    if (![bundleID isKindOfClass:NSString.class] || bundleID.length < 3 || bundleID.length > 255) return NO;
    if ([bundleID hasPrefix:@"."] || [bundleID hasSuffix:@"."] || [bundleID containsString:@".."]) return NO;
    static NSCharacterSet *bad;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bad = [[NSCharacterSet characterSetWithCharactersInString:
                @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"] invertedSet];
    });
    // No dot required: some older App Store apps have one-word bundle ids
    // (Pinterest's is "pinterest"); the characters above keep it a safe folder name.
    return [bundleID rangeOfCharacterFromSet:bad].location == NSNotFound;
}

// App Group backups sit next to app backups (AppBackups/<group id>/...),
// told apart by the identifier: iOS group identifiers start with "group.".
// A group backup has one part, "Group": everything in the group folder except
// the container's own metadata file.
static NSString *const kWQGroupBackupPart = @"Group";

static inline BOOL WQAppsSupportIsGroupID(NSString *identifier)
{
    return WQAppsSupportBundleIDValid(identifier) && [identifier hasPrefix:@"group."] && identifier.length > 6;
}

static inline NSArray<NSString *> *WQAppsSupportBackupParts(NSString *identifier)
{
    return WQAppsSupportIsGroupID(identifier) ? @[kWQGroupBackupPart] : @[@"Documents", @"Library"];
}

// How an App Group's identifier relates to an app's bundle identifier:
// 2 = it names the app (group.<app id>, group.<app id>.shared, or the app id
// extends it), 1 = same developer (the first two parts match, Apple's own
// excepted, which share them across all their apps), 0 = unrelated. iOS
// doesn't say which app owns a group, so this is a best guess from the names.
static inline NSInteger WQAppsSupportGroupRelation(NSString *groupID, NSString *bundleID)
{
    if (!WQAppsSupportIsGroupID(groupID) || !WQAppsSupportBundleIDValid(bundleID)) return 0;
    NSString *group = [groupID substringFromIndex:6].lowercaseString;
    NSString *app = bundleID.lowercaseString;
    if ([group isEqualToString:app] || [group hasPrefix:[app stringByAppendingString:@"."]] ||
        [app hasPrefix:[group stringByAppendingString:@"."]]) return 2;
    NSArray<NSString *> *g = [group componentsSeparatedByString:@"."], *a = [app componentsSeparatedByString:@"."];
    if (g.count < 2 || a.count < 2) return 0;
    if (![g[0] isEqualToString:a[0]] || ![g[1] isEqualToString:a[1]]) return 0;
    if ([g[0] isEqualToString:@"com"] && [g[1] isEqualToString:@"apple"]) return 0;
    return 1;
}

static inline BOOL WQAppsSupportIsInteger(id value)
{
    if (![value isKindOfClass:NSNumber.class]) return NO;
    if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    const char *type = [(NSNumber *)value objCType];
    return strcmp(type, @encode(char)) == 0 || strcmp(type, @encode(unsigned char)) == 0 ||
           strcmp(type, @encode(short)) == 0 || strcmp(type, @encode(unsigned short)) == 0 ||
           strcmp(type, @encode(int)) == 0 || strcmp(type, @encode(unsigned int)) == 0 ||
           strcmp(type, @encode(long)) == 0 || strcmp(type, @encode(unsigned long)) == 0 ||
           strcmp(type, @encode(long long)) == 0 || strcmp(type, @encode(unsigned long long)) == 0;
}

static inline BOOL WQAppsSupportManifestFailure(NSString **errorOut, NSString *message)
{
    if (errorOut) *errorOut = message;
    return NO;
}

static inline BOOL WQAppsSupportManifestFields(NSDictionary *manifest, NSString *bundleID,
                                        NSArray<NSString *> **partsOut, NSString **errorOut)
{
    if (![manifest isKindOfClass:NSDictionary.class]) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest is not a dictionary");
    }
    if (!WQAppsSupportIsBool(manifest[@"Complete"]) || ![manifest[@"Complete"] boolValue]) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest is not marked complete");
    }
    if (!WQAppsSupportIsInteger(manifest[@"Format"]) || [manifest[@"Format"] unsignedIntegerValue] != 1) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest format is unsupported");
    }
    if (![manifest[@"BundleID"] isKindOfClass:NSString.class] ||
        ![(NSString *)manifest[@"BundleID"] length] ||
        ![(NSString *)manifest[@"BundleID"] isEqualToString:bundleID]) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest belongs to another app");
    }
    if (![manifest[@"Created"] isKindOfClass:NSDate.class]) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest has no valid creation timestamp");
    }
    id reason = manifest[@"Reason"];
    if (reason && ![reason isKindOfClass:NSString.class]) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest reason is malformed");
    }
    id sequence = manifest[@"Sequence"];
    if (sequence && (!WQAppsSupportIsInteger(sequence) || [sequence compare:@1] == NSOrderedAscending)) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest sequence is malformed");
    }
    NSArray *parts = manifest[@"Parts"];
    if (![parts isKindOfClass:NSArray.class]) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest parts are malformed");
    }
    NSArray<NSString *> *order = WQAppsSupportBackupParts(bundleID);
    NSSet *allowed = [NSSet setWithArray:order];
    BOOL group = WQAppsSupportIsGroupID(bundleID);
    id kind = manifest[@"Kind"];
    if (group ? ![kind isEqual:@"AppGroup"] : (kind != nil)) {
        return WQAppsSupportManifestFailure(errorOut, @"The backup manifest belongs to another app");
    }
    NSMutableSet *seen = [NSMutableSet setWithCapacity:parts.count];
    for (id part in parts) {
        if (![part isKindOfClass:NSString.class] || ![allowed containsObject:part] || [seen containsObject:part]) {
            return WQAppsSupportManifestFailure(errorOut, @"The backup manifest contains an invalid or duplicate part");
        }
        [seen addObject:part];
    }
    NSMutableArray *canonical = [NSMutableArray arrayWithCapacity:seen.count];
    for (NSString *part in order)
        if ([seen containsObject:part]) [canonical addObject:part];
    id hashes = manifest[@"PartHashes"];
    if (hashes) {
        if (![hashes isKindOfClass:NSDictionary.class]) {
            return WQAppsSupportManifestFailure(errorOut, @"The backup manifest hashes are malformed");
        }
        NSDictionary *partHashes = hashes;
        if (![[NSSet setWithArray:partHashes.allKeys] isEqualToSet:seen]) {
            return WQAppsSupportManifestFailure(errorOut, @"The backup manifest hashes do not match its parts");
        }
        for (id key in partHashes) {
            id hash = partHashes[key];
            if (![key isKindOfClass:NSString.class] || ![allowed containsObject:key] ||
                ![hash isKindOfClass:NSString.class] || ![hash length]) {
                return WQAppsSupportManifestFailure(errorOut, @"The backup manifest has an invalid part hash");
            }
        }
    }
    if (partsOut) *partsOut = canonical;
    return YES;
}

static inline void WQAppsSupportHashU64(CC_SHA256_CTX *ctx, uint64_t value)
{
    uint8_t bytes[8];
    for (NSUInteger i = 0; i < 8; i++) bytes[i] = (uint8_t)(value >> (56 - 8 * i));
    CC_SHA256_Update(ctx, bytes, (CC_LONG)sizeof(bytes));
}

static inline void WQAppsSupportHashBlob(CC_SHA256_CTX *ctx, const void *bytes, NSUInteger length)
{
    WQAppsSupportHashU64(ctx, (uint64_t)length);
    if (length) CC_SHA256_Update(ctx, bytes, (CC_LONG)length);
}

// Sockets, FIFOs and device files: wq_copy_contents leaves them out (they
// hold no data), so they are not part of the supported tree either.
static inline BOOL WQAppsSupportIsUnsupportedSpecial(mode_t mode)
{
    return S_ISSOCK(mode) || S_ISFIFO(mode) || S_ISCHR(mode) || S_ISBLK(mode);
}

// Every item below `path`, relative to it, in one fixed order: the tree
// signatures hash items in this order, so it must not depend on the disk's.
static inline NSArray<NSString *> *WQAppsSupportSortedRelativePaths(NSString *path)
{
    NSMutableArray<NSString *> *relativePaths = [NSMutableArray new];
    @autoreleasepool {
        for (NSString *relative in [NSFileManager.defaultManager enumeratorAtPath:path]) {
            // A container's own metadata file is iOS's: never copied, so never
            // compared (it can't exist in a backup, so no hash changes).
            if ([relative isEqualToString:kWQContainerMetadataName]) continue;
            [relativePaths addObject:relative];
        }
    }
    [relativePaths sortUsingSelector:@selector(compare:)];
    return relativePaths;
}

// Deterministic SHA-256 over length-prefixed tree metadata. `includeIdentity`
// adds inode/mtime/ctime for source-stability checks; the shape variant omits
// them and is suitable for comparing a source with its copy. A digest keeps
// memory bounded and makes filenames containing delimiters unambiguous.
// Unsupported special entries (see above) are left out of both variants and
// counted in *omitted, so a source and its copy describe the same tree.
static inline NSString *WQAppsSupportTreeSignatureOmitting(NSString *path, BOOL includeIdentity,
                                                           BOOL *exists, NSUInteger *omitted, NSString **errorOut)
{
    if (omitted) *omitted = 0;
    struct stat rootStat;
    if (lstat(path.fileSystemRepresentation, &rootStat) != 0) {
        if (errno == ENOENT) {
            if (exists) *exists = NO;
            return @"<missing>";
        }
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", path.lastPathComponent];
        return nil;
    }
    if (!S_ISDIR(rootStat.st_mode)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ is not a directory", path.lastPathComponent];
        return nil;
    }
    NSError *listError = nil;
    if (![NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:&listError]) {
        if (errorOut) *errorOut = listError.localizedDescription ?: [NSString stringWithFormat:@"Cannot read %@", path.lastPathComponent];
        return nil;
    }
    if (exists) *exists = YES;

    NSArray<NSString *> *relativePaths = WQAppsSupportSortedRelativePaths(path);

    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    // A pool per item: a restore walks trees of 100k+ files several times in
    // one block. The error leaves the pool in a strong local.
    NSString *failure = nil;
    int failureErrno = 0;
    for (NSString *relative in relativePaths) {
        @autoreleasepool {
            NSString *item = [path stringByAppendingPathComponent:relative];
            struct stat itemStat;
            if (lstat(item.fileSystemRepresentation, &itemStat) != 0) {
                failure = [NSString stringWithFormat:@"Cannot inspect %@", relative];
                break;
            }
            if (WQAppsSupportIsUnsupportedSpecial(itemStat.st_mode)) {
                if (omitted) (*omitted)++;
                continue;
            }
            unsigned type = (unsigned)(itemStat.st_mode & S_IFMT);
            const char *name = relative.UTF8String;
            NSUInteger nameLength = name ? strlen(name) : 0;
            if (!name) {
                failure = [NSString stringWithFormat:@"Cannot encode %@", relative];
                break;
            }
            uint8_t tag = includeIdentity ? 'I' : 'S';
            CC_SHA256_Update(&ctx, &tag, 1);
            WQAppsSupportHashBlob(&ctx, name, nameLength);
            WQAppsSupportHashU64(&ctx, type);
            WQAppsSupportHashU64(&ctx, (uint64_t)(itemStat.st_mode & 07777));
            if (includeIdentity) {
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_ino);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_size);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_mtimespec.tv_sec);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_mtimespec.tv_nsec);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_ctimespec.tv_sec);
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_ctimespec.tv_nsec);
            } else if (type == S_IFREG) {
                WQAppsSupportHashU64(&ctx, (uint64_t)itemStat.st_size);
            } else if (type == S_IFLNK) {
                char target[PATH_MAX];
                ssize_t length = readlink(item.fileSystemRepresentation, target, sizeof(target) - 1);
                if (length < 0 || length >= (ssize_t)sizeof(target) - 1) {
                    failure = [NSString stringWithFormat:@"Cannot inspect link %@", relative];
                    break;
                }
                WQAppsSupportHashBlob(&ctx, target, (NSUInteger)length);
            }
        }
        if (failure) break;
    }
    if (failure) {
        if (errorOut) *errorOut = failure;
        if (failureErrno) errno = failureErrno;
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static inline NSString *WQAppsSupportTreeSignature(NSString *path, BOOL includeIdentity,
                                                   BOOL *exists, NSString **errorOut)
{
    return WQAppsSupportTreeSignatureOmitting(path, includeIdentity, exists, NULL, errorOut);
}

// What the shape signature compares, per item: "dir 0755", "file 0644 1234
// bytes", "link 0755 -> target". Same rules as the signature (special files
// and the top-level container metadata file left out). nil if unreadable.
static inline NSDictionary<NSString *, NSString *> *WQAppsSupportTreeShapeItems(NSString *path)
{
    struct stat rootStat;
    if (lstat(path.fileSystemRepresentation, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) return nil;
    NSMutableDictionary<NSString *, NSString *> *items = [NSMutableDictionary new];
    for (NSString *relative in WQAppsSupportSortedRelativePaths(path)) {
        @autoreleasepool {
            NSString *item = [path stringByAppendingPathComponent:relative];
            struct stat st;
            if (lstat(item.fileSystemRepresentation, &st) != 0) { items[relative] = @"unreadable"; continue; }
            if (WQAppsSupportIsUnsupportedSpecial(st.st_mode)) continue;
            unsigned mode = (unsigned)(st.st_mode & 07777);
            if (S_ISDIR(st.st_mode)) items[relative] = [NSString stringWithFormat:@"folder %04o", mode];
            else if (S_ISREG(st.st_mode)) items[relative] = [NSString stringWithFormat:@"file %04o %llu bytes", mode, (unsigned long long)st.st_size];
            else if (S_ISLNK(st.st_mode)) {
                char target[PATH_MAX];
                ssize_t length = readlink(item.fileSystemRepresentation, target, sizeof(target) - 1);
                NSString *to = length >= 0 ? [[NSString alloc] initWithBytes:target length:(NSUInteger)length encoding:NSUTF8StringEncoding] : nil;
                items[relative] = [NSString stringWithFormat:@"link %04o -> %@", mode, to ?: @"?"];
            } else items[relative] = [NSString stringWithFormat:@"type %o %04o", (unsigned)(st.st_mode & S_IFMT), mode];
        }
    }
    return items;
}

// Every item whose description differs between two item maps, sorted, as
// "path: missing in the copy", "path: only in the copy" or "path: <a> -> <b>".
// `limit` caps the list; *total gets the count.
static inline NSArray<NSString *> *WQAppsSupportItemDifferences(NSDictionary<NSString *, NSString *> *a,
                                                                NSDictionary<NSString *, NSString *> *b,
                                                                NSString *goneText, NSString *newText,
                                                                NSUInteger limit, NSUInteger *total)
{
    NSMutableSet *names = [NSMutableSet setWithArray:a.allKeys];
    [names addObjectsFromArray:b.allKeys];
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    NSUInteger count = 0;
    for (NSString *name in [names.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *x = a[name], *y = b[name];
        if (x && y && [x isEqualToString:y]) continue;
        count++;
        if (out.count >= limit) continue;
        if (!y) [out addObject:[NSString stringWithFormat:@"%@: %@ (%@)", name, goneText, x]];
        else if (!x) [out addObject:[NSString stringWithFormat:@"%@: %@ (%@)", name, newText, y]];
        else [out addObject:[NSString stringWithFormat:@"%@: %@ -> %@", name, x, y]];
    }
    if (total) *total = count;
    return out;
}

// Every item where `copy` differs from `original` by the shape rules.
static inline NSArray<NSString *> *WQAppsSupportTreeShapeDifferences(NSString *original, NSString *copy,
                                                                    NSUInteger limit, NSUInteger *total)
{
    if (total) *total = 0;
    NSDictionary *a = WQAppsSupportTreeShapeItems(original), *b = WQAppsSupportTreeShapeItems(copy);
    if (!a || !b) {
        if (total) *total = 1;
        return @[!a ? @"the original can't be read" : @"the copy can't be read"];
    }
    return WQAppsSupportItemDifferences(a, b, @"missing in the copy", @"only in the copy", limit, total);
}

// What the identity signature compares, per item (inode, size, modification
// and change time): two maps of the same tree taken at different times show
// what was written in between. nil if the root can't be read.
static inline NSDictionary<NSString *, NSString *> *WQAppsSupportTreeIdentityItems(NSString *path)
{
    struct stat rootStat;
    if (lstat(path.fileSystemRepresentation, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) return nil;
    NSMutableDictionary<NSString *, NSString *> *items = [NSMutableDictionary new];
    for (NSString *relative in WQAppsSupportSortedRelativePaths(path)) {
        @autoreleasepool {
            struct stat st;
            if (lstat([path stringByAppendingPathComponent:relative].fileSystemRepresentation, &st) != 0) continue;
            if (WQAppsSupportIsUnsupportedSpecial(st.st_mode)) continue;
            items[relative] = [NSString stringWithFormat:@"%s %llu bytes, inode %llu, modified %ld.%09ld, changed %ld.%09ld",
                               S_ISDIR(st.st_mode) ? "folder" : S_ISLNK(st.st_mode) ? "link" : "file",
                               (unsigned long long)st.st_size, (unsigned long long)st.st_ino,
                               (long)st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec,
                               (long)st.st_ctimespec.tv_sec, st.st_ctimespec.tv_nsec];
        }
    }
    return items;
}

// Feeds the part digest and, while a listing is recorded, the item's own digest.
static inline void WQAppsSupportHashBoth(CC_SHA256_CTX *ctx, CC_SHA256_CTX *item, const void *bytes, CC_LONG length)
{
    CC_SHA256_Update(ctx, bytes, length);
    if (item) CC_SHA256_Update(item, bytes, length);
}

static inline void WQAppsSupportHashBothU64(CC_SHA256_CTX *ctx, CC_SHA256_CTX *item, uint64_t value)
{
    WQAppsSupportHashU64(ctx, value);
    if (item) WQAppsSupportHashU64(item, value);
}

static inline void WQAppsSupportHashBothBlob(CC_SHA256_CTX *ctx, CC_SHA256_CTX *item, const void *bytes, NSUInteger length)
{
    WQAppsSupportHashBlob(ctx, bytes, length);
    if (item) WQAppsSupportHashBlob(item, bytes, length);
}

// One listing entry: "<kind> <size> <digest prefix>", kind f(ile), d(irectory),
// l(ink) or o(ther). It only explains a changed part digest; it never decides
// whether a backup is trusted.
static inline NSString *WQAppsSupportListingEntry(mode_t mode, off_t size, const unsigned char *digest)
{
    char kind = S_ISREG(mode) ? 'f' : S_ISDIR(mode) ? 'd' : S_ISLNK(mode) ? 'l' : 'o';
    NSMutableString *entry = [NSMutableString stringWithFormat:@"%c %lld ", kind, (long long)size];
    for (NSUInteger i = 0; i < 8; i++) [entry appendFormat:@"%02x", digest[i]];
    return entry;
}

// Content-level digest for backup verification: metadata plus every regular
// file's bytes. Reading is streamed; a file that changes while it is hashed
// fails with an error rather than producing a torn digest. With `listing`,
// each item's relative path is also recorded with its own digest (see
// WQAppsSupportListingEntry), so a changed part can say which files differ.
static inline NSString *WQAppsSupportTreeContentSignatureListing(NSString *path, BOOL *exists,
                                                                 NSMutableDictionary<NSString *, NSString *> *listing,
                                                                 NSString **errorOut)
{
    struct stat rootStat;
    if (lstat(path.fileSystemRepresentation, &rootStat) != 0) {
        if (errno == ENOENT) {
            if (exists) *exists = NO;
            return @"<missing>";
        }
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", path.lastPathComponent];
        return nil;
    }
    if (!S_ISDIR(rootStat.st_mode)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ is not a directory", path.lastPathComponent];
        return nil;
    }
    NSError *listError = nil;
    if (![NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:&listError]) {
        if (errorOut) *errorOut = listError.localizedDescription ?: [NSString stringWithFormat:@"Cannot read %@", path.lastPathComponent];
        return nil;
    }
    if (exists) *exists = YES;

    NSArray<NSString *> *relativePaths = WQAppsSupportSortedRelativePaths(path);

    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    CC_SHA256_CTX itemCtx;
    CC_SHA256_CTX *item = listing ? &itemCtx : NULL;
    uint8_t buffer[65536];
    // A pool per item: a restore walks trees of 100k+ files several times in
    // one block. The error leaves the pool in a strong local.
    NSString *failure = nil;
    int failureErrno = 0;
    for (NSString *relative in relativePaths) {
        @autoreleasepool {
            NSString *itemPath = [path stringByAppendingPathComponent:relative];
            struct stat itemStat;
            if (lstat(itemPath.fileSystemRepresentation, &itemStat) != 0) {
                failure = [NSString stringWithFormat:@"Cannot inspect %@", relative];
                break;
            }
            const char *name = relative.UTF8String;
            if (!name) {
                failure = [NSString stringWithFormat:@"Cannot encode %@", relative];
                break;
            }
            if (item) CC_SHA256_Init(item);
            uint8_t tag = 'C';
            WQAppsSupportHashBoth(&ctx, item, &tag, 1);
            WQAppsSupportHashBothBlob(&ctx, item, name, strlen(name));
            WQAppsSupportHashBothU64(&ctx, item, (uint64_t)(itemStat.st_mode & S_IFMT));
            WQAppsSupportHashBothU64(&ctx, item, (uint64_t)(itemStat.st_mode & 07777));
            WQAppsSupportHashBothU64(&ctx, item, (uint64_t)itemStat.st_size);
            if (S_ISREG(itemStat.st_mode)) {
                int fd = open(itemPath.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
                if (fd < 0) {
                    failure = [NSString stringWithFormat:@"Cannot read %@", relative];
                    break;
                }
                struct stat after;
                BOOL ok = fstat(fd, &after) == 0 && S_ISREG(after.st_mode) &&
                    after.st_dev == itemStat.st_dev && after.st_ino == itemStat.st_ino;
                for (;;) {
                    if (!ok) break;
                    ssize_t n = read(fd, buffer, sizeof(buffer));
                    if (n < 0) {
                        if (errno == EINTR) continue;
                        ok = NO;
                        break;
                    }
                    if (n == 0) break;
                    WQAppsSupportHashBoth(&ctx, item, buffer, (CC_LONG)n);
                }
                struct stat finalStat;
                if (ok && (fstat(fd, &finalStat) != 0 ||
                           finalStat.st_size != itemStat.st_size ||
                           finalStat.st_mtimespec.tv_sec != itemStat.st_mtimespec.tv_sec ||
                           finalStat.st_mtimespec.tv_nsec != itemStat.st_mtimespec.tv_nsec ||
                           finalStat.st_ctimespec.tv_sec != itemStat.st_ctimespec.tv_sec ||
                           finalStat.st_ctimespec.tv_nsec != itemStat.st_ctimespec.tv_nsec)) ok = NO;
                int err = errno;
                close(fd);
                if (!ok) {
                    failure = [NSString stringWithFormat:@"%@ changed while it was read", relative];
                    failureErrno = err;
                    break;
                }
            } else if (S_ISLNK(itemStat.st_mode)) {
                char target[PATH_MAX];
                ssize_t length = readlink(itemPath.fileSystemRepresentation, target, sizeof(target) - 1);
                if (length < 0 || length >= (ssize_t)sizeof(target) - 1) {
                    failure = [NSString stringWithFormat:@"Cannot inspect link %@", relative];
                    break;
                }
                WQAppsSupportHashBothBlob(&ctx, item, target, (NSUInteger)length);
            }
            if (item) {
                unsigned char itemDigest[CC_SHA256_DIGEST_LENGTH];
                CC_SHA256_Final(itemDigest, item);
                listing[relative] = WQAppsSupportListingEntry(itemStat.st_mode, itemStat.st_size, itemDigest);
            }
        }
        if (failure) break;
    }
    if (failure) {
        if (errorOut) *errorOut = failure;
        if (failureErrno) errno = failureErrno;
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static inline NSString *WQAppsSupportTreeContentSignature(NSString *path, BOOL *exists, NSString **errorOut)
{
    return WQAppsSupportTreeContentSignatureListing(path, exists, nil, errorOut);
}

// What differs between two listings: sorted "added", "removed" and "changed"
// paths. A directory whose own entry changed only because something inside it
// was added, removed or changed is left out, so the result names the files.
static inline NSDictionary<NSString *, NSArray<NSString *> *> *WQAppsSupportListingDiff(NSDictionary *before, NSDictionary *after)
{
    NSMutableArray<NSString *> *added = [NSMutableArray new], *removed = [NSMutableArray new], *changed = [NSMutableArray new];
    for (id key in after) {
        if (![key isKindOfClass:NSString.class]) continue;
        id old = before[key];
        if (!old) [added addObject:key];
        else if (![old isEqual:after[key]]) [changed addObject:key];
    }
    for (id key in before)
        if ([key isKindOfClass:NSString.class] && !after[key]) [removed addObject:key];
    NSMutableArray<NSString *> *all = [NSMutableArray arrayWithArray:added];
    [all addObjectsFromArray:removed];
    [all addObjectsFromArray:changed];
    NSIndexSet *covered = [changed indexesOfObjectsPassingTest:^BOOL(NSString *candidate, NSUInteger __unused i, BOOL *__unused stop) {
        id entry = after[candidate];
        if (![entry isKindOfClass:NSString.class] || ![entry hasPrefix:@"d "]) return NO;
        NSString *prefix = [candidate stringByAppendingString:@"/"];
        for (NSString *other in all)
            if ([other hasPrefix:prefix]) return YES;
        return NO;
    }];
    [changed removeObjectsAtIndexes:covered];
    return @{ @"added": [added sortedArrayUsingSelector:@selector(compare:)],
              @"removed": [removed sortedArrayUsingSelector:@selector(compare:)],
              @"changed": [changed sortedArrayUsingSelector:@selector(compare:)] };
}

// A short human summary of a listing diff, naming at most `limit` paths
// (prefixed with `part`), e.g. "Library: 2 changed, 1 removed (Library/Caches/a.db changed, ...)".
static inline NSString *WQAppsSupportListingDiffSummary(NSDictionary<NSString *, NSArray<NSString *> *> *diff,
                                                        NSString *part, NSUInteger limit)
{
    NSMutableArray<NSString *> *counts = [NSMutableArray new], *names = [NSMutableArray new];
    NSUInteger total = 0;
    for (NSString *kind in @[@"changed", @"removed", @"added"]) {
        NSArray<NSString *> *paths = diff[kind];
        if (!paths.count) continue;
        total += paths.count;
        [counts addObject:[NSString stringWithFormat:@"%lu %@", (unsigned long)paths.count, kind]];
        for (NSString *relative in paths) {
            if (names.count >= limit) break;
            [names addObject:[NSString stringWithFormat:@"%@/%@ %@", part, relative, kind]];
        }
    }
    if (!total) return [NSString stringWithFormat:@"%@: no file differs (only the part itself changed)", part];
    NSString *more = total > names.count ? [NSString stringWithFormat:@", and %lu more", (unsigned long)(total - names.count)] : @"";
    return [NSString stringWithFormat:@"%@: %@ (%@%@)", part, [counts componentsJoinedByString:@", "],
            [names componentsJoinedByString:@", "], more];
}

// One item's listing entry, computed exactly as
// WQAppsSupportTreeContentSignatureListing records it. nil when the item
// can't be read or changed while it was read: unlike the backup's own
// listing, this one is taken from live data, where that is expected.
static inline NSString *WQAppsSupportItemListingEntry(NSString *root, NSString *relative, const struct stat *itemStat)
{
    NSString *itemPath = [root stringByAppendingPathComponent:relative];
    const char *name = relative.UTF8String;
    if (!name) return nil;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    uint8_t tag = 'C';
    CC_SHA256_Update(&ctx, &tag, 1);
    WQAppsSupportHashBlob(&ctx, name, strlen(name));
    WQAppsSupportHashU64(&ctx, (uint64_t)(itemStat->st_mode & S_IFMT));
    WQAppsSupportHashU64(&ctx, (uint64_t)(itemStat->st_mode & 07777));
    WQAppsSupportHashU64(&ctx, (uint64_t)itemStat->st_size);
    if (S_ISREG(itemStat->st_mode)) {
        int fd = open(itemPath.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) return nil;
        struct stat after;
        BOOL ok = fstat(fd, &after) == 0 && S_ISREG(after.st_mode) &&
            after.st_dev == itemStat->st_dev && after.st_ino == itemStat->st_ino;
        uint8_t buffer[65536];
        while (ok) {
            ssize_t n = read(fd, buffer, sizeof(buffer));
            if (n < 0) {
                if (errno == EINTR) continue;
                ok = NO;
                break;
            }
            if (n == 0) break;
            CC_SHA256_Update(&ctx, buffer, (CC_LONG)n);
        }
        struct stat finalStat;
        if (ok && (fstat(fd, &finalStat) != 0 || finalStat.st_size != itemStat->st_size ||
                   finalStat.st_mtimespec.tv_sec != itemStat->st_mtimespec.tv_sec ||
                   finalStat.st_mtimespec.tv_nsec != itemStat->st_mtimespec.tv_nsec)) ok = NO;
        close(fd);
        if (!ok) return nil;
    } else if (S_ISLNK(itemStat->st_mode)) {
        char target[PATH_MAX];
        ssize_t length = readlink(itemPath.fileSystemRepresentation, target, sizeof(target) - 1);
        if (length < 0 || length >= (ssize_t)sizeof(target) - 1) return nil;
        WQAppsSupportHashBlob(&ctx, target, (NSUInteger)length);
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    return WQAppsSupportListingEntry(itemStat->st_mode, itemStat->st_size, digest);
}

// Compares the live tree at `live` with the listing a backup recorded for
// that part. Returns sorted relative paths, seen from now:
//   "changed": in both, but the file, link or kind of item differs
//   "new":     only in the live tree (a restore removes it)
//   "deleted": only in the backup (a restore brings it back)
// plus "unreadable": live files that couldn't be read, so nothing is known.
// Only files whose size matches the backup's are read; a different size is
// already an answer. Folders count by presence only: their own entry changes
// with every file inside. Sockets, pipes and device files are never in a
// backup and are left out. nil when cancelled or `live` can't be read.
static inline NSDictionary<NSString *, NSArray<NSString *> *> *WQAppsSupportCompareListingWithTree(
    NSDictionary *recorded, NSString *live, BOOL (^cancelled)(void), void (^progress)(NSUInteger done, NSUInteger total))
{
    struct stat rootStat;
    if (lstat(live.fileSystemRepresentation, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) return nil;
    NSArray<NSString *> *relativePaths = WQAppsSupportSortedRelativePaths(live);
    NSMutableArray<NSString *> *changed = [NSMutableArray new], *added = [NSMutableArray new],
        *deleted = [NSMutableArray new], *unreadable = [NSMutableArray new];
    NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:relativePaths.count];
    NSUInteger done = 0;
    for (NSString *relative in relativePaths) {
        @autoreleasepool {
            if (progress && (done % 200) == 0) progress(done, relativePaths.count);
            done++;
            struct stat st;
            NSString *itemPath = [live stringByAppendingPathComponent:relative];
            if (lstat(itemPath.fileSystemRepresentation, &st) != 0) continue;   // gone since it was listed
            if (!S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode) && !S_ISLNK(st.st_mode)) continue;
            [seen addObject:relative];
            id before = recorded[relative];
            if (![before isKindOfClass:NSString.class]) { [added addObject:relative]; continue; }
            NSString *old = before;
            if (S_ISDIR(st.st_mode)) {
                if (![old hasPrefix:@"d "]) [changed addObject:relative];
                continue;
            }
            // "<kind> <size> ": a mismatch here needs no reading.
            char kind = S_ISREG(st.st_mode) ? 'f' : 'l';
            NSString *shape = [NSString stringWithFormat:@"%c %lld ", kind, (long long)st.st_size];
            if (![old hasPrefix:shape]) { [changed addObject:relative]; continue; }
            NSString *now = WQAppsSupportItemListingEntry(live, relative, &st);
            if (!now) [unreadable addObject:relative];
            else if (![now isEqualToString:old]) [changed addObject:relative];
        }
        if (cancelled && cancelled()) return nil;
    }
    for (id key in recorded)
        if ([key isKindOfClass:NSString.class] && ![seen containsObject:key]) [deleted addObject:key];
    [deleted sortUsingSelector:@selector(compare:)];
    if (progress) progress(relativePaths.count, relativePaths.count);
    return @{ @"changed": changed, @"new": added, @"deleted": deleted, @"unreadable": unreadable };
}

static inline NSUInteger WQAppsSupportBackupSequence(NSString *name)
{
    if (![name isKindOfClass:NSString.class] || !name.length) return 0;
    if ([name hasSuffix:@")"]) {
        NSRange open = [name rangeOfString:@" (" options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location + 3 < name.length) {
            NSString *digits = [name substringWithRange:NSMakeRange(open.location + 2, name.length - open.location - 3)];
            NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
            if (digits.length && [digits rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
                NSUInteger sequence = digits.integerValue;
                if (sequence > 0) return sequence;
            }
        }
    }
    return 1;
}

static inline NSComparisonResult WQAppsSupportCompareBackupMetadata(NSDate *dateA, NSUInteger sequenceA, NSString *nameA,
                                                              NSDate *dateB, NSUInteger sequenceB, NSString *nameB)
{
    NSComparisonResult dateOrder = [dateA compare:dateB];
    if (dateOrder != NSOrderedSame) return dateOrder;
    if (sequenceA < sequenceB) return NSOrderedAscending;
    if (sequenceA > sequenceB) return NSOrderedDescending;
    return [nameA compare:nameB options:NSNumericSearch];
}

typedef NS_ENUM(NSInteger, WQAppsSupportJournalState) {
    WQAppsSupportJournalMissing,
    WQAppsSupportJournalActive,
    WQAppsSupportJournalCommitted,
    WQAppsSupportJournalUnknown,
};

static inline WQAppsSupportJournalState WQAppsSupportJournalStateForDictionary(NSDictionary *journal)
{
    if (![journal isKindOfClass:NSDictionary.class]) return WQAppsSupportJournalMissing;
    id state = journal[@"State"];
    if (![state isKindOfClass:NSString.class]) return WQAppsSupportJournalUnknown;
    if ([state isEqualToString:@"Active"]) return WQAppsSupportJournalActive;
    if ([state isEqualToString:@"Committed"]) return WQAppsSupportJournalCommitted;
    return WQAppsSupportJournalUnknown;
}

// A new restore may start only when no recovery is pending. A committed
// journal is safe to clean up and replace; an Active or unknown journal must
// be recovered or explicitly discarded first.
static inline BOOL WQAppsSupportJournalAllowsNewRestore(WQAppsSupportJournalState state, NSString **error)
{
    if (state == WQAppsSupportJournalActive) {
        if (error) *error = @"An interrupted restore is still active. Recover or discard it before starting another restore";
        return NO;
    }
    if (state == WQAppsSupportJournalUnknown) {
        if (error) *error = @"The existing restore recovery journal has an unknown state";
        return NO;
    }
    return YES;
}

// What launch recovery does with an Active journal before trying a rollback.
// A journal that can never be recovered must not stay: while it exists every
// restore of every app is refused.
typedef NS_ENUM(NSInteger, WQAppsSupportJournalFate) {
    WQAppsSupportJournalRecover = 0,        // roll back from the safety backup
    WQAppsSupportJournalSetAside,           // fields unusable: rename it, keep the file
    WQAppsSupportJournalCloseNoContainer,   // the app was removed or reinstalled
    WQAppsSupportJournalCloseNoSafety,      // the safety backup was deleted
};

static inline WQAppsSupportJournalFate WQAppsSupportJournalFateFor(BOOL fieldsValid, BOOL containerGone, BOOL safetyMissing)
{
    if (!fieldsValid) return WQAppsSupportJournalSetAside;
    if (containerGone) return WQAppsSupportJournalCloseNoContainer;
    if (safetyMissing) return WQAppsSupportJournalCloseNoSafety;
    return WQAppsSupportJournalRecover;
}

// Whether restoring a backup empties a part the backup doesn't hold. BAIJ STORE'
// own backups record every part the app had, so a missing part means "the app
// had none". An imported ZIP or .adbk only says "not included".
static inline BOOL WQAppsSupportRestorePurgesMissingPart(NSString *reason)
{
    return ![reason isKindOfClass:NSString.class] || ![reason isEqualToString:@"Imported"];
}

#pragma mark - Import as Backup

// Apps Manager backups (.adbk, a ZIP; issue #19): Binfo.plist (id,
// displayName, date) next to the app's data folder, which is named after the
// bundle ID, plus ___groups___ (its App Group folders), __private_info
// (keychain items, encrypted by Apps Manager) and __pasteboards__.
static NSString *const kWQADBKInfo = @"Binfo.plist";
static NSString *const kWQADBKGroups = @"___groups___";
static NSString *const kWQADBKKeychain = @"__private_info";

static inline BOOL WQAppsSupportIsRegularFile(NSString *path)
{
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode);
}

static inline BOOL WQAppsSupportIsDirectory(NSString *path)
{
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode);
}

// The `id` in dir's Binfo.plist: a bundle ID, the invalid value as text in
// *invalid, or nil when dir holds no Apps Manager backup.
static inline NSString *WQAppsSupportADBKBundle(NSString *dir, NSString **invalid)
{
    if (invalid) *invalid = nil;
    NSString *info = [dir stringByAppendingPathComponent:kWQADBKInfo];
    if (!WQAppsSupportIsRegularFile(info)) return nil;
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:info];
    id value = [plist isKindOfClass:NSDictionary.class] ? plist[@"id"] : nil;
    if (!value) return nil;
    if (WQAppsSupportBundleIDValid(value)) return value;
    if (invalid) *invalid = [value isKindOfClass:NSString.class] ? value : [value description];
    return nil;
}

// The folder holding the Apps Manager backup that `root` came from (root's
// parent, inside the picked `top`), or nil for any other import.
static inline NSString *WQAppsSupportADBKDir(NSString *top, NSString *root)
{
    if (![root hasPrefix:[top stringByAppendingString:@"/"]]) return nil;
    NSString *parent = root.stringByDeletingLastPathComponent;
    return WQAppsSupportIsRegularFile([parent stringByAppendingPathComponent:kWQADBKInfo]) ? parent : nil;
}

// The App Group folders an Apps Manager backup holds; an import leaves them
// out (a BAIJ STORE backup is the app's own data folder).
static inline NSArray<NSString *> *WQAppsSupportADBKGroups(NSString *adbkDir)
{
    NSMutableArray *groups = [NSMutableArray new];
    NSString *dir = [adbkDir stringByAppendingPathComponent:kWQADBKGroups];
    for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        if (![name hasPrefix:@"."] && WQAppsSupportIsDirectory([dir stringByAppendingPathComponent:name])) [groups addObject:name];
    }
    return groups;
}

// Whether an Apps Manager backup holds keychain items (encrypted, so they
// can't be imported).
static inline BOOL WQAppsSupportADBKHasKeychain(NSString *adbkDir)
{
    return WQAppsSupportIsRegularFile([adbkDir stringByAppendingPathComponent:kWQADBKKeychain]);
}

// A BAIJ STORE App Group backup: a Group folder next to a backup checklist.
static inline BOOL WQAppsSupportIsGroupBackupDir(NSString *dir)
{
    struct stat part, list;
    return lstat([dir stringByAppendingPathComponent:kWQGroupBackupPart].fileSystemRepresentation, &part) == 0 && S_ISDIR(part.st_mode) &&
           lstat([dir stringByAppendingPathComponent:@".wqbackup.plist"].fileSystemRepresentation, &list) == 0 && S_ISREG(list.st_mode);
}

// The folder inside an import that holds Documents and/or Library: the
// picked folder itself, or the shallowest one below it (a shared backup ZIP
// or another tool's export usually wraps them in a folder). Several at the
// same depth are ambiguous. In an Apps Manager backup it is the folder its
// Binfo.plist names, never one of its App Group folders.
static inline NSString *WQAppsSupportImportRoot(NSString *dir, NSString **error)
{
    NSString *adbkBundle = WQAppsSupportADBKBundle(dir, NULL);
    if (adbkBundle) {
        NSString *data = [dir stringByAppendingPathComponent:adbkBundle];
        if (WQAppsSupportIsDirectory([data stringByAppendingPathComponent:@"Documents"]) ||
            WQAppsSupportIsDirectory([data stringByAppendingPathComponent:@"Library"])) return data;
        if (error) *error = WQLocalizedFormat(@"This Apps Manager backup has no Documents or Library folder for %@.", adbkBundle);
        return nil;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *level = @[dir];
    BOOL groupBackup = NO;
    for (int depth = 0; depth <= 3 && level.count; depth++) {
        NSMutableArray<NSString *> *found = [NSMutableArray new], *next = [NSMutableArray new];
        for (NSString *candidate in level) {
            // An App Group's files often include a Library folder: they are
            // the group's, never an app's data.
            if (WQAppsSupportIsGroupBackupDir(candidate)) { groupBackup = YES; continue; }
            BOOL has = NO;
            for (NSString *part in @[@"Documents", @"Library"]) {
                struct stat st;
                if (lstat([candidate stringByAppendingPathComponent:part].fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode))
                    has = YES;
            }
            if (has) { [found addObject:candidate]; continue; }
            for (NSString *name in [[fm contentsOfDirectoryAtPath:candidate error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
                if ([name hasPrefix:@"."] || [name isEqualToString:@"__MACOSX"]) continue;
                NSString *child = [candidate stringByAppendingPathComponent:name];
                struct stat st;
                if (lstat(child.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) [next addObject:child];
            }
        }
        if (found.count == 1) return found.firstObject;
        if (found.count > 1) {
            NSMutableArray *names = [NSMutableArray new];
            for (NSString *f in found) [names addObject:[f substringFromIndex:MIN(dir.length + 1, f.length)]];
            if (error) *error = WQLocalizedFormat(@"It holds data of several apps (%@). Pick one of these folders instead.",
                                                       [names componentsJoinedByString:@", "]);
            return nil;
        }
        level = next;
    }
    if (error) *error = groupBackup
        ? WQLocalized(@"This is a backup of an App Group, not of an app. Import it in the group instead: App Groups… → the group → Import as Backup…")
        : WQLocalized(@"No Documents or Library folder was found in it.");
    return nil;
}

// The App Group backup inside an import: the picked folder itself, or the
// shallowest one below it, that holds a Group folder next to a BAIJ STORE backup
// checklist. Only BAIJ STORE' own group backups are taken: a group folder has
// no fixed layout to recognize anything else by.
static inline NSString *WQAppsSupportGroupImportRoot(NSString *dir, NSString **error)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *level = @[dir];
    for (int depth = 0; depth <= 3 && level.count; depth++) {
        NSMutableArray<NSString *> *found = [NSMutableArray new], *next = [NSMutableArray new];
        for (NSString *candidate in level) {
            if (WQAppsSupportIsGroupBackupDir(candidate)) { [found addObject:candidate]; continue; }
            for (NSString *name in [[fm contentsOfDirectoryAtPath:candidate error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
                if ([name hasPrefix:@"."] || [name isEqualToString:@"__MACOSX"]) continue;
                NSString *child = [candidate stringByAppendingPathComponent:name];
                struct stat st;
                if (lstat(child.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) [next addObject:child];
            }
        }
        if (found.count == 1) return found.firstObject;
        if (found.count > 1) {
            NSMutableArray *names = [NSMutableArray new];
            for (NSString *f in found) [names addObject:[f substringFromIndex:MIN(dir.length + 1, f.length)]];
            if (error) *error = WQLocalizedFormat(@"It holds several App Group backups (%@). Pick one of these folders instead.",
                                                       [names componentsJoinedByString:@", "]);
            return nil;
        }
        level = next;
    }
    if (error) *error = WQLocalized(@"No App Group backup made by BAIJ STORE was found in it.");
    return nil;
}

// Every bundle ID the imported data says it belongs to: a BAIJ STORE backup's
// checklist and a container's metadata file (or its unpacked stand-in), in that order, without
// duplicates. A declaration that is present but not a valid bundle ID is
// returned in *invalid (as text) instead; callers refuse such data.
static inline NSArray<NSString *> *WQAppsSupportImportDeclaredBundles(NSString *root, NSString **invalid)
{
    if (invalid) *invalid = nil;
    NSMutableArray<NSString *> *ids = [NSMutableArray new];
    // A container metadata file unpacked from a ZIP carries the stand-in
    // name (see WQArchive.h); it declares the same as the original.
    NSArray *sources = @[@[@".wqbackup.plist", @"BundleID"],
                         @[kWQContainerMetadataName, @"MCMMetadataIdentifier"],
                         @[kWQContainerMetadataStandIn, @"MCMMetadataIdentifier"]];
    for (NSArray *source in sources) {
        NSString *file = [root stringByAppendingPathComponent:source[0]];
        struct stat st;
        if (lstat(file.fileSystemRepresentation, &st) != 0) continue;   // not declared
        NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:file];
        id value = [plist isKindOfClass:NSDictionary.class] ? plist[source[1]] : nil;
        if (!value) continue;   // a file without this key declares nothing
        if (!WQAppsSupportBundleIDValid(value)) {
            if (invalid && !*invalid) *invalid = [value isKindOfClass:NSString.class] ? value : [value description];
            continue;
        }
        if (![ids containsObject:value]) [ids addObject:value];
    }
    return ids;
}

// As WQAppsSupportImportDeclaredBundles, plus the `id` of the Apps Manager
// backup (Binfo.plist) that `root` came from inside the picked `top`.
static inline NSArray<NSString *> *WQAppsSupportImportDeclaredBundlesIn(NSString *top, NSString *root, NSString **invalid)
{
    NSMutableArray<NSString *> *ids = [WQAppsSupportImportDeclaredBundles(root, invalid) mutableCopy];
    NSString *adbkDir = WQAppsSupportADBKDir(top, root);
    if (!adbkDir) return ids;
    NSString *adbkInvalid = nil;
    NSString *adbk = WQAppsSupportADBKBundle(adbkDir, &adbkInvalid);
    if (adbkInvalid && invalid && !*invalid) *invalid = adbkInvalid;
    if (adbk && ![ids containsObject:adbk]) [ids addObject:adbk];
    return ids;
}

// The first declared bundle ID, if any (see WQAppsSupportImportDeclaredBundles).
static inline NSString *WQAppsSupportImportDeclaredBundle(NSString *root)
{
    return WQAppsSupportImportDeclaredBundles(root, NULL).firstObject;
}

// Items next to Documents/Library that an import leaves out.
static inline NSArray<NSString *> *WQAppsSupportImportIgnored(NSString *root)
{
    NSMutableArray *ignored = [NSMutableArray new];
    for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        if ([@[@"Documents", @"Library", @".wqbackup.plist", kWQContainerMetadataName, kWQContainerMetadataStandIn, @".DS_Store"] containsObject:name]) continue;
        [ignored addObject:name];
    }
    return ignored;
}

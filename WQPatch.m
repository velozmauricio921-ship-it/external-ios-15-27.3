//
//  WQPatch.m
//  WQ Files patch catalogue, Apply/Restore and DM/3105 import.
//

#import "WQPatch.h"
#import "WQPatchCrypto.h"
#import "WQAccess.h"
#import "WQUI.h"
#import "WQLaunchServices.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>
#include <sys/stat.h>

#pragma mark - Storage and patch metadata

static NSString *wq_patch_root(void)
{
    NSString *library = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    NSString *root = [library stringByAppendingPathComponent:@"Application Support/Patches"];
    [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    return root;
}

void wq_prepare_patch_storage(void) { (void)wq_patch_root(); }

static BOOL wq_patch_relative_ok(id value)
{
    if (![value isKindOfClass:NSString.class]) return NO;
    NSString *rel = value;
    if (!rel.length || [rel hasPrefix:@"/"]) return NO;
    for (NSString *part in [rel componentsSeparatedByString:@"/"]) {
        if (!part.length || [part isEqualToString:@"."] || [part isEqualToString:@".."]) return NO;
    }
    return YES;
}

static NSDictionary *wq_patch_read(NSString *folder, NSString **errorText)
{
    NSData *jsonData = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"patch.json"]];
    id object = jsonData ? [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil] : nil;
    NSDictionary *dict = [object isKindOfClass:NSDictionary.class] ? object : nil;
    NSString *bundleID = [dict[@"bundleID"] isKindOfClass:NSString.class] ? dict[@"bundleID"] : nil;
    NSArray *files = [dict[@"files"] isKindOfClass:NSArray.class] ? dict[@"files"] : nil;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_"];
    if (!dict) { if (errorText) *errorText = @"patch.json is missing or invalid."; return nil; }
    if (!bundleID.length || [bundleID rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound || ![bundleID containsString:@"."]) {
        if (errorText) *errorText = @"patch.json needs a valid bundleID.";
        return nil;
    }
    if (!files.count) { if (errorText) *errorText = @"patch.json needs a files list."; return nil; }

    NSMutableArray *clean = [NSMutableArray new];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (id entry in files) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *source = entry[@"source"];
        NSString *target = entry[@"target"];
        if (!wq_patch_relative_ok(source) || !wq_patch_relative_ok(target)) {
            if (errorText) *errorText = @"Every patch entry needs safe relative source and target paths.";
            return nil;
        }
        if (!([target hasPrefix:@"Documents/"] || [target hasPrefix:@"Library/"] || [target hasPrefix:@"tmp/"])) {
            if (errorText) *errorText = @"Target paths must start with Documents/, Library/ or tmp/.";
            return nil;
        }
        NSString *sourcePath = [folder stringByAppendingPathComponent:source];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:sourcePath isDirectory:&isDir] || isDir) {
            if (errorText) *errorText = [NSString stringWithFormat:@"Missing patch file: %@", source];
            return nil;
        }
        [clean addObject:@{ @"source": source, @"target": target }];
    }
    if (!clean.count) { if (errorText) *errorText = @"The patch contains no usable files."; return nil; }

    NSString *name = [dict[@"name"] isKindOfClass:NSString.class] && [dict[@"name"] length] ? dict[@"name"] : folder.lastPathComponent;
    NSMutableDictionary *patch = [@{ @"folder": folder, @"name": name, @"bundleID": bundleID, @"files": clean } mutableCopy];
    return patch;
}

static NSMutableDictionary *wq_patch_state(NSString *folder)
{
    NSData *data = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"state.json"]];
    id object = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    NSMutableDictionary *state = [object isKindOfClass:NSMutableDictionary.class] ? object : [NSMutableDictionary new];
    if (![state[@"entries"] isKindOfClass:NSMutableDictionary.class]) state[@"entries"] = [NSMutableDictionary new];
    return state;
}

static void wq_patch_save_state(NSString *folder, NSDictionary *state)
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:state options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:[folder stringByAppendingPathComponent:@"state.json"] atomically:YES];
}

static NSString *wq_patch_find_container(NSString *bundleID)
{
    NSArray<NSString *> *roots = @[
        @"/private/var/mobile/Containers/Data/Application",
        @"/var/mobile/Containers/Data/Application"
    ];
    for (NSString *root in roots) {
        NSArray<NSString *> *containers = wq_enumerate(root, 0, nil, nil);
        for (NSString *container in containers ?: @[]) {
            NSString *label = wq_container_label(container) ?: wq_bundle_id_for_container(container);
            if ([label isEqualToString:bundleID]) {
                (void)wq_grant(container);
                return container;
            }
        }
    }
    return nil;
}

static BOOL wq_patch_make_parents(NSString *container, NSString *destination, NSString **errorText)
{
    NSString *parent = destination.stringByDeletingLastPathComponent;
    while ([parent hasPrefix:container] && parent.length > container.length) {
        if ([NSFileManager.defaultManager fileExistsAtPath:parent]) break;
        NSString *error = nil;
        if (!wq_create_dir(parent, &error)) {
            if (errorText) *errorText = error ?: @"Could not create the destination folder.";
            return NO;
        }
        parent = parent.stringByDeletingLastPathComponent;
    }
    return YES;
}

static NSString *wq_patch_apply(NSDictionary *patch)
{
    NSString *bundleID = patch[@"bundleID"];
    NSString *folder = patch[@"folder"];
    NSString *container = wq_patch_find_container(bundleID);
    if (!container) return [NSString stringWithFormat:@"%@ is not installed or its data container could not be found.", bundleID];

    NSMutableDictionary *state = wq_patch_state(folder);
    NSMutableDictionary *entries = state[@"entries"];
    NSString *originals = [folder stringByAppendingPathComponent:@".originals"];
    NSFileManager *fm = NSFileManager.defaultManager;

    NSArray *files = patch[@"files"];
    for (NSUInteger i = 0; i < files.count; i++) {
        NSDictionary *entry = files[i];
        NSString *target = entry[@"target"];
        NSString *source = [folder stringByAppendingPathComponent:entry[@"source"]];
        NSString *destination = [container stringByAppendingPathComponent:target];
        struct stat st;
        BOOL existed = wq_stat(destination, &st);

        if (!entries[target]) {
            if (existed) {
                [fm createDirectoryAtPath:originals withIntermediateDirectories:YES attributes:nil error:nil];
                NSString *saved = [originals stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu", (unsigned long)i]];
                NSString *copyError = nil;
                [fm removeItemAtPath:saved error:nil];
                if (!wq_copy_to_local(destination, saved, &copyError))
                    return copyError ?: @"Could not save the original file.";
            }
            entries[target] = @{ @"existed": @(existed), @"index": @(i) };
            wq_patch_save_state(folder, state);
        }

        NSString *error = nil;
        if (existed) {
            if (!wq_write_from_file_with_backup(destination, source, NULL, &error))
                return error ?: [NSString stringWithFormat:@"Could not replace %@.", target];
        } else {
            if (!wq_patch_make_parents(container, destination, &error)) return error;
            if (!wq_create_file_from(destination, source, &error))
                return error ?: [NSString stringWithFormat:@"Could not create %@.", target];
        }
    }

    state[@"applied"] = @YES;
    wq_patch_save_state(folder, state);
    return nil;
}

static NSString *wq_patch_restore(NSDictionary *patch)
{
    NSString *bundleID = patch[@"bundleID"];
    NSString *folder = patch[@"folder"];
    NSString *container = wq_patch_find_container(bundleID);
    if (!container) return [NSString stringWithFormat:@"%@ is not installed or its data container could not be found.", bundleID];

    NSMutableDictionary *state = wq_patch_state(folder);
    NSDictionary *entries = state[@"entries"];
    NSString *originals = [folder stringByAppendingPathComponent:@".originals"];

    for (NSString *target in entries) {
        NSDictionary *entry = entries[target];
        NSString *destination = [container stringByAppendingPathComponent:target];
        struct stat st;
        BOOL present = wq_stat(destination, &st);
        NSString *error = nil;

        if ([entry[@"existed"] boolValue]) {
            NSString *saved = [originals stringByAppendingPathComponent:[NSString stringWithFormat:@"%@", entry[@"index"]]];
            if (![NSFileManager.defaultManager fileExistsAtPath:saved])
                return [NSString stringWithFormat:@"The saved original for %@ is missing.", target];
            if (present) {
                if (!wq_write_from_file_with_backup(destination, saved, NULL, &error))
                    return error ?: [NSString stringWithFormat:@"Could not restore %@.", target];
            } else {
                if (!wq_patch_make_parents(container, destination, &error)) return error;
                if (!wq_create_file_from(destination, saved, &error))
                    return error ?: [NSString stringWithFormat:@"Could not restore %@.", target];
            }
        } else if (present) {
            if (!wq_delete(destination, &error))
                return error ?: [NSString stringWithFormat:@"Could not remove %@.", target];
        }
    }

    [NSFileManager.defaultManager removeItemAtPath:[folder stringByAppendingPathComponent:@"state.json"] error:nil];
    [NSFileManager.defaultManager removeItemAtPath:originals error:nil];
    return nil;
}

#pragma mark - 3105 AES-GCM reader

typedef struct { uint64_t h0, h1; } wq_patch_ghash_t;

static NSData *wq_patch_data_slice(NSData *data, NSUInteger from, NSUInteger length)
{
    if (from > data.length || length > data.length - from) return nil;
    return [data subdataWithRange:NSMakeRange(from, length)];
}

static BOOL wq_patch_aes_ecb(NSData *key, NSData *input, NSData **output)
{
    if (key.length != 16 && key.length != 24 && key.length != 32) return NO;
    if (input.length == 0 || input.length % 16 != 0) return NO;
    NSMutableData *result = [NSMutableData dataWithLength:input.length];
    size_t moved = 0;
    CCCryptorStatus status = CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionECBMode,
        key.bytes, key.length, NULL, input.bytes, input.length, result.mutableBytes, result.length, &moved);
    if (status != kCCSuccess || moved != input.length) return NO;
    if (output) *output = result;
    return YES;
}

static uint64_t wq_patch_rotl64(uint64_t value, unsigned shift) { return (value << shift) | (value >> (64 - shift)); }

static void wq_patch_gmul(uint64_t *z, uint64_t x, uint64_t y)
{
    uint64_t zh = 0, zl = 0;
    for (int i = 0; i < 64; i++) {
        if (y & (UINT64_C(1) << i)) { zh ^= x >> (64 - i); zl ^= wq_patch_rotl64(x, i); }
    }
    *z = zl;
}

static void wq_patch_gcm_tag(NSData *key, NSData *nonce, NSData *aad, NSData *ciphertext, uint8_t tag[16])
{
    NSData *zero = [NSMutableData dataWithLength:16];
    NSData *hData = nil;
    wq_patch_aes_ecb(key, zero, &hData);
    const uint8_t *h = hData.bytes;
    uint64_t hm = 0;
    for (int i = 0; i < 8; i++) hm = (hm << 8) | h[i];

    uint8_t y[16] = {0};
    NSData *blocks = [NSMutableData data];
    NSMutableData *aadAndCipher = [NSMutableData new];
    [aadAndCipher appendData:aad ?: [NSData data]];
    [aadAndCipher appendData:ciphertext ?: [NSData data]];
    NSUInteger aadLen = aad.length;
    NSUInteger ctLen = ciphertext.length;

    // GHASH over zero-padded AAD and ciphertext.
    NSUInteger total = aadAndCipher.length;
    NSUInteger padded = ((total + 15) / 16) * 16;
    NSMutableData *gInput = [NSMutableData dataWithLength:padded];
    memcpy(gInput.mutableBytes, aadAndCipher.bytes, total);

    uint64_t hx = 0, hy = 0;
    for (int i = 0; i < 8; i++) { hx = (hx << 8) | h[i]; hy = (hy << 8) | h[8+i]; }
    for (NSUInteger off = 0; off < padded; off += 16) {
        for (int i = 0; i < 16; i++) y[i] ^= ((uint8_t *)gInput.mutableBytes)[off+i];
        uint64_t y0 = 0, y1 = 0;
        for (int i = 0; i < 8; i++) { y0 = (y0 << 8) | y[i]; y1 = (y1 << 8) | y[8+i]; }
        wq_patch_gmul(&y0, hx, y0);
        wq_patch_gmul(&y1, hy, y1);
        for (int i = 0; i < 8; i++) { y[i] = (uint8_t)(y0 >> (56-8*i)); y[8+i] = (uint8_t)(y1 >> (56-8*i)); }
    }

    uint8_t lengths[16] = {0};
    uint64_t ab = (uint64_t)aadLen * 8;
    uint64_t cb = (uint64_t)ctLen * 8;
    for (int i = 0; i < 8; i++) { lengths[i] = (uint8_t)(ab >> (56-8*i)); lengths[8+i] = (uint8_t)(cb >> (56-8*i)); }
    for (int i = 0; i < 16; i++) y[i] ^= lengths[i];
    uint64_t y0 = 0, y1 = 0;
    for (int i = 0; i < 8; i++) { y0 = (y0 << 8) | y[i]; y1 = (y1 << 8) | y[8+i]; }
    wq_patch_gmul(&y0, hx, y0);
    wq_patch_gmul(&y1, hy, y1);
    for (int i = 0; i < 8; i++) { y[i] = (uint8_t)(y0 >> (56-8*i)); y[8+i] = (uint8_t)(y1 >> (56-8*i)); }

    uint8_t j0[16] = {0};
    memcpy(j0, nonce.bytes, 12); j0[15] = 1;
    NSData *jData = [NSData dataWithBytes:j0 length:16];
    NSData *ej0 = nil;
    wq_patch_aes_ecb(key, jData, &ej0);
    for (int i = 0; i < 16; i++) tag[i] = y[i] ^ ((uint8_t *)ej0.bytes)[i];
}

static NSData *wq_patch_gcm_open(NSData *wire, NSData *key, NSData *aad)
{
    if (key.length != 32 || wire.length < 28) return nil;
    NSData *nonce = wq_patch_data_slice(wire, 0, 12);
    NSData *ciphertext = wq_patch_data_slice(wire, 12, wire.length - 28);
    NSData *tag = wq_patch_data_slice(wire, wire.length - 16, 16);
    uint8_t expected[16];
    wq_patch_gcm_tag(key, nonce, aad, ciphertext, expected);
    uint8_t diff = 0;
    for (int i = 0; i < 16; i++) diff |= expected[i] ^ ((uint8_t *)tag.bytes)[i];
    if (diff) return nil;

    NSMutableData *plain = [NSMutableData dataWithLength:ciphertext.length];
    uint32_t counter = 2;
    for (NSUInteger done = 0; done < ciphertext.length; ) {
        NSUInteger blocks = MIN(4096U, (ciphertext.length - done + 15) / 16);
        NSMutableData *counters = [NSMutableData dataWithLength:blocks * 16];
        for (NSUInteger b = 0; b < blocks; b++) {
            uint8_t *p = (uint8_t *)counters.mutableBytes + b * 16;
            memcpy(p, nonce.bytes, 12);
            uint32_t c = counter++;
            p[12] = (uint8_t)(c >> 24); p[13] = (uint8_t)(c >> 16); p[14] = (uint8_t)(c >> 8); p[15] = (uint8_t)c;
        }
        NSData *stream = nil;
        if (!wq_patch_aes_ecb(key, counters, &stream)) return nil;
        NSUInteger n = MIN(ciphertext.length - done, blocks * 16);
        for (NSUInteger i = 0; i < n; i++) {
            ((uint8_t *)plain.mutableBytes)[done+i] = ((uint8_t *)ciphertext.bytes)[done+i] ^ ((uint8_t *)stream.bytes)[i];
        }
        done += n;
    }
    return plain;
}

#pragma mark - 3105 decoder and installer

static NSDictionary *wq_patch_3105_decode(NSData *file, NSString *password, NSString **errorText, BOOL *needsPassword)
{
    static const uint8_t magic[10] = {'3','1','0','5','P','A','T','C','H',0};
    if (file.length < 11 || memcmp(file.bytes, magic, 10) != 0) {
        if (errorText) *errorText = @"This is not a 3105 package.";
        return nil;
    }

    NSData *envData = wq_patch_data_slice(file, 10, file.length - 10);
    NSError *error = nil;
    id envelopeObject = [NSPropertyListSerialization propertyListWithData:envData options:NSPropertyListImmutable format:nil error:&error];
    NSDictionary *envelope = [envelopeObject isKindOfClass:NSDictionary.class] ? envelopeObject : nil;
    NSInteger schema = [envelope[@"schemaVersion"] integerValue];
    NSString *packageID = envelope[@"packageID"];
    NSData *sealed = envelope[@"encryptedPayload"];
    NSData *fingerprint = envelope[@"keyFingerprint"];
    BOOL protected = [envelope[@"isPasswordProtected"] boolValue];
    if (!envelope || schema < 1 || !packageID.length || sealed.length < 28) {
        if (errorText) *errorText = @"The 3105 envelope is damaged or unsupported.";
        return nil;
    }

    NSData *contentKey = nil;
    if (!protected) {
        contentKey = envelope[@"publicContentKey"];
    } else {
        if (!password.length) {
            if (needsPassword) *needsPassword = YES;
            if (errorText) *errorText = @"This package requires a password.";
            return nil;
        }
        NSData *salt = envelope[@"kdfSalt"];
        NSData *wrapped = envelope[@"wrappedContentKey"];
        NSInteger iterations = [envelope[@"kdfIterations"] integerValue];
        if (salt.length < 8 || wrapped.length != 60 || iterations < 1000 || iterations > 10000000) {
            if (errorText) *errorText = @"Invalid password parameters in the 3105 package.";
            return nil;
        }
        NSData *passwordData = [password dataUsingEncoding:NSUTF8StringEncoding];
        uint8_t derived[32];
        if (CCKeyDerivationPBKDF(kCCPBKDF2, passwordData.bytes, passwordData.length, salt.bytes, salt.length,
                                 kCCPRFHmacAlgSHA256, (unsigned)iterations, derived, 32) != kCCSuccess) {
            if (errorText) *errorText = @"Could not derive the password key.";
            return nil;
        }
        NSInteger keyVersion = envelope[@"keyAADVersion"] ? [envelope[@"keyAADVersion"] integerValue] : schema;
        NSData *aad = [[NSString stringWithFormat:@"3105PATCH/v%ld/key/%@", (long)keyVersion, packageID] dataUsingEncoding:NSUTF8StringEncoding];
        NSData *wrappedKey = wq_patch_data_slice(wrapped, 0, wrapped.length);
        contentKey = wq_dm_gcm_open(wrappedKey, [NSData dataWithBytes:derived length:32], aad);
        if (!contentKey) {
            if (needsPassword) *needsPassword = YES;
            if (errorText) *errorText = @"Incorrect password.";
            return nil;
        }
    }

    if (contentKey.length != 32) { if (errorText) *errorText = @"Invalid content key."; return nil; }
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(contentKey.bytes, (CC_LONG)contentKey.length, digest);
    if (fingerprint.length == 32 && memcmp(digest, fingerprint.bytes, 32) != 0) {
        if (errorText) *errorText = protected ? @"Incorrect password or damaged package." : @"The 3105 package failed key verification.";
        return nil;
    }

    NSData *payloadAAD = [[NSString stringWithFormat:@"3105PATCH/v%ld/payload/%@", (long)schema, packageID] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *payload = wq_dm_gcm_open(sealed, contentKey, payloadAAD);
    if (!payload) { if (errorText) *errorText = @"The 3105 payload could not be authenticated."; return nil; }

    id payloadObject = [NSPropertyListSerialization propertyListWithData:payload options:NSPropertyListImmutable format:nil error:&error];
    NSDictionary *payloadDict = [payloadObject isKindOfClass:NSDictionary.class] ? payloadObject : nil;
    NSDictionary *project = [payloadDict[@"project"] isKindOfClass:NSDictionary.class] ? payloadDict[@"project"] : nil;
    NSArray *rules = [project[@"rules"] isKindOfClass:NSArray.class] ? project[@"rules"] : nil;
    if (!rules) { if (errorText) *errorText = @"The 3105 payload has no rules."; return nil; }

    NSMutableArray *clean = [NSMutableArray new];
    NSUInteger skipped = 0;
    for (id item in rules) {
        NSDictionary *rule = [item isKindOfClass:NSDictionary.class] ? item : nil;
        NSString *bundle = rule[@"bundleID"];
        NSString *relative = rule[@"relativePath"];
        NSData *data = rule[@"replacementData"];
        NSString *operation = rule[@"operation"] ?: @"replace";
        NSString *kind = rule[@"containerKind"] ?: @"app";
        BOOL appContainer = [kind isEqualToString:@"app"] || [kind isEqualToString:@"application"];
        if (!bundle.length || !relative.length || !data || !appContainer || ![operation isEqualToString:@"replace"] ||
            !wq_patch_relative_ok(relative) || !([relative hasPrefix:@"Documents/"] || [relative hasPrefix:@"Library/"] || [relative hasPrefix:@"tmp/"])) {
            skipped++;
            continue;
        }
        NSString *filename = [rule[@"replacementFilename"] isKindOfClass:NSString.class] ? rule[@"replacementFilename"] : relative.lastPathComponent;
        [clean addObject:@{ @"bundleID": bundle, @"relativePath": relative, @"filename": filename ?: @"file", @"data": data }];
    }

    if (!clean.count) { if (errorText) *errorText = @"The 3105 package has no supported replacement rules."; return nil; }
    NSString *name = [project[@"name"] isKindOfClass:NSString.class] && [project[@"name"] length] ? project[@"name"] : @"3105 Patch";
    return @{ @"name": name, @"rules": clean, @"skipped": @(skipped) };
}

static NSArray<NSString *> *wq_patch_3105_install(NSDictionary *package, NSString **errorText)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableDictionary *byBundle = [NSMutableDictionary new];
    NSMutableArray *order = [NSMutableArray new];
    for (NSDictionary *rule in package[@"rules"]) {
        NSString *bundle = rule[@"bundleID"];
        if (!byBundle[bundle]) { byBundle[bundle] = [NSMutableArray new]; [order addObject:bundle]; }
        [byBundle[bundle] addObject:rule];
    }

    NSMutableArray *created = [NSMutableArray new];
    for (NSString *bundle in order) {
        NSString *base = order.count > 1 ? [NSString stringWithFormat:@"%@ - %@", package[@"name"], bundle] : package[@"name"];
        base = [[base componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\:"]] componentsJoinedByString:@"-"];
        NSString *folder = [wq_patch_root() stringByAppendingPathComponent:base.length ? base : @"3105 Patch"];
        NSUInteger suffix = 2;
        while ([fm fileExistsAtPath:folder]) folder = [[wq_patch_root() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu", base, (unsigned long)suffix++]] copy];
        if (![fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil]) {
            if (errorText) *errorText = @"Could not create the patch folder.";
            return nil;
        }

        NSMutableArray *files = [NSMutableArray new];
        NSArray *rules = byBundle[bundle];
        for (NSUInteger i = 0; i < rules.count; i++) {
            NSString *leaf = [rules[i][@"filename"] lastPathComponent];
            if (!leaf.length) leaf = @"file";
            NSString *source = [NSString stringWithFormat:@"%lu_%@", (unsigned long)i, leaf];
            if (![rules[i][@"data"] writeToFile:[folder stringByAppendingPathComponent:source] atomically:YES]) {
                [fm removeItemAtPath:folder error:nil];
                if (errorText) *errorText = @"Could not write a patch file.";
                return nil;
            }
            [files addObject:@{ @"source": source, @"target": rules[i][@"relativePath"] }];
        }

        NSDictionary *metadata = @{ @"name": base, @"bundleID": bundle, @"files": files };
        NSData *json = [NSJSONSerialization dataWithJSONObject:metadata options:NSJSONWritingPrettyPrinted error:nil];
        if (!json || ![json writeToFile:[folder stringByAppendingPathComponent:@"patch.json"] atomically:YES]) {
            [fm removeItemAtPath:folder error:nil];
            if (errorText) *errorText = @"Could not write patch.json.";
            return nil;
        }
        [created addObject:[NSString stringWithFormat:@"%@ (%@)", base, bundle]];
    }
    return created;
}

#pragma mark - Preloaded packages

static void wq_patch_install_preloaded_packages(void)
{
    NSURL *root = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Preloaded" isDirectory:YES];
    BOOL isDirectory = NO;
    if (!root || ![NSFileManager.defaultManager fileExistsAtPath:root.path isDirectory:&isDirectory] || !isDirectory) return;

    NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager enumeratorAtURL:root
        includingPropertiesForKeys:nil
        options:NSDirectoryEnumerationSkipsHiddenFiles
        errorHandler:^BOOL(NSURL *url, NSError *error) { return YES; }];

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableSet<NSString *> *installed = [NSMutableSet setWithArray:[defaults stringArrayForKey:@"WQInstalledPreloadedPatches"] ?: @[]];

    for (NSURL *url in enumerator) {
        NSString *extension = url.pathExtension.lowercaseString;
        if (![extension isEqualToString:@"dm"] && ![extension isEqualToString:@"3105"]) continue;

        NSData *data = [NSData dataWithContentsOfURL:url];
        if (!data) continue;

        uint8_t digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
        NSString *fingerprint = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
        NSMutableString *hex = [NSMutableString new];
        for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
        fingerprint = [hex copy];
        if ([installed containsObject:fingerprint]) continue;

        if ([extension isEqualToString:@"dm"]) {
            NSString *folder = nil;
            BOOL needsPassword = NO;
            NSString *error = wq_dm_read(data, nil, &folder, &needsPassword);
            if (error || needsPassword || !folder) continue;

            NSString *validationError = nil;
            NSDictionary *patch = wq_patch_read(folder, &validationError);
            if (!patch) {
                [NSFileManager.defaultManager removeItemAtPath:folder.stringByDeletingLastPathComponent error:nil];
                continue;
            }

            NSString *destination = [wq_patch_root() stringByAppendingPathComponent:folder.lastPathComponent];
            NSUInteger suffix = 2;
            while ([NSFileManager.defaultManager fileExistsAtPath:destination]) {
                destination = [wq_patch_root() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu", folder.lastPathComponent, (unsigned long)suffix++]];
            }
            if (![NSFileManager.defaultManager moveItemAtPath:folder toPath:destination error:nil]) continue;
        } else {
            NSString *decodeError = nil;
            BOOL needsPassword = NO;
            NSDictionary *package = wq_patch_3105_decode(data, nil, &decodeError, &needsPassword);
            if (!package || needsPassword) continue;
            NSString *installError = nil;
            NSArray *created = wq_patch_3105_install(package, &installError);
            if (!created.count) continue;
        }

        [installed addObject:fingerprint];
        [defaults setObject:installed.allObjects forKey:@"WQInstalledPreloadedPatches"];
    }
}

#pragma mark - Patch form

@interface WQPatchFormViewController : UITableViewController <UIDocumentPickerDelegate>
@end

@implementation WQPatchFormViewController {
    UITextField *_nameField;
    UITextField *_bundleField;
    UITextField *_targetField;
    NSURL *_pickedURL;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"Create Patch";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(save)];
}

- (void)cancel { [self dismissViewControllerAnimated:YES completion:nil]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 4; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    if (indexPath.row < 3) {
        UITextField *field = [[UITextField alloc] initWithFrame:CGRectMake(0, 0, 220, 34)];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        if (indexPath.row == 0) { cell.textLabel.text = @"Name"; field.placeholder = @"My patch"; _nameField = field; }
        if (indexPath.row == 1) { cell.textLabel.text = @"Bundle ID"; field.placeholder = @"com.example.app"; field.autocapitalizationType = UITextAutocapitalizationTypeNone; _bundleField = field; }
        if (indexPath.row == 2) { cell.textLabel.text = @"Target"; field.placeholder = @"Documents/path/file"; field.autocapitalizationType = UITextAutocapitalizationTypeNone; _targetField = field; }
        cell.accessoryView = field;
    } else {
        cell.textLabel.text = @"Replacement file";
        cell.detailTextLabel.text = _pickedURL.lastPathComponent ?: @"Choose file";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 3) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    _pickedURL = urls.firstObject;
    [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:3 inSection:0]] withRowAnimation:UITableViewRowAnimationAutomatic];
}

- (void)save
{
    NSString *name = [_nameField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *bundle = [_bundleField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *target = [_targetField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length) { wq_alert(self, @"Create Patch", @"Enter a name."); return; }
    if (!bundle.length || ![bundle containsString:@"."]) { wq_alert(self, @"Create Patch", @"Enter a valid bundle ID."); return; }
    if (!wq_patch_relative_ok(target) || !([target hasPrefix:@"Documents/"] || [target hasPrefix:@"Library/"] || [target hasPrefix:@"tmp/"])) { wq_alert(self, @"Create Patch", @"Target must start with Documents/, Library/ or tmp/.\n"); return; }
    if (!_pickedURL) { wq_alert(self, @"Create Patch", @"Choose a replacement file."); return; }

    NSString *safeName = [name stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    NSString *folder = [wq_patch_root() stringByAppendingPathComponent:safeName];
    NSUInteger suffix = 2;
    while ([NSFileManager.defaultManager fileExistsAtPath:folder]) {
        folder = [wq_patch_root() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu", safeName, (unsigned long)suffix++]];
    }

    NSURL *picked = _pickedURL;
    __weak typeof(self) weakSelf = self;
    dispatch_async(wq_io(), ^{
        NSError *error = nil;
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:&error];
        BOOL scoped = [picked startAccessingSecurityScopedResource];
        NSString *sourceName = picked.lastPathComponent ?: @"replacement";
        BOOL copied = [NSFileManager.defaultManager copyItemAtURL:picked toURL:[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:sourceName]] error:&error];
        if (scoped) [picked stopAccessingSecurityScopedResource];
        if (!copied) { dispatch_async(dispatch_get_main_queue(), ^{ wq_alert(weakSelf, @"Create Patch", error.localizedDescription ?: @"Could not copy the file."); }); return; }
        NSDictionary *metadata = @{ @"name": name, @"bundleID": bundle, @"files": @[@{ @"source": sourceName, @"target": target }] };
        NSData *json = [NSJSONSerialization dataWithJSONObject:metadata options:NSJSONWritingPrettyPrinted error:nil];
        BOOL saved = [json writeToFile:[folder stringByAppendingPathComponent:@"patch.json"] atomically:YES];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!saved) { wq_alert(weakSelf, @"Create Patch", @"Could not save patch.json."); return; }
            [weakSelf dismissViewControllerAnimated:YES completion:nil];
        });
    });
}

@end

#pragma mark - Patches view controller

typedef NS_ENUM(NSInteger, WQPatchPickerMode) { WQPatchPickerDM, WQPatchPicker3105 };

@interface WQPatchViewController () <UIDocumentPickerDelegate>
@end

@implementation WQPatchViewController {
    NSArray<NSDictionary *> *_patches;
    WQPatchPickerMode _pickerMode;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"Patches";
    __weak typeof(self) weakSelf = self;
    UIAction *dm = [UIAction actionWithTitle:@"Import DM" image:[UIImage systemImageNamed:@"arrow.down.doc.fill"] identifier:nil handler:^(UIAction *__unused a) { [weakSelf importDM]; }];
    UIAction *p3105 = [UIAction actionWithTitle:@"Import 3105" image:[UIImage systemImageNamed:@"square.and.arrow.down.on.square"] identifier:nil handler:^(UIAction *__unused a) { [weakSelf import3105]; }];
    UIAction *create = [UIAction actionWithTitle:@"Create Patch" image:[UIImage systemImageNamed:@"plus.app.fill"] identifier:nil handler:^(UIAction *__unused a) {
        WQPatchFormViewController *form = [WQPatchFormViewController new];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:form];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        [weakSelf presentViewController:nav animated:YES completion:nil];
    }];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"] menu:[UIMenu menuWithChildren:@[dm, p3105, create]]];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    __weak typeof(self) weakSelf = self;
    dispatch_async(wq_io(), ^{
        wq_patch_install_preloaded_packages();
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf reload]; });
    });
}

- (void)reload
{
    NSMutableArray *items = [NSMutableArray new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray *names = [[fm contentsOfDirectoryAtPath:wq_patch_root() error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    for (NSString *name in names ?: @[]) {
        if ([name hasPrefix:@"."]) continue;
        NSString *folder = [wq_patch_root() stringByAppendingPathComponent:name];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:folder isDirectory:&isDir] || !isDir) continue;
        NSString *error = nil;
        NSDictionary *patch = wq_patch_read(folder, &error);
        if (patch) {
            NSMutableDictionary *item = [patch mutableCopy];
            item[@"applied"] = @([wq_patch_state(folder)[@"applied"] boolValue]);
            [items addObject:item];
        } else {
            [items addObject:@{ @"folder": folder, @"name": name, @"error": error ?: @"Invalid patch." }];
        }
    }
    _patches = items;
    [self.tableView reloadData];
}

- (void)importDM
{
    _pickerMode = WQPatchPickerDM;
    UTType *type = [UTType typeWithFilenameExtension:@"dm"];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:type ? @[type] : @[UTTypeData] asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)import3105
{
    _pickerMode = WQPatchPicker3105;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (!url) return;
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:&error];
    if (!data) { wq_alert(self, @"Import Patch", error.localizedDescription ?: @"Could not read the selected file."); return; }

    if (_pickerMode == WQPatchPickerDM) {
        NSString *folder = nil;
        BOOL needsPassword = NO;
        NSString *cryptoError = wq_dm_read(data, nil, &folder, &needsPassword);
        if (cryptoError) {
            wq_alert(self, @"Invalid DM Patch", cryptoError);
            return;
        }
        NSString *validationError = nil;
        NSDictionary *patch = wq_patch_read(folder, &validationError);
        if (!patch) {
            [NSFileManager.defaultManager removeItemAtPath:folder.stringByDeletingLastPathComponent error:nil];
            wq_alert(self, @"Invalid DM Patch", validationError ?: @"The patch metadata is invalid.");
            return;
        }
        NSString *destination = [wq_patch_root() stringByAppendingPathComponent:folder.lastPathComponent];
        NSUInteger suffix = 2;
        while ([NSFileManager.defaultManager fileExistsAtPath:destination]) {
            destination = [wq_patch_root() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu", folder.lastPathComponent, (unsigned long)suffix++]];
        }
        if (![NSFileManager.defaultManager moveItemAtPath:folder toPath:destination error:&error]) {
            wq_alert(self, @"Import DM Patch", error.localizedDescription ?: @"Could not move the patch into the catalogue.");
            return;
        }
        [self reload];
        wq_alert(self, @"Patch Imported", patch[@"name"]);
    } else {
        NSString *decodeError = nil;
        BOOL needsPassword = NO;
        NSDictionary *package = wq_patch_3105_decode(data, nil, &decodeError, &needsPassword);
        if (!package) { wq_alert(self, @"Import 3105 Patch", decodeError ?: @"Could not read the package."); return; }
        NSString *installError = nil;
        NSArray *created = wq_patch_3105_install(package, &installError);
        if (!created) { wq_alert(self, @"Import 3105 Patch", installError ?: @"Could not install the patch."); return; }
        [self reload];
        wq_alert(self, @"3105 Patch Imported", [created componentsJoinedByString:@"\n"]);
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_patches.count; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSDictionary *patch = _patches[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = patch[@"name"];
    if (patch[@"error"]) {
        cell.detailTextLabel.text = patch[@"error"];
        cell.detailTextLabel.textColor = UIColor.systemRedColor;
    } else {
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu files · %@", (unsigned long)[patch[@"files"] count], patch[@"bundleID"]];
        UISwitch *toggle = [UISwitch new];
        toggle.tag = indexPath.row;
        toggle.on = [patch[@"applied"] boolValue];
        [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
    }
    return cell;
}

- (void)switchChanged:(UISwitch *)toggle
{
    if (toggle.tag < 0 || (NSUInteger)toggle.tag >= _patches.count) return;
    NSDictionary *patch = _patches[(NSUInteger)toggle.tag];
    if (patch[@"error"]) { toggle.on = !toggle.on; return; }
    BOOL applying = toggle.on;
    toggle.enabled = NO;
    dispatch_async(wq_io(), ^{
        NSString *error = applying ? wq_patch_apply(patch) : wq_patch_restore(patch);
        dispatch_async(dispatch_get_main_queue(), ^{
            toggle.enabled = YES;
            if (error) {
                toggle.on = !applying;
                wq_alert(self, applying ? @"Could Not Apply" : @"Could Not Restore", error);
            } else {
                [self reload];
            }
        });
    });
}

@end

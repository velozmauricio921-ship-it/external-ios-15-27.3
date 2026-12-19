//
//  WQPatch.m
//  BAIJ STORE patch catalogue, Apply/Restore and DM/3105 import.
//

#import "WQPatch.h"
#import "WQPatchCrypto.h"
#import "WQAccess.h"
#import "WQUI.h"
#import "WQLaunchServices.h"
#import "WQAuthGate.h"
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>
#include <sys/stat.h>

#pragma mark - Storage and patch metadata

static UIImage *wq_patch_animated_gif(NSURL *url)
{
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    size_t count = CGImageSourceGetCount(source);
    NSMutableArray<UIImage *> *frames = [NSMutableArray arrayWithCapacity:count];
    NSTimeInterval duration = 0;
    for (size_t index = 0; index < count; index++) {
        NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, index, NULL));
        NSDictionary *gif = properties[(NSString *)kCGImagePropertyGIFDictionary];
        NSNumber *delay = gif[(NSString *)kCGImagePropertyGIFUnclampedDelayTime] ?: gif[(NSString *)kCGImagePropertyGIFDelayTime];
        duration += MAX(0.02, delay.doubleValue);
        CGImageRef frame = CGImageSourceCreateImageAtIndex(source, index, NULL);
        if (!frame) continue;
        [frames addObject:[UIImage imageWithCGImage:frame scale:UIScreen.mainScreen.scale orientation:UIImageOrientationUp]];
        CGImageRelease(frame);
    }
    CFRelease(source);
    return frames.count > 1 ? [UIImage animatedImageWithImages:frames duration:duration] : nil;
}

static UIImage *wq_patch_card_background(NSString *cachePath)
{
    NSURL *url = cachePath.length && [NSFileManager.defaultManager fileExistsAtPath:cachePath]
        ? [NSURL fileURLWithPath:cachePath]
        : [NSBundle.mainBundle URLForResource:@"PatchCardBackground" withExtension:@"gif"];
    if (!url) return nil;
    UIImage *background = UIAccessibilityIsReduceMotionEnabled() ? nil : wq_patch_animated_gif(url);
    return background ?: [UIImage imageWithData:[NSData dataWithContentsOfURL:url]];
}

static NSString *wq_patch_root(void)
{
    NSString *library = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    NSString *root = [library stringByAppendingPathComponent:@"Application Support/Patches"];
    [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    return root;
}

static NSString *wq_patch_profile_gif_cache_path(NSString *directoryName)
{
    id configuredID = NSBundle.mainBundle.infoDictionary[@"WQAuthProfileID"];
    NSString *profileID = [configuredID isKindOfClass:NSString.class] ? configuredID : nil;
    if (!profileID.length) return nil;
    NSData *profileData = [profileID dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(profileData.bytes, (CC_LONG)profileData.length, digest);
    NSMutableString *key = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger index = 0; index < CC_SHA256_DIGEST_LENGTH; index++) [key appendFormat:@"%02x", digest[index]];
    NSString *cacheRoot = [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject
                            stringByAppendingPathComponent:directoryName] copy];
    [NSFileManager.defaultManager createDirectoryAtPath:cacheRoot withIntermediateDirectories:YES attributes:nil error:nil];
    return [cacheRoot stringByAppendingPathComponent:[key stringByAppendingPathExtension:@"gif"]];
}

static BOOL wq_patch_image_extension_valid(id extension)
{
    return [extension isEqual:@".png"] || [extension isEqual:@".jpg"] ||
           [extension isEqual:@".jpeg"] || [extension isEqual:@".webp"];
}

static NSString *wq_patch_server_image_cache_path(NSString *packageID, NSString *extension)
{
    if (!packageID.length || ![[NSUUID alloc] initWithUUIDString:packageID] || !wq_patch_image_extension_valid(extension)) return nil;
    id configuredID = NSBundle.mainBundle.infoDictionary[@"WQAuthProfileID"];
    NSString *profileID = [configuredID isKindOfClass:NSString.class] ? configuredID : nil;
    if (!profileID.length) return nil;
    NSData *profileData = [profileID dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(profileData.bytes, (CC_LONG)profileData.length, digest);
    NSMutableString *profileKey = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger index = 0; index < CC_SHA256_DIGEST_LENGTH; index++) [profileKey appendFormat:@"%02x", digest[index]];
    NSString *cacheRoot = [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject
                            stringByAppendingPathComponent:@"PatchImages"] stringByAppendingPathComponent:profileKey];
    [NSFileManager.defaultManager createDirectoryAtPath:cacheRoot withIntermediateDirectories:YES attributes:nil error:nil];
    return [cacheRoot stringByAppendingPathComponent:[packageID stringByAppendingString:extension]];
}

static NSString *wq_patch_banner_cache_path(void)
{
    return wq_patch_profile_gif_cache_path(@"PatchBanners");
}

static NSString *wq_patch_card_background_cache_path(void)
{
    return wq_patch_profile_gif_cache_path(@"PatchCardBackgrounds");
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

static NSString *wq_patch_subcategory(id value)
{
    if ([value isEqual:@"Holos"]) return @"Holos";
    if ([value isEqual:@"Texturas"] || [value isEqual:@"Visuals"]) return @"Texturas";
    return @"Aim";
}

static NSString *wq_patch_subcategory_for_name(id value, NSString *name)
{
    if ([value isKindOfClass:NSString.class] && [value length]) return wq_patch_subcategory(value);
    NSString *lower = name.lowercaseString ?: @"";
    if ([lower containsString:@"holo"]) return @"Holos";
    if ([lower containsString:@"textur"] || [lower containsString:@"texture"] || [lower containsString:@"visual"])
        return @"Texturas";
    return @"Aim";
}

static void wq_patch_store_subcategory_if_missing(NSString *folder, NSString *subcategory)
{
    NSString *path = [folder stringByAppendingPathComponent:@"patch.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    id object = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    if (![object isKindOfClass:NSDictionary.class] || [object[@"subcategory"] isKindOfClass:NSString.class]) return;
    NSMutableDictionary *metadata = [object mutableCopy];
    metadata[@"subcategory"] = wq_patch_subcategory(subcategory);
    NSData *updated = [NSJSONSerialization dataWithJSONObject:metadata options:NSJSONWritingPrettyPrinted error:nil];
    if (updated) [updated writeToFile:path atomically:YES];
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
    NSMutableDictionary *patch = [@{ @"folder": folder, @"name": name, @"bundleID": bundleID, @"files": clean,
                                    @"subcategory": wq_patch_subcategory_for_name(dict[@"subcategory"], name) } mutableCopy];
    if ([dict[@"serverPackageID"] isKindOfClass:NSString.class]) patch[@"serverPackageID"] = dict[@"serverPackageID"];
    if (wq_patch_image_extension_valid(dict[@"serverImageExtension"]))
        patch[@"serverImageExtension"] = dict[@"serverImageExtension"];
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

static void wq_patch_discard_write_backup(NSString *backupUnit, NSString *patchName)
{
    if (!backupUnit.length) return;
    NSString *error = nil;
    if (!wq_delete_backup(backupUnit, &error))
        wq_log(@"patch %@: could not remove temporary write backup %@: %@", patchName, backupUnit.lastPathComponent,
               error ?: @"unknown error");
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
            NSString *transactionBackup = nil;
            if (!wq_write_from_file_with_backup(destination, source, &transactionBackup, &error))
                return error ?: [NSString stringWithFormat:@"Could not replace %@.", target];
            wq_patch_discard_write_backup(transactionBackup, patch[@"name"]);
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
                NSString *transactionBackup = nil;
                if (!wq_write_from_file_with_backup(destination, saved, &transactionBackup, &error))
                    return error ?: [NSString stringWithFormat:@"Could not restore %@.", target];
                wq_patch_discard_write_backup(transactionBackup, patch[@"name"]);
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

static NSSet<NSString *> *wq_patch_reconcile_server_packages(NSArray<NSDictionary *> *serverPackages, NSSet<NSString *> *availableIDs)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSSet<NSString *> *tracked = [NSSet setWithArray:[defaults stringArrayForKey:@"WQServerImportedPackages"] ?: @[]];
    NSMutableSet<NSString *> *remaining = [NSMutableSet new];
    for (NSString *packageID in tracked) if ([availableIDs containsObject:packageID]) [remaining addObject:packageID];

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject
                      stringByAppendingPathComponent:@"Application Support/Patches"];
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:root error:nil] ?: @[];

    // Older builds tracked remote IDs but did not store them in patch.json.
    // Associate only a unique name match before applying remote deletions.
    for (NSDictionary *item in serverPackages) {
        NSString *packageID = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : nil;
        if (!packageID.length || ![tracked containsObject:packageID]) continue;
        NSString *packageName = [item[@"name"] isKindOfClass:NSString.class] ? item[@"name"] : nil;
        if (!packageName.length && [item[@"originalName"] isKindOfClass:NSString.class]) packageName = item[@"originalName"];
        if (!packageName.length) continue;

        NSMutableArray<NSDictionary *> *candidates = [NSMutableArray new];
        for (NSString *name in names) {
            if ([name hasPrefix:@"."]) continue;
            NSString *folder = [root stringByAppendingPathComponent:name];
            NSDictionary *attributes = [fm attributesOfItemAtPath:folder error:nil];
            if (![attributes[NSFileType] isEqualToString:NSFileTypeDirectory]) continue;
            NSString *metadataPath = [folder stringByAppendingPathComponent:@"patch.json"];
            NSData *metadataData = [NSData dataWithContentsOfFile:metadataPath];
            NSDictionary *metadata = metadataData ? [NSJSONSerialization JSONObjectWithData:metadataData options:0 error:nil] : nil;
            if (![metadata isKindOfClass:NSDictionary.class] || [metadata[@"serverPackageID"] isKindOfClass:NSString.class]) continue;
            NSString *nameInPatch = [metadata[@"name"] isKindOfClass:NSString.class] ? metadata[@"name"] : @"";
            if ([nameInPatch isEqualToString:packageName] || [nameInPatch hasPrefix:[packageName stringByAppendingString:@" "]])
                [candidates addObject:@{@"path": folder, @"metadata": metadata}];
        }
        if (candidates.count != 1) continue;
        NSDictionary *candidate = candidates.firstObject;
        NSMutableDictionary *metadata = [candidate[@"metadata"] mutableCopy];
        metadata[@"serverPackageID"] = packageID;
        NSData *updated = [NSJSONSerialization dataWithJSONObject:metadata options:NSJSONWritingPrettyPrinted | NSJSONWritingWithoutEscapingSlashes error:nil];
        if (updated) [updated writeToFile:[[candidate[@"path"] stringByAppendingPathComponent:@"patch.json"] stringByStandardizingPath] atomically:YES];
    }

    for (NSDictionary *item in serverPackages) {
        NSString *packageID = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : nil;
        if (!packageID.length) continue;
        NSString *subcategory = wq_patch_subcategory(item[@"subcategory"]);
        for (NSString *name in names) {
            if ([name hasPrefix:@"."]) continue;
            NSString *folder = [root stringByAppendingPathComponent:name];
            BOOL isDirectory = NO;
            if (![fm fileExistsAtPath:folder isDirectory:&isDirectory] || !isDirectory) continue;
            NSString *metadataPath = [folder stringByAppendingPathComponent:@"patch.json"];
            NSData *metadataData = [NSData dataWithContentsOfFile:metadataPath];
            id metadataObject = metadataData ? [NSJSONSerialization JSONObjectWithData:metadataData options:NSJSONReadingMutableContainers error:nil] : nil;
            if (![metadataObject isKindOfClass:NSDictionary.class] || ![metadataObject[@"serverPackageID"] isEqualToString:packageID] ||
                [metadataObject[@"subcategory"] isEqualToString:subcategory]) continue;
            NSMutableDictionary *metadata = [metadataObject mutableCopy];
            metadata[@"subcategory"] = subcategory;
            NSData *updated = [NSJSONSerialization dataWithJSONObject:metadata options:NSJSONWritingPrettyPrinted | NSJSONWritingWithoutEscapingSlashes error:nil];
            if (updated) [updated writeToFile:metadataPath atomically:YES];
        }
    }

    for (NSString *name in names) {
        if ([name hasPrefix:@"."]) continue;
        NSString *folder = [root stringByAppendingPathComponent:name];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:folder isDirectory:&isDirectory] || !isDirectory) continue;

        NSData *metadataData = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"patch.json"]];
        id metadataObject = metadataData ? [NSJSONSerialization JSONObjectWithData:metadataData options:0 error:nil] : nil;
        NSDictionary *metadata = [metadataObject isKindOfClass:NSDictionary.class] ? metadataObject : nil;
        NSString *packageID = [metadata[@"serverPackageID"] isKindOfClass:NSString.class] ? metadata[@"serverPackageID"] : nil;
        if (!packageID.length || [availableIDs containsObject:packageID]) continue;

        NSString *readError = nil;
        NSDictionary *patch = wq_patch_read(folder, &readError);
        if (!patch) {
            [remaining addObject:packageID];
            wq_log(@"server patch %@ was removed remotely but its local metadata is invalid: %@", packageID, readError ?: @"unknown error");
            continue;
        }
        NSDictionary *state = wq_patch_state(folder);
        NSDictionary *entries = [state[@"entries"] isKindOfClass:NSDictionary.class] ? state[@"entries"] : nil;
        if ([state[@"applied"] boolValue] || entries.count) {
            NSString *restoreError = wq_patch_restore(patch);
            if (restoreError.length) {
                [remaining addObject:packageID];
                wq_log(@"server patch %@ was removed remotely but could not be restored: %@", packageID, restoreError);
                continue;
            }
        }
        NSError *removeError = nil;
        if (![fm removeItemAtPath:folder error:&removeError]) {
            [remaining addObject:packageID];
            wq_log(@"server patch %@ was restored but its local files could not be removed: %@", packageID, removeError.localizedDescription ?: @"unknown error");
        }
    }

    [defaults setObject:remaining.allObjects forKey:@"WQServerImportedPackages"];
    return [remaining copy];
}

#pragma mark - 3105 AES-GCM reader

static NSData *wq_patch_data_slice(NSData *data, NSUInteger from, NSUInteger length)
{
    if (from > data.length || length > data.length - from) return nil;
    return [data subdataWithRange:NSMakeRange(from, length)];
}

// 3105 uses WQPatchCrypto's verified AES-256-GCM implementation.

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
    NSMutableDictionary *package = [@{ @"name": name, @"rules": clean, @"skipped": @(skipped) } mutableCopy];
    if ([project[@"subcategory"] isKindOfClass:NSString.class])
        package[@"subcategory"] = wq_patch_subcategory(project[@"subcategory"]);
    return package;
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

        NSMutableDictionary *metadata = [@{ @"name": base, @"bundleID": bundle, @"files": files } mutableCopy];
        if ([package[@"subcategory"] isKindOfClass:NSString.class])
            metadata[@"subcategory"] = wq_patch_subcategory(package[@"subcategory"]);
        if ([package[@"serverPackageID"] isKindOfClass:NSString.class])
            metadata[@"serverPackageID"] = package[@"serverPackageID"];
        if (wq_patch_image_extension_valid(package[@"serverImageExtension"]))
            metadata[@"serverImageExtension"] = package[@"serverImageExtension"];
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
        errorHandler:^BOOL(NSURL *url, NSError *error) { (void)url; (void)error; return YES; }];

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
            wq_patch_store_subcategory_if_missing(folder, wq_patch_subcategory_for_name(nil, url.lastPathComponent));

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
            NSMutableDictionary *categorizedPackage = [package mutableCopy];
            if (![categorizedPackage[@"subcategory"] isKindOfClass:NSString.class])
                categorizedPackage[@"subcategory"] = wq_patch_subcategory_for_name(nil, url.lastPathComponent);
            NSString *installError = nil;
            NSArray *created = wq_patch_3105_install(categorizedPackage, &installError);
            if (!created.count) continue;
        }

        [installed addObject:fingerprint];
        [defaults setObject:installed.allObjects forKey:@"WQInstalledPreloadedPatches"];
    }
}

void wq_install_preloaded_patches(void)
{
    dispatch_async(wq_io(), ^{ wq_patch_install_preloaded_packages(); });
}

#pragma mark - Patch form

@interface WQPatchFormViewController : UITableViewController <UIDocumentPickerDelegate>
- (instancetype)initWithSubcategory:(NSString *)subcategory;
@end

@implementation WQPatchFormViewController {
    NSString *_subcategory;
    UITextField *_nameField;
    UITextField *_bundleField;
    UITextField *_targetField;
    NSURL *_pickedURL;
}

- (instancetype)initWithSubcategory:(NSString *)subcategory
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped]))
        _subcategory = wq_patch_subcategory(subcategory);
    return self;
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
    if (!name.length) { wq_alert(self, WQVerbatim(@"Create Patch"), WQVerbatim(@"Enter a name.")); return; }
    if (!bundle.length || ![bundle containsString:@"."]) { wq_alert(self, WQVerbatim(@"Create Patch"), WQVerbatim(@"Enter a valid bundle ID.")); return; }
    if (!wq_patch_relative_ok(target) || !([target hasPrefix:@"Documents/"] || [target hasPrefix:@"Library/"] || [target hasPrefix:@"tmp/"])) { wq_alert(self, WQVerbatim(@"Create Patch"), WQVerbatim(@"Target must start with Documents/, Library/ or tmp/.\n")); return; }
    if (!_pickedURL) { wq_alert(self, WQVerbatim(@"Create Patch"), WQVerbatim(@"Choose a replacement file.")); return; }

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
        if (!copied) { dispatch_async(dispatch_get_main_queue(), ^{ wq_alert(weakSelf, WQVerbatim(@"Create Patch"), WQVerbatim(error.localizedDescription ?: @"Could not copy the file.")); }); return; }
        NSDictionary *metadata = @{ @"name": name, @"bundleID": bundle, @"subcategory": _subcategory ?: @"Aim",
                        @"files": @[@{ @"source": sourceName, @"target": target }] };
        NSData *json = [NSJSONSerialization dataWithJSONObject:metadata options:NSJSONWritingPrettyPrinted error:nil];
        BOOL saved = [json writeToFile:[folder stringByAppendingPathComponent:@"patch.json"] atomically:YES];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!saved) { wq_alert(weakSelf, WQVerbatim(@"Create Patch"), WQVerbatim(@"Could not save patch.json.")); return; }
            [weakSelf dismissViewControllerAnimated:YES completion:nil];
        });
    });
}

@end

#pragma mark - Patches view controller

static NSString *const kWQPatchCatalogChangedNotification = @"WQPatchCatalogChanged";
static BOOL gWQPatchServerSyncInFlight;

typedef NS_ENUM(NSInteger, WQPatchPickerMode) { WQPatchPickerDM, WQPatchPicker3105 };

@interface WQPatchViewController () <UIDocumentPickerDelegate>
@end

@implementation WQPatchViewController {
    NSArray<NSDictionary *> *_patches;
    NSString *_subcategory;
    UIImageView *_bannerView;
    UIStackView *_headerContentView;
    UIImage *_cardBackgroundImage;
    NSMutableSet<NSString *> *_serverImageDownloadsInFlight;
    WQPatchPickerMode _pickerMode;
    BOOL _serverSyncInFlight;
    NSTimer *_serverSyncTimer;
    UIMenu *_addMenu;
}

- (instancetype)init
{
    return [self initWithSubcategory:@"Aim"];
}

- (instancetype)initWithSubcategory:(NSString *)subcategory
{
    if ((self = [super initWithStyle:UITableViewStylePlain]))
        _subcategory = wq_patch_subcategory(subcategory);
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(patchCatalogDidChange:) name:kWQPatchCatalogChangedNotification object:nil];
    self.title = nil;
    _cardBackgroundImage = wq_patch_card_background(wq_patch_card_background_cache_path());
        _serverImageDownloadsInFlight = [NSMutableSet new];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.backgroundColor = [UIColor colorWithRed:0.018 green:0.035 blue:0.055 alpha:1.0];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = 176;
    self.tableView.estimatedRowHeight = 176;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, wq_content_bottom_inset(self), 0);
    self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    UINavigationBarAppearance *transparentAppearance = [UINavigationBarAppearance new];
    [transparentAppearance configureWithTransparentBackground];
    self.navigationItem.standardAppearance = transparentAppearance;
    self.navigationItem.scrollEdgeAppearance = transparentAppearance;
    self.navigationItem.compactAppearance = transparentAppearance;
    __weak typeof(self) weakSelf = self;
    UIAction *dm = [UIAction actionWithTitle:@"Import DM" image:[UIImage systemImageNamed:@"arrow.down.doc.fill"] identifier:nil handler:^(UIAction *__unused a) { [weakSelf importDM]; }];
    UIAction *p3105 = [UIAction actionWithTitle:@"Import 3105" image:[UIImage systemImageNamed:@"square.and.arrow.down.on.square"] identifier:nil handler:^(UIAction *__unused a) { [weakSelf import3105]; }];
    UIAction *create = [UIAction actionWithTitle:@"Create Patch" image:[UIImage systemImageNamed:@"plus.app.fill"] identifier:nil handler:^(UIAction *__unused a) {
        WQPatchViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        WQPatchFormViewController *form = [[WQPatchFormViewController alloc] initWithSubcategory:strongSelf->_subcategory];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:form];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        [strongSelf presentViewController:nav animated:YES completion:nil];
    }];
    _addMenu = [UIMenu menuWithChildren:@[dm, p3105, create]];
    self.tableView.tableHeaderView = [self patchesHeaderView];
}

- (void)patchCatalogDidChange:(NSNotification *)notification
{
    (void)notification;
    [self reload];
}

- (void)refreshCatalog
{
    [self reload];
    [self syncServerPackages];
    [self syncServerBanner];
    [self syncServerCardBackground];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self name:kWQPatchCatalogChangedNotification object:nil];
}

- (void)syncServerBanner
{
    NSString *token = wq_auth_access_token();
    NSURL *url = wq_auth_api_endpoint(@"api/v1/packages/banner");
    NSString *cachePath = wq_patch_banner_cache_path();
    if (!token.length || !url || !cachePath.length) return;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [request setValue:wq_auth_device_id() forHTTPHeaderField:@"X-Device-ID"];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        if (error || http.statusCode != 200 || data.length < 6 || data.length > 20 * 1024 * 1024) return;
        const uint8_t *bytes = data.bytes;
        if (memcmp(bytes, "GIF87a", 6) != 0 && memcmp(bytes, "GIF89a", 6) != 0) return;

        dispatch_async(wq_io(), ^{
            if (![data writeToFile:cachePath atomically:YES]) return;
            UIImage *image = UIAccessibilityIsReduceMotionEnabled()
                ? [UIImage imageWithContentsOfFile:cachePath]
                : wq_patch_animated_gif([NSURL fileURLWithPath:cachePath]);
            if (!image) image = [UIImage imageWithContentsOfFile:cachePath];
            dispatch_async(dispatch_get_main_queue(), ^{
                WQPatchViewController *strongSelf = weakSelf;
                if (strongSelf && image) strongSelf->_bannerView.image = image;
            });
        });
    }] resume];
}

- (void)syncServerCardBackground
{
    NSString *token = wq_auth_access_token();
    NSURL *url = wq_auth_api_endpoint(@"api/v1/packages/card-background");
    NSString *cachePath = wq_patch_card_background_cache_path();
    if (!token.length || !url || !cachePath.length) return;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [request setValue:wq_auth_device_id() forHTTPHeaderField:@"X-Device-ID"];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        if (error || http.statusCode != 200 || data.length < 6 || data.length > 20 * 1024 * 1024) return;
        const uint8_t *bytes = data.bytes;
        if (memcmp(bytes, "GIF87a", 6) != 0 && memcmp(bytes, "GIF89a", 6) != 0) return;

        dispatch_async(wq_io(), ^{
            if (![data writeToFile:cachePath atomically:YES]) return;
            UIImage *image = wq_patch_card_background(cachePath);
            dispatch_async(dispatch_get_main_queue(), ^{
                WQPatchViewController *strongSelf = weakSelf;
                if (!strongSelf || !image) return;
                strongSelf->_cardBackgroundImage = image;
                [strongSelf.tableView reloadData];
            });
        });
    }] resume];
}

- (void)syncServerPackageImage:(NSDictionary *)package
{
    NSString *packageID = [package[@"id"] isKindOfClass:NSString.class] ? package[@"id"] : nil;
    NSString *imageExtension = [package[@"imageExtension"] isKindOfClass:NSString.class] ? package[@"imageExtension"] : nil;
    NSString *token = wq_auth_access_token();
    NSString *cachePath = wq_patch_server_image_cache_path(packageID, imageExtension);
    if (!cachePath.length || !token.length || [NSFileManager.defaultManager fileExistsAtPath:cachePath] ||
        [_serverImageDownloadsInFlight containsObject:packageID]) return;
    NSURL *url = wq_auth_api_endpoint([NSString stringWithFormat:@"api/v1/packages/%@/image", packageID]);
    if (!url) return;
    [_serverImageDownloadsInFlight addObject:packageID];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [request setValue:wq_auth_device_id() forHTTPHeaderField:@"X-Device-ID"];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        UIImage *image = !error && http.statusCode == 200 ? [UIImage imageWithData:data] : nil;
        if (!image) {
            dispatch_async(dispatch_get_main_queue(), ^{
                WQPatchViewController *strongSelf = weakSelf;
                if (!strongSelf) return;
                [strongSelf->_serverImageDownloadsInFlight removeObject:packageID];
            });
            return;
        }
        dispatch_async(wq_io(), ^{
            BOOL saved = [data writeToFile:cachePath atomically:YES];
            dispatch_async(dispatch_get_main_queue(), ^{
                WQPatchViewController *strongSelf = weakSelf;
                if (!strongSelf) return;
                [strongSelf->_serverImageDownloadsInFlight removeObject:packageID];
                if (saved) [strongSelf.tableView reloadData];
            });
        });
    }] resume];
}

- (UIView *)patchesHeaderView
{
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, CGRectGetWidth(self.tableView.bounds), 1)];
    UIStackView *content = [[UIStackView alloc] initWithFrame:CGRectZero];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    _headerContentView = content;
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 14;
    [header addSubview:content];

    UIImageView *gifBanner = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"AppIcon1024"]];
    _bannerView = gifBanner;
    gifBanner.translatesAutoresizingMaskIntoConstraints = NO;
    gifBanner.contentMode = UIViewContentModeScaleAspectFill;
    gifBanner.backgroundColor = [UIColor colorWithRed:0.05 green:0.15 blue:0.19 alpha:1.0];
    UIView *bannerFrame = [UIView new];
    bannerFrame.translatesAutoresizingMaskIntoConstraints = NO;
    bannerFrame.clipsToBounds = YES;
    bannerFrame.layer.cornerRadius = 22;
    bannerFrame.layer.borderWidth = 1.2;
    bannerFrame.layer.borderColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:0.82].CGColor;
    [bannerFrame addSubview:gifBanner];
    [NSLayoutConstraint activateConstraints:@[
        [bannerFrame.heightAnchor constraintEqualToConstant:220],
        [gifBanner.leadingAnchor constraintEqualToAnchor:bannerFrame.leadingAnchor],
        [gifBanner.trailingAnchor constraintEqualToAnchor:bannerFrame.trailingAnchor],
        [gifBanner.topAnchor constraintEqualToAnchor:bannerFrame.topAnchor],
        [gifBanner.bottomAnchor constraintEqualToAnchor:bannerFrame.bottomAnchor],
    ]];
    UILabel *categoryTitle = [UILabel new];
    categoryTitle.translatesAutoresizingMaskIntoConstraints = NO;
    categoryTitle.text = _subcategory.uppercaseString;
    categoryTitle.textColor = UIColor.whiteColor;
    categoryTitle.font = [UIFont systemFontOfSize:32 weight:UIFontWeightHeavy];
    categoryTitle.adjustsFontSizeToFitWidth = YES;
    categoryTitle.minimumScaleFactor = 0.75;
    categoryTitle.numberOfLines = 1;
    categoryTitle.shadowColor = [UIColor colorWithWhite:0 alpha:0.85];
    categoryTitle.shadowOffset = CGSizeMake(0, 2);
    [bannerFrame addSubview:categoryTitle];
    [NSLayoutConstraint activateConstraints:@[
        [categoryTitle.leadingAnchor constraintEqualToAnchor:bannerFrame.leadingAnchor constant:18],
        [categoryTitle.trailingAnchor constraintLessThanOrEqualToAnchor:bannerFrame.trailingAnchor constant:-18],
        [categoryTitle.bottomAnchor constraintEqualToAnchor:bannerFrame.bottomAnchor constant:-39],
    ]];
    UILabel *heroBrand = [UILabel new];
    heroBrand.translatesAutoresizingMaskIntoConstraints = NO;
    heroBrand.text = WQLocalized(@"BAIJ STORE");
    heroBrand.textColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
    heroBrand.font = [UIFont systemFontOfSize:11 weight:UIFontWeightHeavy];
    [bannerFrame addSubview:heroBrand];
    [NSLayoutConstraint activateConstraints:@[
        [heroBrand.leadingAnchor constraintEqualToAnchor:bannerFrame.leadingAnchor constant:19],
        [heroBrand.bottomAnchor constraintEqualToAnchor:bannerFrame.bottomAnchor constant:-15],
    ]];
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        NSString *cachePath = wq_patch_banner_cache_path();
        NSURL *gifURL = cachePath.length && [NSFileManager.defaultManager fileExistsAtPath:cachePath]
            ? [NSURL fileURLWithPath:cachePath]
            : [NSBundle.mainBundle URLForResource:@"PatchesBanner" withExtension:@"gif"];
        if (gifURL) {
            __weak UIImageView *weakBanner = gifBanner;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                UIImage *animation = wq_patch_animated_gif(gifURL);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (animation) weakBanner.image = animation;
                });
            });
        }
    }

    UILabel *brand = [UILabel new];
    brand.text = WQLocalized(@"BAIJ STORE");
    brand.textColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
    brand.font = [UIFont systemFontOfSize:20 weight:UIFontWeightHeavy];
    brand.adjustsFontForContentSizeCategory = YES;
    brand.numberOfLines = 1;
    UILabel *subtitle = [UILabel new];
    subtitle.text = [WQLocalized(_subcategory) uppercaseString];
    subtitle.textColor = [UIColor colorWithRed:0.12 green:0.78 blue:0.88 alpha:1.0];
    subtitle.font = [UIFont systemFontOfSize:9 weight:UIFontWeightBold];
    subtitle.adjustsFontForContentSizeCategory = YES;
    subtitle.numberOfLines = 1;
    UIButtonConfiguration *addConfiguration = [UIButtonConfiguration plainButtonConfiguration];
    addConfiguration.image = [UIImage systemImageNamed:@"plus"];
    addConfiguration.buttonSize = UIButtonConfigurationSizeMedium;
    addConfiguration.contentInsets = NSDirectionalEdgeInsetsZero;
    addConfiguration.baseForegroundColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
    UIButton *addButton = [UIButton buttonWithConfiguration:addConfiguration primaryAction:nil];
    addButton.menu = _addMenu;
    addButton.showsMenuAsPrimaryAction = YES;
    addButton.accessibilityLabel = WQLocalizedNullable(@"Add Patch");
    [NSLayoutConstraint activateConstraints:@[
        [addButton.widthAnchor constraintEqualToConstant:44], [addButton.heightAnchor constraintEqualToConstant:44],
    ]];
    UIButton *refreshButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [refreshButton setImage:[UIImage systemImageNamed:@"arrow.clockwise"] forState:UIControlStateNormal];
    refreshButton.tintColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
    refreshButton.layer.cornerRadius = 20;
    refreshButton.layer.borderWidth = 1;
    refreshButton.layer.borderColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:0.55].CGColor;
    refreshButton.accessibilityLabel = @"Refresh patches";
    [refreshButton addTarget:self action:@selector(refreshCatalog) forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [refreshButton.widthAnchor constraintEqualToConstant:40], [refreshButton.heightAnchor constraintEqualToConstant:40],
    ]];
    UIView *titleSpacer = [UIView new];
    UIStackView *brandTitleRow = [[UIStackView alloc] initWithArrangedSubviews:@[brand, titleSpacer, refreshButton, addButton]];
    brandTitleRow.axis = UILayoutConstraintAxisHorizontal;
    brandTitleRow.alignment = UIStackViewAlignmentCenter;
    brandTitleRow.spacing = 5;
    UIStackView *brandText = [[UIStackView alloc] initWithArrangedSubviews:@[brandTitleRow, subtitle]];
    brandText.axis = UILayoutConstraintAxisVertical;
    brandText.alignment = UIStackViewAlignmentFill;
    brandText.spacing = 3;

    UIImageView *brandIcon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"AppIcon1024"]];
    brandIcon.translatesAutoresizingMaskIntoConstraints = NO;
    brandIcon.contentMode = UIViewContentModeScaleAspectFill;
    brandIcon.layer.cornerRadius = 25;
    brandIcon.layer.borderWidth = 2;
    brandIcon.layer.borderColor = [UIColor colorWithRed:0.08 green:0.78 blue:0.88 alpha:0.90].CGColor;
    brandIcon.clipsToBounds = YES;
    [NSLayoutConstraint activateConstraints:@[
        [brandIcon.widthAnchor constraintEqualToConstant:50], [brandIcon.heightAnchor constraintEqualToConstant:50],
    ]];
    UIStackView *brandContent = [[UIStackView alloc] initWithArrangedSubviews:@[brandIcon, brandText]];
    brandContent.translatesAutoresizingMaskIntoConstraints = NO;
    brandContent.axis = UILayoutConstraintAxisHorizontal;
    brandContent.alignment = UIStackViewAlignmentCenter;
    brandContent.spacing = 11;

    UIView *brandRow = [UIView new];
    [brandRow addSubview:brandContent];
    [NSLayoutConstraint activateConstraints:@[
        [brandContent.leadingAnchor constraintEqualToAnchor:brandRow.leadingAnchor constant:2],
        [brandContent.trailingAnchor constraintEqualToAnchor:brandRow.trailingAnchor constant:-2],
        [brandContent.topAnchor constraintEqualToAnchor:brandRow.topAnchor constant:4],
        [brandContent.bottomAnchor constraintEqualToAnchor:brandRow.bottomAnchor constant:-4],
    ]];
    [content addArrangedSubview:brandRow];
    [content addArrangedSubview:bannerFrame];

    UIView *statusCard = [UIView new];
    statusCard.translatesAutoresizingMaskIntoConstraints = NO;
    statusCard.backgroundColor = [UIColor colorWithRed:0.025 green:0.065 blue:0.085 alpha:1.0];
    statusCard.layer.cornerRadius = 19;
    statusCard.layer.cornerCurve = kCACornerCurveContinuous;
    statusCard.layer.borderWidth = 1;
    statusCard.layer.borderColor = [UIColor colorWithRed:0.10 green:0.57 blue:0.65 alpha:0.55].CGColor;

    UILabel *statusTitle = [UILabel new];
    statusTitle.text = WQLocalized(@"Device Status").uppercaseString;
    statusTitle.textColor = [UIColor colorWithRed:0.10 green:0.78 blue:0.89 alpha:1.0];
    statusTitle.font = [UIFont systemFontOfSize:10 weight:UIFontWeightBold];
    statusTitle.adjustsFontForContentSizeCategory = YES;

    NSString *deviceLine = wq_device_line();
    NSRange osMarker = [deviceLine rangeOfString:@" · iOS "];
    NSString *deviceName = osMarker.location == NSNotFound ? deviceLine : [deviceLine substringToIndex:osMarker.location];
    NSString *keyTimeRemaining = WQLocalized(@"Unknown");
    NSDate *keyExpiryDate = wq_auth_license_expiry_date();
    if (keyExpiryDate) {
        NSDateComponentsFormatter *timeFormatter = [NSDateComponentsFormatter new];
        timeFormatter.unitsStyle = NSDateComponentsFormatterUnitsStyleAbbreviated;
        timeFormatter.allowedUnits = NSCalendarUnitDay | NSCalendarUnitHour | NSCalendarUnitMinute;
        timeFormatter.maximumUnitCount = 2;
        timeFormatter.zeroFormattingBehavior = NSDateComponentsFormatterZeroFormattingBehaviorDropAll;
        NSString *formatted = [timeFormatter stringFromTimeInterval:keyExpiryDate.timeIntervalSinceNow];
        if (formatted.length) keyTimeRemaining = formatted;
    }
    NSArray<NSArray<NSString *> *> *rows = @[
        @[@"apple.logo", @"iOS", UIDevice.currentDevice.systemVersion, @"0.15,0.78,0.89"],
        @[@"iphone", @"Device", deviceName, @"0.10,0.72,0.85"],
        @[@"checkmark.seal.fill", @"Supported", WQLocalized(@"Supported").uppercaseString, @"0.16,0.82,0.47"],
        @[@"hourglass", @"Key", keyTimeRemaining, @"0.10,0.78,0.89"],
    ];
    UIStackView *statusRows = [[UIStackView alloc] initWithFrame:CGRectZero];
    statusRows.axis = UILayoutConstraintAxisVertical;
    statusRows.spacing = 8;
    for (NSArray<NSString *> *row in rows) {
        NSArray<NSString *> *components = [row[3] componentsSeparatedByString:@","];
        UIColor *tint = [UIColor colorWithRed:components[0].doubleValue green:components[1].doubleValue blue:components[2].doubleValue alpha:1.0];
        UIImageView *symbol = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:row[0]]];
        symbol.translatesAutoresizingMaskIntoConstraints = NO;
        symbol.contentMode = UIViewContentModeScaleAspectFit;
        symbol.tintColor = tint;
        [NSLayoutConstraint activateConstraints:@[[symbol.widthAnchor constraintEqualToConstant:17], [symbol.heightAnchor constraintEqualToConstant:17]]];
        UILabel *key = [UILabel new];
        key.text = WQLocalized(row[1]);
        key.textColor = [UIColor colorWithWhite:1 alpha:0.58];
        key.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        UILabel *value = [UILabel new];
        value.text = row[2];
        value.textColor = UIColor.whiteColor;
        value.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
        value.textAlignment = NSTextAlignmentRight;
        value.lineBreakMode = NSLineBreakByTruncatingMiddle;
        value.adjustsFontSizeToFitWidth = YES;
        value.minimumScaleFactor = 0.78;
        UIStackView *statusRow = [[UIStackView alloc] initWithArrangedSubviews:@[symbol, key, value]];
        statusRow.axis = UILayoutConstraintAxisHorizontal;
        statusRow.alignment = UIStackViewAlignmentCenter;
        statusRow.spacing = 9;
        [statusRow setCustomSpacing:4 afterView:key];
        [statusRows addArrangedSubview:statusRow];
    }
    UIStackView *statusContent = [[UIStackView alloc] initWithArrangedSubviews:@[statusTitle, statusRows]];
    statusContent.translatesAutoresizingMaskIntoConstraints = NO;
    statusContent.axis = UILayoutConstraintAxisVertical;
    statusContent.spacing = 12;
    [statusCard addSubview:statusContent];
    [NSLayoutConstraint activateConstraints:@[
        [statusContent.topAnchor constraintEqualToAnchor:statusCard.topAnchor constant:15],
        [statusContent.bottomAnchor constraintEqualToAnchor:statusCard.bottomAnchor constant:-15],
        [statusContent.leadingAnchor constraintEqualToAnchor:statusCard.leadingAnchor constant:15],
        [statusContent.trailingAnchor constraintEqualToAnchor:statusCard.trailingAnchor constant:-15],
    ]];
    UILabel *categoryLabel = [UILabel new];
    categoryLabel.text = _subcategory.uppercaseString;
    categoryLabel.textColor = UIColor.whiteColor;
    categoryLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightHeavy];
    categoryLabel.adjustsFontSizeToFitWidth = YES;
    categoryLabel.minimumScaleFactor = 0.8;
    UIView *brandBadge = [UIView new];
    brandBadge.translatesAutoresizingMaskIntoConstraints = NO;
    brandBadge.backgroundColor = [UIColor colorWithRed:0.03 green:0.16 blue:0.20 alpha:0.9];
    brandBadge.layer.cornerRadius = 16;
    brandBadge.layer.borderWidth = 1;
    brandBadge.layer.borderColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:0.65].CGColor;
    UIImageView *badgeIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.seal.fill"]];
    badgeIcon.translatesAutoresizingMaskIntoConstraints = NO;
    badgeIcon.tintColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
    UILabel *badgeTitle = [UILabel new];
    badgeTitle.text = WQLocalized(@"BAIJ STORE");
    badgeTitle.textColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
    badgeTitle.font = [UIFont systemFontOfSize:10 weight:UIFontWeightHeavy];
    UIStackView *badgeContent = [[UIStackView alloc] initWithArrangedSubviews:@[badgeIcon, badgeTitle]];
    badgeContent.translatesAutoresizingMaskIntoConstraints = NO;
    badgeContent.axis = UILayoutConstraintAxisHorizontal;
    badgeContent.alignment = UIStackViewAlignmentCenter;
    badgeContent.spacing = 6;
    [brandBadge addSubview:badgeContent];
    [NSLayoutConstraint activateConstraints:@[
        [badgeIcon.widthAnchor constraintEqualToConstant:15], [badgeIcon.heightAnchor constraintEqualToConstant:15],
        [badgeContent.leadingAnchor constraintEqualToAnchor:brandBadge.leadingAnchor constant:10],
        [badgeContent.trailingAnchor constraintEqualToAnchor:brandBadge.trailingAnchor constant:-10],
        [badgeContent.topAnchor constraintEqualToAnchor:brandBadge.topAnchor constant:7],
        [badgeContent.bottomAnchor constraintEqualToAnchor:brandBadge.bottomAnchor constant:-7],
    ]];
    UIStackView *categoryRow = [[UIStackView alloc] initWithArrangedSubviews:@[categoryLabel, brandBadge]];
    categoryRow.axis = UILayoutConstraintAxisHorizontal;
    categoryRow.alignment = UIStackViewAlignmentCenter;
    categoryRow.distribution = UIStackViewDistributionEqualSpacing;
    [categoryRow.heightAnchor constraintEqualToConstant:38].active = YES;
    [content insertArrangedSubview:categoryRow atIndex:1];

    UIImageView *keyClock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"clock"]];
    keyClock.translatesAutoresizingMaskIntoConstraints = NO;
    keyClock.tintColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
    [NSLayoutConstraint activateConstraints:@[
        [keyClock.widthAnchor constraintEqualToConstant:18], [keyClock.heightAnchor constraintEqualToConstant:18],
    ]];
    UILabel *keyTimeLabel = [UILabel new];
    keyTimeLabel.text = @"KEY TIME LEFT";
    keyTimeLabel.textColor = [UIColor colorWithWhite:1 alpha:0.72];
    keyTimeLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    UILabel *keyTimeValue = [UILabel new];
    keyTimeValue.text = keyTimeRemaining;
    keyTimeValue.textColor = UIColor.whiteColor;
    keyTimeValue.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightBold];
    keyTimeValue.textAlignment = NSTextAlignmentRight;
    keyTimeValue.adjustsFontSizeToFitWidth = YES;
    keyTimeValue.minimumScaleFactor = 0.75;
    UIView *keyTimeSpacer = [UIView new];
    UIStackView *keyTimeLeading = [[UIStackView alloc] initWithArrangedSubviews:@[keyClock, keyTimeLabel]];
    keyTimeLeading.axis = UILayoutConstraintAxisHorizontal;
    keyTimeLeading.alignment = UIStackViewAlignmentCenter;
    keyTimeLeading.spacing = 9;
    UIStackView *keyTimeRow = [[UIStackView alloc] initWithArrangedSubviews:@[keyTimeLeading, keyTimeSpacer, keyTimeValue]];
    keyTimeRow.axis = UILayoutConstraintAxisHorizontal;
    keyTimeRow.alignment = UIStackViewAlignmentCenter;
    keyTimeRow.spacing = 8;
    [keyTimeRow.heightAnchor constraintEqualToConstant:28].active = YES;
    [content insertArrangedSubview:keyTimeRow atIndex:2];

    UILabel *options = [UILabel new];
    options.text = WQLocalized(@"Patch Options").uppercaseString;
    options.textColor = [UIColor colorWithRed:0.10 green:0.78 blue:0.89 alpha:1.0];
    options.font = [UIFont systemFontOfSize:12 weight:UIFontWeightHeavy];
    UILabel *hint = [UILabel new];
    hint.text = WQLocalized(@"Select to enable").uppercaseString;
    hint.textColor = [UIColor colorWithWhite:1 alpha:0.48];
    hint.font = [UIFont systemFontOfSize:9 weight:UIFontWeightSemibold];
    UIView *rule = [UIView new];
    rule.translatesAutoresizingMaskIntoConstraints = NO;
    rule.backgroundColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:0.78];
    [rule.heightAnchor constraintEqualToConstant:1].active = YES;
    UIStackView *optionsRow = [[UIStackView alloc] initWithArrangedSubviews:@[options, rule, hint]];
    optionsRow.axis = UILayoutConstraintAxisHorizontal;
    optionsRow.alignment = UIStackViewAlignmentCenter;
    optionsRow.distribution = UIStackViewDistributionFill;
    [content addArrangedSubview:optionsRow];

    content.layoutMargins = UIEdgeInsetsMake(0, 14, 8, 14);
    content.layoutMarginsRelativeArrangement = YES;
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [content.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
    ]];
    return header;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGFloat bottomInset = wq_content_bottom_inset(self);
    UITabBar *tabBar = self.tabBarController.tabBar;
    if (tabBar && !tabBar.hidden && tabBar.window) {
        CGRect tabBarFrame = [tabBar convertRect:tabBar.bounds toView:self.tableView];
        if (CGRectGetMidY(tabBarFrame) >= CGRectGetMidY(self.tableView.bounds)) {
            CGFloat overlap = CGRectGetMaxY(self.tableView.bounds) - CGRectGetMinY(tabBarFrame);
            bottomInset = MAX(bottomInset, MAX(0.0, overlap) + 24.0);
        }
    }
    if (fabs(self.tableView.contentInset.bottom - bottomInset) > 0.5) {
        UIEdgeInsets insets = self.tableView.contentInset;
        insets.bottom = bottomInset;
        self.tableView.contentInset = insets;
    }
    if (fabs(self.tableView.verticalScrollIndicatorInsets.bottom - bottomInset) > 0.5)
        self.tableView.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, bottomInset, 0);
    CGFloat statusBarHeight = MAX(0.0, self.view.safeAreaInsets.top - CGRectGetHeight(self.navigationController.navigationBar.bounds));
    CGFloat bannerTopInset = statusBarHeight + 8.0;
    if (fabs(self.tableView.contentInset.top - bannerTopInset) > 0.5) {
        UIEdgeInsets insets = self.tableView.contentInset;
        insets.top = bannerTopInset;
        self.tableView.contentInset = insets;
        if (self.tableView.contentOffset.y > -bannerTopInset)
            self.tableView.contentOffset = CGPointMake(self.tableView.contentOffset.x, -bannerTopInset);
    }
    UIView *header = self.tableView.tableHeaderView;
    UIStackView *headerContent = _headerContentView;
    CGFloat width = CGRectGetWidth(self.tableView.bounds);
    if (!header || !headerContent || width <= 0) return;
    header.frame = CGRectMake(0, 0, width, CGRectGetHeight(header.frame));
    [header setNeedsLayout];
    [header layoutIfNeeded];
    [headerContent setNeedsLayout];
    CGSize fittingSize = [headerContent systemLayoutSizeFittingSize:CGSizeMake(width, 0)
        withHorizontalFittingPriority:UILayoutPriorityRequired
        verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat fittingHeight = ceil(fittingSize.height + 8.0);
    if (fittingHeight > 0 && fabs(CGRectGetHeight(header.frame) - fittingHeight) > 0.5) {
        header.frame = CGRectMake(0, 0, width, fittingHeight);
        self.tableView.tableHeaderView = header;
    }
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    __weak typeof(self) weakSelf = self;
    dispatch_async(wq_io(), ^{
        wq_patch_install_preloaded_packages();
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf reload];
            [weakSelf syncServerPackages];
            [weakSelf syncServerBanner];
            [weakSelf syncServerCardBackground];
        });
    });
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (_serverSyncTimer) return;
    __weak typeof(self) weakSelf = self;
    _serverSyncTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer *__unused timer) {
        WQPatchViewController *strongSelf = weakSelf;
        if (strongSelf) [strongSelf syncServerPackages];
    }];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [_serverSyncTimer invalidate];
    _serverSyncTimer = nil;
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
            if (![patch[@"subcategory"] isEqualToString:_subcategory]) continue;
            NSMutableDictionary *item = [patch mutableCopy];
            item[@"applied"] = @([wq_patch_state(folder)[@"applied"] boolValue]);
            [items addObject:item];
        } else {
            if ([_subcategory isEqualToString:@"Aim"])
                [items addObject:@{ @"folder": folder, @"name": name, @"subcategory": @"Aim", @"error": error ?: @"Invalid patch." }];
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
    if (!data) { wq_alert(self, WQVerbatim(@"Import Patch"), WQVerbatim(error.localizedDescription ?: @"Could not read the selected file.")); return; }

    if (_pickerMode == WQPatchPickerDM) {
        NSString *folder = nil;
        BOOL needsPassword = NO;
        NSString *cryptoError = wq_dm_read(data, nil, &folder, &needsPassword);
        if (cryptoError) {
            wq_alert(self, WQVerbatim(@"Invalid DM Patch"), WQVerbatim(cryptoError));
            return;
        }
        NSString *validationError = nil;
        NSDictionary *patch = wq_patch_read(folder, &validationError);
        if (!patch) {
            [NSFileManager.defaultManager removeItemAtPath:folder.stringByDeletingLastPathComponent error:nil];
            wq_alert(self, WQVerbatim(@"Invalid DM Patch"), WQVerbatim(validationError ?: @"The patch metadata is invalid."));
            return;
        }
        wq_patch_store_subcategory_if_missing(folder, _subcategory);
        NSString *destination = [wq_patch_root() stringByAppendingPathComponent:folder.lastPathComponent];
        NSUInteger suffix = 2;
        while ([NSFileManager.defaultManager fileExistsAtPath:destination]) {
            destination = [wq_patch_root() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu", folder.lastPathComponent, (unsigned long)suffix++]];
        }
        if (![NSFileManager.defaultManager moveItemAtPath:folder toPath:destination error:&error]) {
            wq_alert(self, WQVerbatim(@"Import DM Patch"), WQVerbatim(error.localizedDescription ?: @"Could not move the patch into the catalogue."));
            return;
        }
        [self reload];
        wq_alert(self, WQVerbatim(@"Patch Imported"), WQVerbatim(patch[@"name"]));
    } else {
        NSString *decodeError = nil;
        BOOL needsPassword = NO;
        NSDictionary *package = wq_patch_3105_decode(data, nil, &decodeError, &needsPassword);
        if (!package) { wq_alert(self, WQVerbatim(@"Import 3105 Patch"), WQVerbatim(decodeError ?: @"Could not read the package.")); return; }
        NSMutableDictionary *categorizedPackage = [package mutableCopy];
        if (![categorizedPackage[@"subcategory"] isKindOfClass:NSString.class])
            categorizedPackage[@"subcategory"] = _subcategory;
        NSString *installError = nil;
        NSArray *created = wq_patch_3105_install(categorizedPackage, &installError);
        if (!created) { wq_alert(self, WQVerbatim(@"Import 3105 Patch"), WQVerbatim(installError ?: @"Could not install the patch.")); return; }
        [self reload];
        wq_alert(self, WQVerbatim(@"3105 Patch Imported"), WQVerbatim([created componentsJoinedByString:@"\n"]));
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_patches.count; }

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath { return 176; }

- (UIView *)patchCardAtIndex:(NSUInteger)patchIndex
{
    NSDictionary *patch = _patches[patchIndex];
    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor colorWithRed:0.025 green:0.065 blue:0.085 alpha:1.0];
    card.layer.cornerRadius = 17;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.borderWidth = 1;
    card.layer.borderColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:0.82].CGColor;
    card.clipsToBounds = YES;

    UIImage *backgroundImage = _cardBackgroundImage;
        NSString *packageImagePath = wq_patch_server_image_cache_path(patch[@"serverPackageID"], patch[@"serverImageExtension"]);
        UIImage *packageImage = packageImagePath.length ? [UIImage imageWithContentsOfFile:packageImagePath] : nil;
        UIImage *backgroundImage = packageImage ?: _cardBackgroundImage;
    if (UIAccessibilityIsReduceMotionEnabled() && backgroundImage.images.count)
        backgroundImage = backgroundImage.images.firstObject;
    UIImageView *background = [[UIImageView alloc] initWithImage:backgroundImage];
    background.translatesAutoresizingMaskIntoConstraints = NO;
    background.contentMode = UIViewContentModeScaleAspectFill;
    background.clipsToBounds = YES;
    background.userInteractionEnabled = NO;
    [card addSubview:background];
    UIView *shade = [UIView new];
    shade.translatesAutoresizingMaskIntoConstraints = NO;
    shade.backgroundColor = [UIColor colorWithWhite:0 alpha:0.34];
    shade.userInteractionEnabled = NO;
    [card addSubview:shade];
    [NSLayoutConstraint activateConstraints:@[
        [background.widthAnchor constraintEqualToAnchor:card.widthAnchor multiplier:0.62],
        [background.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [background.topAnchor constraintEqualToAnchor:card.topAnchor],
        [background.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
        [shade.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [shade.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [shade.topAnchor constraintEqualToAnchor:card.topAnchor],
        [shade.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
    ]];

    UIImage *targetImage = [UIImage systemImageNamed:@"scope"] ?: [UIImage systemImageNamed:@"viewfinder"];
    UIImageView *targetIcon = [[UIImageView alloc] initWithImage:targetImage];
    targetIcon.translatesAutoresizingMaskIntoConstraints = NO;
    targetIcon.contentMode = UIViewContentModeScaleAspectFit;
    targetIcon.tintColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
    targetIcon.backgroundColor = [UIColor colorWithRed:0.02 green:0.16 blue:0.20 alpha:0.88];
    targetIcon.layer.cornerRadius = 11;
    targetIcon.layer.borderWidth = 1;
    targetIcon.layer.borderColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:0.7].CGColor;
    [NSLayoutConstraint activateConstraints:@[
        [targetIcon.widthAnchor constraintEqualToConstant:42], [targetIcon.heightAnchor constraintEqualToConstant:42],
    ]];

    UILabel *state = [UILabel new];
    BOOL hasError = patch[@"error"] != nil;
    BOOL applied = [patch[@"applied"] boolValue];
    state.text = WQLocalized(hasError ? @"Invalid Patch" : applied ? @"Applied" : @"Off").uppercaseString;
    state.textColor = hasError ? UIColor.systemRedColor : applied ? [UIColor colorWithRed:0.20 green:0.83 blue:0.50 alpha:1.0] : [UIColor colorWithWhite:1 alpha:0.48];
    state.font = [UIFont systemFontOfSize:9 weight:UIFontWeightBold];
    state.adjustsFontSizeToFitWidth = YES;
    state.minimumScaleFactor = 0.75;
    state.textAlignment = NSTextAlignmentRight;

    NSMutableArray<UIView *> *controlItems = [NSMutableArray arrayWithObject:state];
    if (!hasError) {
        UISwitch *toggle = [UISwitch new];
        toggle.transform = CGAffineTransformMakeScale(0.9, 0.9);
        toggle.tag = (NSInteger)patchIndex;
        toggle.on = applied;
        toggle.onTintColor = [UIColor colorWithRed:0.10 green:0.79 blue:0.92 alpha:1.0];
        [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        [controlItems addObject:toggle];
    }
    UIStackView *control = [[UIStackView alloc] initWithArrangedSubviews:controlItems];
    control.axis = UILayoutConstraintAxisHorizontal;
    control.alignment = UIStackViewAlignmentCenter;
    control.spacing = 6;
    [control setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *name = [UILabel new];
    name.text = WQVerbatim(patch[@"name"] ?: @"");
    name.textColor = UIColor.whiteColor;
    name.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
    name.adjustsFontForContentSizeCategory = YES;
    name.numberOfLines = 2;
    name.lineBreakMode = NSLineBreakByTruncatingTail;
    name.adjustsFontSizeToFitWidth = YES;
    name.minimumScaleFactor = 0.78;

    UILabel *bundle = [UILabel new];
    bundle.text = [WQVerbatim(patch[@"bundleID"] ?: patch[@"error"] ?: @"") uppercaseString];
    bundle.textColor = hasError ? UIColor.systemRedColor : [UIColor colorWithRed:0.12 green:0.77 blue:0.88 alpha:1.0];
    bundle.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    bundle.adjustsFontSizeToFitWidth = YES;
    bundle.minimumScaleFactor = 0.72;
    bundle.lineBreakMode = NSLineBreakByTruncatingMiddle;
    bundle.numberOfLines = 1;

    UILabel *files = [UILabel new];
    files.text = hasError ? WQLocalized(@"Invalid Patch")
        : WQLocalizedFormat(@"%lu files", (unsigned long)[patch[@"files"] count]);
    files.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    files.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    files.numberOfLines = 1;

    UIStackView *details = [[UIStackView alloc] initWithArrangedSubviews:@[name, bundle, files]];
    details.axis = UILayoutConstraintAxisVertical;
    details.alignment = UIStackViewAlignmentFill;
    details.spacing = 6;
    UIView *topSpacer = [UIView new];
    UIStackView *topRow = [[UIStackView alloc] initWithArrangedSubviews:@[targetIcon, topSpacer, control]];
    topRow.axis = UILayoutConstraintAxisHorizontal;
    topRow.alignment = UIStackViewAlignmentCenter;
    topRow.spacing = 8;
    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[topRow, details]];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    content.axis = UILayoutConstraintAxisVertical;
    content.alignment = UIStackViewAlignmentLeading;
    content.spacing = 7;
    [topRow.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;
    [details.widthAnchor constraintEqualToAnchor:content.widthAnchor multiplier:0.68].active = YES;
    [card addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:18],
        [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-18],
        [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:15],
        [content.bottomAnchor constraintLessThanOrEqualToAnchor:card.bottomAnchor constant:-14],
    ]];
    return card;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIView *card = [self patchCardAtIndex:(NSUInteger)indexPath.row];
    [cell.contentView addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:14],
        [card.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-14],
        [card.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:7],
        [card.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-7],
    ]];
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
                wq_alert(self, WQVerbatim(applying ? @"Could Not Apply" : @"Could Not Restore"), WQVerbatim(error));
            } else {
                [self reload];
            }
        });
    });
}

- (void)syncServerPackages
{
    if (_serverSyncInFlight || gWQPatchServerSyncInFlight) return;
    NSString *token = wq_auth_access_token();
    NSURL *url = wq_auth_api_endpoint(@"api/v1/packages");
    if (!token.length || !url) return;
    _serverSyncInFlight = YES;
    gWQPatchServerSyncInFlight = YES;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [request setValue:wq_auth_device_id() forHTTPHeaderField:@"X-Device-ID"];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSArray *packages = [json isKindOfClass:NSDictionary.class] ? json[@"packages"] : nil;
        if (error || http.statusCode < 200 || http.statusCode >= 300 || ![packages isKindOfClass:NSArray.class]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                gWQPatchServerSyncInFlight = NO;
                WQPatchViewController *strongSelf = weakSelf;
                if (strongSelf) strongSelf->_serverSyncInFlight = NO;
            });
            return;
        }

        NSMutableSet<NSString *> *availableIDs = [NSMutableSet new];
        NSMutableArray<NSDictionary *> *validPackages = [NSMutableArray new];
        BOOL catalogIsValid = YES;
        NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
        for (id item in packages) {
            if (![item isKindOfClass:NSDictionary.class]) { catalogIsValid = NO; continue; }
            NSString *packageID = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : nil;
            NSString *extension = [item[@"extension"] isKindOfClass:NSString.class] ? item[@"extension"] : nil;
            NSString *digest = [item[@"sha256"] isKindOfClass:NSString.class] ? item[@"sha256"] : nil;
            NSUUID *uuid = packageID.length ? [[NSUUID alloc] initWithUUIDString:packageID] : nil;
            if (!uuid || !([extension isEqualToString:@".dm"] || [extension isEqualToString:@".3105"]) ||
                digest.length != 64 || [digest rangeOfCharacterFromSet:hex.invertedSet].location != NSNotFound) {
                catalogIsValid = NO;
                continue;
            }
            [availableIDs addObject:packageID];
            [validPackages addObject:item];
        }
        NSSet<NSString *> *serverIDs = [availableIDs copy];
        NSArray<NSDictionary *> *serverPackages = [validPackages copy];
        dispatch_async(wq_io(), ^{
            NSSet<NSString *> *imported = catalogIsValid
                ? wq_patch_reconcile_server_packages(serverPackages, serverIDs)
                : [NSSet setWithArray:[NSUserDefaults.standardUserDefaults stringArrayForKey:@"WQServerImportedPackages"] ?: @[]];
            dispatch_async(dispatch_get_main_queue(), ^{
                WQPatchViewController *strongSelf = weakSelf;
                if (!strongSelf) { gWQPatchServerSyncInFlight = NO; return; }
                for (NSDictionary *item in serverPackages) [strongSelf syncServerPackageImage:item];
                NSMutableArray<NSDictionary *> *pending = [NSMutableArray new];
                for (NSDictionary *item in serverPackages) {
                    NSString *packageID = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : nil;
                    if (packageID && ![imported containsObject:packageID]) [pending addObject:item];
                }
                [strongSelf syncServerPackages:pending index:0];
            });
        });
    }] resume];
}

- (void)syncServerPackages:(NSArray<NSDictionary *> *)packages index:(NSUInteger)index
{
    if (index >= packages.count) {
        _serverSyncInFlight = NO;
        gWQPatchServerSyncInFlight = NO;
        [self reload];
        [NSNotificationCenter.defaultCenter postNotificationName:kWQPatchCatalogChangedNotification object:self];
        return;
    }

    NSDictionary *item = packages[index];
    NSString *packageID = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : nil;
    NSString *extension = [item[@"extension"] isKindOfClass:NSString.class] ? item[@"extension"] : nil;
    NSString *packageName = [item[@"name"] isKindOfClass:NSString.class] ? item[@"name"] : nil;
    if (!packageName.length && [item[@"originalName"] isKindOfClass:NSString.class])
        packageName = item[@"originalName"];
    NSString *rawDigest = [item[@"sha256"] isKindOfClass:NSString.class] ? item[@"sha256"] : nil;
    NSString *expectedDigest = rawDigest.lowercaseString;
    if (!packageID.length || !extension.length || !expectedDigest.length) {
        [self syncServerPackages:packages index:index + 1];
        return;
    }

    NSURL *url = wq_auth_api_endpoint([NSString stringWithFormat:@"api/v1/packages/%@/download", packageID]);
    if (!url) {
        [self syncServerPackages:packages index:index + 1];
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    [request setValue:[@"Bearer " stringByAppendingString:wq_auth_access_token()] forHTTPHeaderField:@"Authorization"];
    [request setValue:wq_auth_device_id() forHTTPHeaderField:@"X-Device-ID"];

    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        if (error || http.statusCode != 200 || !data) {
            dispatch_async(dispatch_get_main_queue(), ^{
                WQPatchViewController *strongSelf = weakSelf;
                if (strongSelf) [strongSelf syncServerPackages:packages index:index + 1];
                else gWQPatchServerSyncInFlight = NO;
            });
            return;
        }

        uint8_t digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
        NSMutableString *actualDigest = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
        for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [actualDigest appendFormat:@"%02x", digest[i]];
        if (![actualDigest isEqualToString:expectedDigest]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                WQPatchViewController *strongSelf = weakSelf;
                if (strongSelf) [strongSelf syncServerPackages:packages index:index + 1];
                else gWQPatchServerSyncInFlight = NO;
            });
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL success = NO;
            if ([extension isEqualToString:@".dm"]) {
                NSString *folder = nil;
                BOOL needsPassword = NO;
                NSString *cryptoError = wq_dm_read(data, nil, &folder, &needsPassword);
                if (!cryptoError && !needsPassword && folder) {
                    NSMutableDictionary *patch = [wq_patch_read(folder, NULL) mutableCopy];
                    if (patch) {
                        patch[@"name"] = packageName.length ? packageName : patch[@"name"];
                        patch[@"subcategory"] = wq_patch_subcategory(item[@"subcategory"]);
                        patch[@"serverPackageID"] = packageID;
                        if (wq_patch_image_extension_valid(item[@"imageExtension"]))
                            patch[@"serverImageExtension"] = item[@"imageExtension"];
                        NSData *json = [NSJSONSerialization dataWithJSONObject:patch options:NSJSONWritingPrettyPrinted error:nil];
                        if (json) [json writeToFile:[folder stringByAppendingPathComponent:@"patch.json"] atomically:YES];
                        NSString *destination = [wq_patch_root() stringByAppendingPathComponent:folder.lastPathComponent];
                        NSUInteger suffix = 2;
                        while ([NSFileManager.defaultManager fileExistsAtPath:destination])
                            destination = [wq_patch_root() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu", folder.lastPathComponent, (unsigned long)suffix++]];
                        NSError *moveError = nil;
                        success = [NSFileManager.defaultManager moveItemAtPath:folder toPath:destination error:&moveError];
                    } else {
                        [NSFileManager.defaultManager removeItemAtPath:folder.stringByDeletingLastPathComponent error:nil];
                    }
                }
            } else {
                NSString *decodeError = nil;
                BOOL needsPassword = NO;
                NSDictionary *package = wq_patch_3105_decode(data, nil, &decodeError, &needsPassword);
                if (package && !needsPassword) {
                    NSMutableDictionary *namedPackage = [package mutableCopy];
                    if ([item[@"name"] isKindOfClass:NSString.class] && [item[@"name"] length]) {
                        namedPackage[@"name"] = item[@"name"];
                    }
                    namedPackage[@"subcategory"] = wq_patch_subcategory(item[@"subcategory"]);
                    namedPackage[@"serverPackageID"] = packageID;
                    if (wq_patch_image_extension_valid(item[@"imageExtension"]))
                        namedPackage[@"serverImageExtension"] = item[@"imageExtension"];
                    NSString *installError = nil;
                    NSArray<NSString *> *created = wq_patch_3105_install(namedPackage, &installError);
                    success = created.count > 0;
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                WQPatchViewController *strongSelf = weakSelf;
                if (!strongSelf) { gWQPatchServerSyncInFlight = NO; return; }
                if (success) {
                    NSMutableSet *imported = [NSMutableSet setWithArray:[NSUserDefaults.standardUserDefaults stringArrayForKey:@"WQServerImportedPackages"] ?: @[]];
                    [imported addObject:packageID];
                    [NSUserDefaults.standardUserDefaults setObject:imported.allObjects forKey:@"WQServerImportedPackages"];
                }
                [strongSelf syncServerPackages:packages index:index + 1];
            });
        });
    }] resume];
}

@end

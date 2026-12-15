#import <Foundation/Foundation.h>
#import "WQAppsSupport.h"

static int failures;

#define WQCheck(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #condition); \
        failures++; \
    } \
} while (0)

static NSDictionary *WQBaseManifest(void)
{
    return @{ @"Complete": @YES, @"Format": @1, @"BundleID": @"com.example.app",
              @"Created": [NSDate dateWithTimeIntervalSinceReferenceDate:100],
              @"Parts": @[@"Documents", @"Library"], @"Sequence": @1 };
}

static void TestManifestTypes(void)
{
    NSString *error = nil;
    NSArray *parts = nil;
    WQCheck(WQAppsSupportManifestFields(WQBaseManifest(), @"com.example.app", &parts, &error));
    BOOL canonicalParts = [parts isEqualToArray:@[@"Documents", @"Library"]];
    WQCheck(canonicalParts);

    NSMutableDictionary *wrongBundle = [WQBaseManifest() mutableCopy];
    wrongBundle[@"BundleID"] = @"com.other.app";
    WQCheck(!WQAppsSupportManifestFields(wrongBundle, @"com.example.app", NULL, &error));

    NSMutableDictionary *wrongFormat = [WQBaseManifest() mutableCopy];
    wrongFormat[@"Format"] = @2;
    WQCheck(!WQAppsSupportManifestFields(wrongFormat, @"com.example.app", NULL, &error));

    NSMutableDictionary *missingTimestamp = [WQBaseManifest() mutableCopy];
    [missingTimestamp removeObjectForKey:@"Created"];
    WQCheck(!WQAppsSupportManifestFields(missingTimestamp, @"com.example.app", NULL, &error));

    NSMutableDictionary *duplicatePart = [WQBaseManifest() mutableCopy];
    duplicatePart[@"Parts"] = @[@"Documents", @"Documents"];
    WQCheck(!WQAppsSupportManifestFields(duplicatePart, @"com.example.app", NULL, &error));

    NSMutableDictionary *unexpectedPart = [WQBaseManifest() mutableCopy];
    unexpectedPart[@"Parts"] = @[@"Documents", @"tmp"];
    WQCheck(!WQAppsSupportManifestFields(unexpectedPart, @"com.example.app", NULL, &error));

    NSMutableDictionary *missingParts = [WQBaseManifest() mutableCopy];
    [missingParts removeObjectForKey:@"Parts"];
    WQCheck(!WQAppsSupportManifestFields(missingParts, @"com.example.app", NULL, &error));

    NSMutableDictionary *malformedReason = [WQBaseManifest() mutableCopy];
    malformedReason[@"Reason"] = @[@"not", @"text"];
    WQCheck(!WQAppsSupportManifestFields(malformedReason, @"com.example.app", NULL, &error));

    NSMutableDictionary *malformedSequence = [WQBaseManifest() mutableCopy];
    malformedSequence[@"Sequence"] = @0;
    WQCheck(!WQAppsSupportManifestFields(malformedSequence, @"com.example.app", NULL, &error));

    NSMutableDictionary *stringSequence = [WQBaseManifest() mutableCopy];
    stringSequence[@"Sequence"] = @"10";
    WQCheck(!WQAppsSupportManifestFields(stringSequence, @"com.example.app", NULL, &error));

    NSMutableDictionary *partialManifest = [WQBaseManifest() mutableCopy];
    partialManifest[@"Parts"] = @[@"Library"];
    parts = nil;
    WQCheck(WQAppsSupportManifestFields(partialManifest, @"com.example.app", &parts, &error));
    WQCheck([parts isEqualToArray:@[@"Library"]]);

    NSMutableDictionary *typedComplete = [WQBaseManifest() mutableCopy];
    typedComplete[@"Complete"] = @1;
    WQCheck(!WQAppsSupportManifestFields(typedComplete, @"com.example.app", NULL, &error));

    NSMutableDictionary *hashes = [WQBaseManifest() mutableCopy];
    hashes[@"PartHashes"] = @{ @"Documents": @"aa", @"Library": @"bb" };
    WQCheck(WQAppsSupportManifestFields(hashes, @"com.example.app", NULL, &error));
    NSMutableDictionary *missingHash = [hashes mutableCopy];
    missingHash[@"PartHashes"] = @{ @"Documents": @"aa" };
    WQCheck(!WQAppsSupportManifestFields(missingHash, @"com.example.app", NULL, &error));
    NSMutableDictionary *extraHash = [hashes mutableCopy];
    extraHash[@"PartHashes"] = @{ @"Documents": @"aa", @"Library": @"bb", @"tmp": @"cc" };
    WQCheck(!WQAppsSupportManifestFields(extraHash, @"com.example.app", NULL, &error));
    NSMutableDictionary *badHash = [hashes mutableCopy];
    badHash[@"PartHashes"] = @{ @"Documents": @1, @"Library": @"bb" };
    WQCheck(!WQAppsSupportManifestFields(badHash, @"com.example.app", NULL, &error));
}

static void TestNumericOrdering(void)
{
    NSDate *sameTime = [NSDate dateWithTimeIntervalSinceReferenceDate:100];
    WQCheck(WQAppsSupportBackupSequence(@"2026-11-09 20.00.00") == 1);
    WQCheck(WQAppsSupportBackupSequence(@"2026-11-09 20.00.00 (9)") == 9);
    WQCheck(WQAppsSupportBackupSequence(@"2026-11-09 20.00.00 (10)") == 10);
    WQCheck(WQAppsSupportCompareBackupMetadata(sameTime, 10, @"stamp (10)",
                                                sameTime, 9, @"stamp (9)") == NSOrderedDescending);
    WQCheck(WQAppsSupportCompareBackupMetadata(sameTime, 9, @"stamp (9)",
                                                sameTime, 10, @"stamp (10)") == NSOrderedAscending);
    NSDate *newer = [NSDate dateWithTimeIntervalSinceReferenceDate:101];
    WQCheck(WQAppsSupportCompareBackupMetadata(newer, 1, @"newer",
                                                sameTime, 99, @"older") == NSOrderedDescending);
}

static void TestBundleIdentifiers(void)
{
    WQCheck(WQAppsSupportBundleIDValid(@"com.example.app"));
    WQCheck(WQAppsSupportBundleIDValid(@"com.example-app_1"));
    WQCheck(!WQAppsSupportBundleIDValid(@""));
    WQCheck(WQAppsSupportBundleIDValid(@"pinterest"));   // real one-word bundle ids
    WQCheck(WQAppsSupportBundleIDValid(@"ifengNews"));
    WQCheck(!WQAppsSupportBundleIDValid(@"ab"));
    WQCheck(!WQAppsSupportBundleIDValid(@"..."));
    WQCheck(!WQAppsSupportBundleIDValid(@"com/example"));
    WQCheck(!WQAppsSupportBundleIDValid(@"com..example"));
    WQCheck(!WQAppsSupportBundleIDValid(@".com.example"));
    WQCheck(!WQAppsSupportBundleIDValid(@"com.example."));
    WQCheck(!WQAppsSupportBundleIDValid(@"com example.app"));
    WQCheck(!WQAppsSupportBundleIDValid(@"../escape"));
}

static void TestJournalStates(void)
{
    WQCheck(WQAppsSupportJournalStateForDictionary(@{ @"State": @"Active" }) == WQAppsSupportJournalActive);
    WQCheck(WQAppsSupportJournalStateForDictionary(@{ @"State": @"Committed" }) == WQAppsSupportJournalCommitted);
    WQCheck(WQAppsSupportJournalStateForDictionary(@{ @"State": @"Other" }) == WQAppsSupportJournalUnknown);
    WQCheck(WQAppsSupportJournalStateForDictionary(@{}) == WQAppsSupportJournalUnknown);
    WQCheck(WQAppsSupportJournalStateForDictionary(nil) == WQAppsSupportJournalMissing);
    NSString *error = nil;
    WQCheck(!WQAppsSupportJournalAllowsNewRestore(WQAppsSupportJournalActive, &error) && error.length > 0);
    error = nil;
    WQCheck(!WQAppsSupportJournalAllowsNewRestore(WQAppsSupportJournalUnknown, &error) && error.length > 0);
    WQCheck(WQAppsSupportJournalAllowsNewRestore(WQAppsSupportJournalMissing, NULL));
    WQCheck(WQAppsSupportJournalAllowsNewRestore(WQAppsSupportJournalCommitted, NULL));
    // A journal that can never be recovered is not kept: it would refuse every restore.
    WQCheck(WQAppsSupportJournalFateFor(YES, NO, NO) == WQAppsSupportJournalRecover);
    WQCheck(WQAppsSupportJournalFateFor(NO, NO, NO) == WQAppsSupportJournalSetAside);
    WQCheck(WQAppsSupportJournalFateFor(NO, YES, YES) == WQAppsSupportJournalSetAside);
    WQCheck(WQAppsSupportJournalFateFor(YES, YES, NO) == WQAppsSupportJournalCloseNoContainer);
    WQCheck(WQAppsSupportJournalFateFor(YES, YES, YES) == WQAppsSupportJournalCloseNoContainer);
    WQCheck(WQAppsSupportJournalFateFor(YES, NO, YES) == WQAppsSupportJournalCloseNoSafety);
    // Only BAIJ STORE' own backups empty a part they don't hold.
    WQCheck(WQAppsSupportRestorePurgesMissingPart(@"Before restore"));
    WQCheck(WQAppsSupportRestorePurgesMissingPart(@""));
    WQCheck(WQAppsSupportRestorePurgesMissingPart(nil));
    WQCheck(!WQAppsSupportRestorePurgesMissingPart(@"Imported"));
}

static void TestTreeSignatures(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"WQAppsTree-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *src = [base stringByAppendingPathComponent:@"src"];
    NSString *dst = [base stringByAppendingPathComponent:@"dst"];
    @try {
        WQCheck([fm createDirectoryAtPath:[src stringByAppendingPathComponent:@"nested"]
              withIntermediateDirectories:YES attributes:nil error:nil]);
        NSString *file = [src stringByAppendingPathComponent:@"file"];
        WQCheck([[@"original" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:file atomically:YES]);
        WQCheck(symlink(file.fileSystemRepresentation,
                        [src stringByAppendingPathComponent:@"link"].fileSystemRepresentation) == 0);

        NSString *error = nil;
        BOOL exists = NO;
        NSString *before = WQAppsSupportTreeSignature(src, YES, &exists, &error);
        NSString *shape = WQAppsSupportTreeSignature(src, NO, &exists, &error);
        WQCheck(before.length > 0 && shape.length > 0 && exists);

        WQCheck([fm copyItemAtPath:src toPath:dst error:nil]);
        NSString *sourceAfter = WQAppsSupportTreeSignature(src, YES, &exists, &error);
        NSString *sourceShape = WQAppsSupportTreeSignature(src, NO, &exists, &error);
        NSString *destinationShape = WQAppsSupportTreeSignature(dst, NO, &exists, &error);
        WQCheck([before isEqualToString:sourceAfter]);       // source did not change
        WQCheck([sourceShape isEqualToString:destinationShape]); // copy has the same shape
        NSString *destinationIdentity = WQAppsSupportTreeSignature(dst, YES, &exists, &error);
        WQCheck(destinationIdentity && ![before isEqualToString:destinationIdentity]);

        // CR-07: unsupported special entries are left out of both variants and counted.
        NSString *fifo = [src stringByAppendingPathComponent:@"nested/pipe"];
        WQCheck(mkfifo(fifo.fileSystemRepresentation, 0600) == 0);
        NSUInteger omitted = 0;
        WQCheck([WQAppsSupportTreeSignatureOmitting(src, NO, &exists, &omitted, &error) isEqualToString:destinationShape] && omitted == 1);
        WQCheck(WQAppsSupportTreeSignatureOmitting(src, YES, &exists, &omitted, &error).length > 0 && omitted == 1);
        WQCheck(unlink(fifo.fileSystemRepresentation) == 0);

        // A source mutation after the signature was captured must be visible.
        WQCheck([[@"original plus more" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:file atomically:YES]);
        NSString *changed = WQAppsSupportTreeSignature(src, YES, &exists, &error);
        WQCheck(![before isEqualToString:changed]);
    } @finally {
        [fm removeItemAtPath:base error:nil];
    }
}


// A copy that doesn't match names each difference, by the signature's rules.
static void TestTreeShapeDifferences(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"WQAppsDiff-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *src = [base stringByAppendingPathComponent:@"src"];
    NSString *dst = [base stringByAppendingPathComponent:@"dst"];
    @try {
        WQCheck([fm createDirectoryAtPath:[src stringByAppendingPathComponent:@"Caches"] withIntermediateDirectories:YES attributes:nil error:nil]);
        NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
        WQCheck([data writeToFile:[src stringByAppendingPathComponent:@"Caches/a"] atomically:NO]);
        WQCheck([data writeToFile:[src stringByAppendingPathComponent:@"b"] atomically:NO]);
        WQCheck([fm copyItemAtPath:src toPath:dst error:nil]);
        NSUInteger total = 99;
        WQCheck(WQAppsSupportTreeShapeDifferences(src, dst, 20, &total).count == 0 && total == 0);

        WQCheck([fm removeItemAtPath:[dst stringByAppendingPathComponent:@"Caches/a"] error:nil]);
        WQCheck([[@"abcd" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[dst stringByAppendingPathComponent:@"b"] atomically:NO]);
        WQCheck(chmod([dst stringByAppendingPathComponent:@"Caches"].fileSystemRepresentation, 0700) == 0);
        WQCheck([data writeToFile:[dst stringByAppendingPathComponent:@"extra"] atomically:NO]);
        // The container metadata file is never compared.
        WQCheck([data writeToFile:[dst stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"] atomically:NO]);
        NSArray *lines = WQAppsSupportTreeShapeDifferences(src, dst, 20, &total);
        WQCheck(total == 4 && lines.count == 4);
        WQCheck([lines[0] hasPrefix:@"Caches: folder 0755 -> folder 0700"]);
        WQCheck([lines[1] hasPrefix:@"Caches/a: missing in the copy (file "]);
        WQCheck([lines[2] isEqualToString:@"b: file 0644 3 bytes -> file 0644 4 bytes"]);
        WQCheck([lines[3] hasPrefix:@"extra: only in the copy"]);
        WQCheck(WQAppsSupportTreeShapeDifferences(src, dst, 1, &total).count == 1 && total == 4);
        // The signature and the listing agree on what counts as a difference.
        NSString *error = nil;
        WQCheck(![WQAppsSupportTreeSignature(src, NO, NULL, &error) isEqualToString:WQAppsSupportTreeSignature(dst, NO, NULL, &error)]);
    } @finally {
        [fm removeItemAtPath:base error:nil];
    }
}

// Two identity maps of one tree show what was written in between.
static void TestTreeIdentityChanges(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"WQAppsIdentity-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    @try {
        WQCheck([fm createDirectoryAtPath:[base stringByAppendingPathComponent:@"Caches"] withIntermediateDirectories:YES attributes:nil error:nil]);
        NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
        WQCheck([data writeToFile:[base stringByAppendingPathComponent:@"keep"] atomically:NO]);
        WQCheck([data writeToFile:[base stringByAppendingPathComponent:@"Caches/old"] atomically:NO]);
        NSDictionary *before = WQAppsSupportTreeIdentityItems(base);
        NSUInteger total = 99;
        WQCheck(WQAppsSupportItemDifferences(before, WQAppsSupportTreeIdentityItems(base), @"removed", @"added", 10, &total).count == 0 && total == 0);
        WQCheck([fm removeItemAtPath:[base stringByAppendingPathComponent:@"Caches/old"] error:nil]);
        WQCheck([data writeToFile:[base stringByAppendingPathComponent:@"Caches/new"] atomically:NO]);
        NSArray *lines = WQAppsSupportItemDifferences(before, WQAppsSupportTreeIdentityItems(base), @"removed", @"added", 10, &total);
        // Caches itself changed (its entries), one file went, one came; "keep" didn't.
        WQCheck(total == 3 && lines.count == 3);
        WQCheck([lines[0] hasPrefix:@"Caches: folder "]);
        WQCheck([lines[1] hasPrefix:@"Caches/new: added (file 3 bytes"]);
        WQCheck([lines[2] hasPrefix:@"Caches/old: removed (file 3 bytes"]);
    } @finally {
        [fm removeItemAtPath:base error:nil];
    }
}

// Comparing a backup's recorded listing with the live data.
static void TestCompareListingWithTree(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"WQCompare-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *root = [base stringByAppendingPathComponent:@"Library"];
    void (^write)(NSString *, NSString *) = ^(NSString *relative, NSString *text) {
        NSString *path = [root stringByAppendingPathComponent:relative];
        [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path atomically:NO];
    };
    write(@"Preferences/app.plist", @"one");
    write(@"Preferences/same-size.plist", @"aaaa");
    write(@"Caches/gone.db", @"database");
    write(@"keep.txt", @"keep");
    [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"Empty"] withIntermediateDirectories:YES attributes:nil error:nil];
    symlink("keep.txt", [root stringByAppendingPathComponent:@"link"].fileSystemRepresentation);
    symlink("keep.txt", [root stringByAppendingPathComponent:@"relink"].fileSystemRepresentation);

    // The listing as a backup records it.
    NSMutableDictionary<NSString *, NSString *> *recorded = [NSMutableDictionary new];
    BOOL exists = NO;
    NSString *error = nil;
    WQCheck(WQAppsSupportTreeContentSignatureListing(root, &exists, recorded, &error) != nil && exists);
    // The per-item entry is the same one, item for item: the comparison
    // depends on the two never drifting apart.
    for (NSString *relative in recorded) {
        struct stat st;
        WQCheck(lstat([root stringByAppendingPathComponent:relative].fileSystemRepresentation, &st) == 0);
        WQCheck([WQAppsSupportItemListingEntry(root, relative, &st) isEqualToString:recorded[relative]]);
    }
    NSDictionary *same = WQAppsSupportCompareListingWithTree(recorded, root, nil, nil);
    WQCheck(same && [same[@"changed"] count] == 0 && [same[@"new"] count] == 0 &&
            [same[@"deleted"] count] == 0 && [same[@"unreadable"] count] == 0);

    // The app goes on living.
    write(@"Preferences/app.plist", @"one and more");               // other size
    write(@"Preferences/same-size.plist", @"bbbb");                 // same size, other bytes
    [fm removeItemAtPath:[root stringByAppendingPathComponent:@"Caches"] error:nil];   // a folder and its file
    write(@"Documents/new.txt", @"new");                            // a new folder and file
    unlink([root stringByAppendingPathComponent:@"relink"].fileSystemRepresentation);
    symlink("Empty", [root stringByAppendingPathComponent:@"relink"].fileSystemRepresentation);   // same length, other target
    [fm removeItemAtPath:[root stringByAppendingPathComponent:@"Empty"] error:nil];
    write(@"Empty", @"now a file");                                 // a folder became a file
    mkfifo([root stringByAppendingPathComponent:@"pipe"].fileSystemRepresentation, 0600);         // never in a backup
    write(@"secret.bin", @"keep");
    NSMutableDictionary *withSecret = [recorded mutableCopy];
    struct stat secret;
    lstat([root stringByAppendingPathComponent:@"secret.bin"].fileSystemRepresentation, &secret);
    withSecret[@"secret.bin"] = WQAppsSupportItemListingEntry(root, @"secret.bin", &secret);
    chmod([root stringByAppendingPathComponent:@"secret.bin"].fileSystemRepresentation, 0000);

    __block NSUInteger lastDone = 0, lastTotal = 0;
    NSDictionary *diff = WQAppsSupportCompareListingWithTree(withSecret, root, nil, ^(NSUInteger done, NSUInteger total) {
        lastDone = done; lastTotal = total;
    });
    WQCheck([diff[@"changed"] isEqualToArray:(@[@"Empty", @"Preferences/app.plist", @"Preferences/same-size.plist", @"relink"])]);
    WQCheck([diff[@"new"] isEqualToArray:(@[@"Documents", @"Documents/new.txt"])]);
    WQCheck([diff[@"deleted"] isEqualToArray:(@[@"Caches", @"Caches/gone.db"])]);
    // An unreadable file of the same size is unknown, not "changed" (root reads it anyway).
    if (geteuid() != 0) WQCheck([diff[@"unreadable"] isEqualToArray:(@[@"secret.bin"])]);
    WQCheck(lastTotal > 0 && lastDone == lastTotal);

    WQCheck(WQAppsSupportCompareListingWithTree(recorded, root, ^BOOL { return YES; }, nil) == nil);            // cancelled
    WQCheck(WQAppsSupportCompareListingWithTree(recorded, [base stringByAppendingPathComponent:@"none"], nil, nil) == nil);
    chmod([root stringByAppendingPathComponent:@"secret.bin"].fileSystemRepresentation, 0600);
    [fm removeItemAtPath:base error:nil];
}

// An App Group backup shared from BAIJ STORE, as Import as Backup finds it.
static void TestGroupImportRoot(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"WQGroupImportRoot-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    void (^mk)(NSString *) = ^(NSString *rel) {
        [fm createDirectoryAtPath:[base stringByAppendingPathComponent:rel] withIntermediateDirectories:YES attributes:nil error:nil];
    };
    void (^checklist)(NSString *, NSString *) = ^(NSString *rel, NSString *groupID) {
        [@{@"BundleID": groupID, @"Kind": @"AppGroup"} writeToFile:[[base stringByAppendingPathComponent:rel]
                                                                   stringByAppendingPathComponent:@".wqbackup.plist"] atomically:YES];
    };
    NSString *error = nil;
    // The backup folder itself.
    mk(@"direct/Group/Library");
    checklist(@"direct", @"group.com.example.app");
    NSString *direct = [base stringByAppendingPathComponent:@"direct"];
    WQCheck([WQAppsSupportGroupImportRoot(direct, &error) isEqualToString:direct]);
    WQCheck([WQAppsSupportImportDeclaredBundle(direct) isEqualToString:@"group.com.example.app"]);
    // Wrapped in the folder a shared ZIP unpacks to.
    mk(@"zip/group.com.example.app 2026-12-04/Group");
    mk(@"zip/__MACOSX/x/Group");
    checklist(@"zip/group.com.example.app 2026-12-04", @"group.com.example.app");
    WQCheck([WQAppsSupportGroupImportRoot([base stringByAppendingPathComponent:@"zip"], &error)
             isEqualToString:[base stringByAppendingPathComponent:@"zip/group.com.example.app 2026-12-04"]]);
    // A folder named Group without a checklist is someone's own folder; an
    // app backup is not a group backup.
    mk(@"plain/Group/files");
    error = nil;
    WQCheck(WQAppsSupportGroupImportRoot([base stringByAppendingPathComponent:@"plain"], &error) == nil && error.length);
    mk(@"app/Documents"); mk(@"app/Library");
    checklist(@"app", @"com.example.app");
    error = nil;
    WQCheck(WQAppsSupportGroupImportRoot([base stringByAppendingPathComponent:@"app"], &error) == nil && error.length);
    // And the other way round: the group's own Library is not an app's.
    error = nil;
    WQCheck(WQAppsSupportImportRoot(direct, &error) == nil && [error containsString:@"App Group"]);
    error = nil;
    WQCheck(WQAppsSupportImportRoot([base stringByAppendingPathComponent:@"zip"], &error) == nil && [error containsString:@"App Group"]);
    // Two backups side by side: the caller has to pick one.
    mk(@"two/a/Group"); mk(@"two/b/Group");
    checklist(@"two/a", @"group.com.example.app"); checklist(@"two/b", @"group.com.example.other");
    error = nil;
    WQCheck(WQAppsSupportGroupImportRoot([base stringByAppendingPathComponent:@"two"], &error) == nil);
    WQCheck([error containsString:@"a, b"]);
    // A checklist that is a folder, or a Group that is a file, is not a backup.
    mk(@"odd/.wqbackup.plist"); mk(@"odd/Group");
    WQCheck(WQAppsSupportGroupImportRoot([base stringByAppendingPathComponent:@"odd"], NULL) == nil);
    [fm removeItemAtPath:base error:nil];
}

static void TestImportRoot(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"WQImportRoot-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    void (^mk)(NSString *) = ^(NSString *rel) {
        [fm createDirectoryAtPath:[base stringByAppendingPathComponent:rel] withIntermediateDirectories:YES attributes:nil error:nil];
    };
    void (^file)(NSString *, id) = ^(NSString *rel, id plist) {
        NSString *path = [base stringByAppendingPathComponent:rel];
        [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        if ([plist isKindOfClass:NSDictionary.class]) [plist writeToFile:path atomically:YES];
        else [[@"x" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path atomically:YES];
    };
    NSString *error = nil;
    // Documents/Library directly in the picked folder.
    mk(@"direct/Documents"); mk(@"direct/tmp"); file(@"direct/.DS_Store", nil); file(@"direct/notes.txt", nil);
    NSString *direct = [base stringByAppendingPathComponent:@"direct"];
    WQCheck([WQAppsSupportImportRoot(direct, &error) isEqualToString:direct]);
    WQCheck([WQAppsSupportImportIgnored(direct) isEqualToArray:(@[@"notes.txt", @"tmp"])]);
    // Wrapped (a shared backup ZIP) with a BAIJ STORE checklist.
    mk(@"wrapped/Telegram 2026-11-11/Library");
    file(@"wrapped/Telegram 2026-11-11/.wqbackup.plist", @{@"BundleID": @"ph.telegra.Telegraph"});
    mk(@"wrapped/__MACOSX/x/Documents");
    NSString *wrapped = [base stringByAppendingPathComponent:@"wrapped/Telegram 2026-11-11"];
    WQCheck([WQAppsSupportImportRoot([base stringByAppendingPathComponent:@"wrapped"], &error) isEqualToString:wrapped]);
    WQCheck([WQAppsSupportImportDeclaredBundle(wrapped) isEqualToString:@"ph.telegra.Telegraph"]);
    WQCheck(WQAppsSupportImportIgnored(wrapped).count == 0);
    // A container copy, two levels down, identified by its metadata file.
    mk(@"deep/export/Container/Documents");
    file(@"deep/export/Container/.com.apple.mobile_container_manager.metadata.plist", @{@"MCMMetadataIdentifier": @"com.example.app"});
    NSString *deep = [base stringByAppendingPathComponent:@"deep/export/Container"];
    WQCheck([WQAppsSupportImportRoot([base stringByAppendingPathComponent:@"deep"], &error) isEqualToString:deep]);
    WQCheck([WQAppsSupportImportDeclaredBundle(deep) isEqualToString:@"com.example.app"]);
    WQCheck(WQAppsSupportImportDeclaredBundle(direct) == nil);
    // Issue #72: metadata unpacked from a ZIP carries the stand-in name and
    // still declares the app; it isn't listed as left out.
    mk(@"standin/Documents");
    file([@"standin" stringByAppendingPathComponent:kWQContainerMetadataStandIn], @{@"MCMMetadataIdentifier": @"com.example.other"});
    NSString *standin = [base stringByAppendingPathComponent:@"standin"];
    WQCheck([WQAppsSupportImportDeclaredBundle(standin) isEqualToString:@"com.example.other"]);
    WQCheck(WQAppsSupportImportIgnored(standin).count == 0);
    // CR-06: every declaration counts; conflicts and invalid IDs are visible.
    mk(@"both/Documents");
    file(@"both/.wqbackup.plist", @{@"BundleID": @"com.example.a"});
    file(@"both/.com.apple.mobile_container_manager.metadata.plist", @{@"MCMMetadataIdentifier": @"com.example.b"});
    NSString *both = [base stringByAppendingPathComponent:@"both"];
    NSString *invalid = nil;
    WQCheck([WQAppsSupportImportDeclaredBundles(both, &invalid) isEqualToArray:(@[@"com.example.a", @"com.example.b"])] && !invalid);
    mk(@"same/Documents");
    file(@"same/.wqbackup.plist", @{@"BundleID": @"com.example.a"});
    file(@"same/.com.apple.mobile_container_manager.metadata.plist", @{@"MCMMetadataIdentifier": @"com.example.a"});
    WQCheck([WQAppsSupportImportDeclaredBundles([base stringByAppendingPathComponent:@"same"], &invalid) isEqualToArray:(@[@"com.example.a"])] && !invalid);
    mk(@"bad/Documents");
    file(@"bad/.wqbackup.plist", @{@"BundleID": @"../evil"});
    file(@"bad/.com.apple.mobile_container_manager.metadata.plist", @{@"MCMMetadataIdentifier": @"com.example.b"});
    NSArray *badIDs = WQAppsSupportImportDeclaredBundles([base stringByAppendingPathComponent:@"bad"], &invalid);
    WQCheck([badIDs isEqualToArray:(@[@"com.example.b"])] && [invalid isEqualToString:@"../evil"]);
    mk(@"nonstring/Documents");
    file(@"nonstring/.wqbackup.plist", @{@"BundleID": @42});
    WQCheck(WQAppsSupportImportDeclaredBundles([base stringByAppendingPathComponent:@"nonstring"], &invalid).count == 0 && [invalid isEqualToString:@"42"]);
    WQCheck(WQAppsSupportImportDeclaredBundles(direct, &invalid).count == 0 && !invalid);
    // Two apps side by side: ambiguous.
    mk(@"two/A/Documents"); mk(@"two/B/Library");
    error = nil;
    WQCheck(WQAppsSupportImportRoot([base stringByAppendingPathComponent:@"two"], &error) == nil && [error containsString:@"A, B"]);
    // Nothing usable; a symlinked Documents doesn't count.
    mk(@"none/Pictures");
    [fm createSymbolicLinkAtPath:[base stringByAppendingPathComponent:@"none/Documents"] withDestinationPath:@"/tmp" error:nil];
    error = nil;
    WQCheck(WQAppsSupportImportRoot([base stringByAppendingPathComponent:@"none"], &error) == nil && error.length > 0);

    // An Apps Manager backup (.adbk, unpacked; issue #19). Its App Group
    // folder has a Library too and sits deeper, so it must never be chosen.
    mk(@"adbk/com.example.app/Documents"); mk(@"adbk/com.example.app/Library/Preferences");
    mk(@"adbk/com.example.app/tmp"); mk(@"adbk/com.example.app/StoreKit");
    file(@"adbk/com.example.app/.com.apple.mobile_container_manager.metadata.plist", @{@"MCMMetadataIdentifier": @"com.example.app"});
    mk(@"adbk/___groups___/group.com.example.app/Library");
    mk(@"adbk/__pasteboards__");
    file(@"adbk/Binfo.plist", (@{@"id": @"com.example.app", @"displayName": @"Example", @"date": NSDate.date}));
    file(@"adbk/__private_info", nil);
    file(@"adbk/com.example.app.plist", @{});
    NSString *adbkTop = [base stringByAppendingPathComponent:@"adbk"];
    NSString *adbkRoot = [adbkTop stringByAppendingPathComponent:@"com.example.app"];
    error = nil;
    WQCheck([WQAppsSupportImportRoot(adbkTop, &error) isEqualToString:adbkRoot]);
    WQCheck([WQAppsSupportADBKBundle(adbkTop, &invalid) isEqualToString:@"com.example.app"] && !invalid);
    WQCheck([WQAppsSupportImportDeclaredBundlesIn(adbkTop, adbkRoot, &invalid) isEqualToArray:(@[@"com.example.app"])] && !invalid);
    WQCheck([WQAppsSupportADBKDir(adbkTop, adbkRoot) isEqualToString:adbkTop]);
    WQCheck([WQAppsSupportADBKGroups(adbkTop) isEqualToArray:(@[@"group.com.example.app"])]);
    WQCheck(WQAppsSupportADBKHasKeychain(adbkTop));
    WQCheck([WQAppsSupportImportIgnored(adbkRoot) isEqualToArray:(@[@"StoreKit", @"tmp"])]);
    // Binfo.plist naming another app than the container metadata: both count.
    mk(@"adbk-other/com.example.app/Documents");
    file(@"adbk-other/com.example.app/.com.apple.mobile_container_manager.metadata.plist", @{@"MCMMetadataIdentifier": @"com.example.app"});
    file(@"adbk-other/Binfo.plist", @{@"id": @"com.example.other"});
    mk(@"adbk-other/com.example.other/Library");
    NSString *otherTop = [base stringByAppendingPathComponent:@"adbk-other"];
    NSString *otherRoot = WQAppsSupportImportRoot(otherTop, &error);
    WQCheck([otherRoot isEqualToString:[otherTop stringByAppendingPathComponent:@"com.example.other"]]);
    WQCheck([WQAppsSupportImportDeclaredBundlesIn(otherTop, [otherTop stringByAppendingPathComponent:@"com.example.app"], &invalid)
             isEqualToArray:(@[@"com.example.app", @"com.example.other"])] && !invalid);
    // The named folder has no Documents/Library: refused, not the App Group's Library.
    mk(@"adbk-empty/com.example.app/tmp");
    mk(@"adbk-empty/___groups___/group.com.example.app/Library");
    file(@"adbk-empty/Binfo.plist", @{@"id": @"com.example.app"});
    error = nil;
    WQCheck(WQAppsSupportImportRoot([base stringByAppendingPathComponent:@"adbk-empty"], &error) == nil &&
            [error containsString:@"com.example.app"]);
    // An invalid id is never used as a folder name and is reported.
    mk(@"adbk-bad/data/Documents");
    file(@"adbk-bad/Binfo.plist", @{@"id": @"../evil"});
    NSString *badTop = [base stringByAppendingPathComponent:@"adbk-bad"];
    NSString *badRoot = WQAppsSupportImportRoot(badTop, &error);
    WQCheck([badRoot isEqualToString:[badTop stringByAppendingPathComponent:@"data"]]);
    WQCheck(WQAppsSupportImportDeclaredBundlesIn(badTop, badRoot, &invalid).count == 0 && [invalid isEqualToString:@"../evil"]);
    // Other imports: no Apps Manager data, same declarations as before.
    WQCheck(WQAppsSupportADBKDir([base stringByAppendingPathComponent:@"deep"], deep) == nil);
    WQCheck(WQAppsSupportADBKDir(direct, direct) == nil);
    WQCheck([WQAppsSupportImportDeclaredBundlesIn([base stringByAppendingPathComponent:@"deep"], deep, &invalid)
             isEqualToArray:(@[@"com.example.app"])] && !invalid);
    [fm removeItemAtPath:base error:nil];
}

static void TestContentListing(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"WQAppsListing-%@", NSUUID.UUID.UUIDString]];
    NSString *part = [base stringByAppendingPathComponent:@"Library"];
    void (^write)(NSString *, NSString *) = ^(NSString *relative, NSString *text) {
        NSString *path = [part stringByAppendingPathComponent:relative];
        [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path atomically:NO];
    };
    write(@"Preferences/app.plist", @"prefs");
    write(@"Caches/a.db", @"aaaa");
    write(@"Caches/b.db", @"bbbb");
    write(@"Caches/c.db", @"cccc");

    BOOL exists = NO;
    NSString *error = nil;
    NSMutableDictionary *before = [NSMutableDictionary new];
    NSString *plain = WQAppsSupportTreeContentSignature(part, &exists, &error);
    NSString *listed = WQAppsSupportTreeContentSignatureListing(part, &exists, before, &error);
    // Recording a listing never changes the part digest stored in manifests.
    WQCheck(plain && [plain isEqualToString:listed]);
    WQCheck(before.count == 6);
    WQCheck([before[@"Caches/a.db"] hasPrefix:@"f 4 "]);
    WQCheck([before[@"Caches"] hasPrefix:@"d "]);
    NSDictionary *same = WQAppsSupportListingDiff(before, before);
    WQCheck([same[@"added"] count] == 0 && [same[@"removed"] count] == 0 && [same[@"changed"] count] == 0);

    write(@"Caches/a.db", @"aaab");                 // same size, other bytes
    [fm removeItemAtPath:[part stringByAppendingPathComponent:@"Caches/b.db"] error:nil];
    write(@"Caches/new/d.db", @"d");
    NSMutableDictionary *after = [NSMutableDictionary new];
    NSString *edited = WQAppsSupportTreeContentSignatureListing(part, &exists, after, &error);
    WQCheck(edited && ![edited isEqualToString:plain]);
    NSDictionary *diff = WQAppsSupportListingDiff(before, after);
    WQCheck([diff[@"changed"] isEqualToArray:@[@"Caches/a.db"]]);   // Caches itself is left out
    WQCheck([diff[@"removed"] isEqualToArray:@[@"Caches/b.db"]]);
    BOOL addedBoth = [diff[@"added"] isEqualToArray:(@[@"Caches/new", @"Caches/new/d.db"])];
    WQCheck(addedBoth);

    NSString *summary = WQAppsSupportListingDiffSummary(diff, @"Library", 2);
    WQCheck([summary isEqualToString:@"Library: 1 changed, 1 removed, 2 added "
                                     @"(Library/Caches/a.db changed, Library/Caches/b.db removed, and 2 more)"]);
    // A directory that changed on its own (here: its mode) is still named.
    NSDictionary *modeOnly = WQAppsSupportListingDiff(@{ @"Caches": @"d 96 00" }, @{ @"Caches": @"d 96 11" });
    WQCheck([modeOnly[@"changed"] isEqualToArray:@[@"Caches"]]);
    WQCheck([WQAppsSupportListingDiffSummary(@{}, @"Library", 3) hasPrefix:@"Library: no file differs"]);
    [fm removeItemAtPath:base error:nil];
}

static void TestAppGroups(void)
{
    WQCheck(WQAppsSupportIsGroupID(@"group.net.whatsapp.WhatsApp.shared"));
    WQCheck(!WQAppsSupportIsGroupID(@"net.whatsapp.WhatsApp"));
    WQCheck(!WQAppsSupportIsGroupID(@"group."));
    WQCheck(!WQAppsSupportIsGroupID(@"group.../x"));
    WQCheck([WQAppsSupportBackupParts(@"group.com.example") isEqualToArray:@[@"Group"]]);
    WQCheck([WQAppsSupportBackupParts(@"com.example.app") isEqualToArray:(@[@"Documents", @"Library"])]);

    // The name ties a group to its app; a shared developer prefix is weaker,
    // and Apple's own prefix ties nothing together.
    WQCheck(WQAppsSupportGroupRelation(@"group.net.whatsapp.WhatsApp.shared", @"net.whatsapp.WhatsApp") == 2);
    WQCheck(WQAppsSupportGroupRelation(@"group.ph.telegra.Telegraph", @"ph.telegra.Telegraph") == 2);
    WQCheck(WQAppsSupportGroupRelation(@"group.com.Example", @"com.example.app") == 2);
    WQCheck(WQAppsSupportGroupRelation(@"group.com.google.common", @"com.google.Translate") == 1);
    WQCheck(WQAppsSupportGroupRelation(@"group.com.apple.notes", @"com.apple.mobilesafari") == 0);
    WQCheck(WQAppsSupportGroupRelation(@"group.org.other.app", @"com.example.app") == 0);
    WQCheck(WQAppsSupportGroupRelation(@"com.example.app", @"com.example.app") == 0);

    // A group backup has exactly the Group part and says it is one; an app
    // backup can't claim to be a group's, and the reverse.
    NSString *error = nil;
    NSArray *parts = nil;
    NSDictionary *group = @{ @"Complete": @YES, @"Format": @1, @"BundleID": @"group.com.example",
                             @"Created": [NSDate dateWithTimeIntervalSinceReferenceDate:100],
                             @"Parts": @[@"Group"], @"PartHashes": @{ @"Group": @"aa" }, @"Kind": @"AppGroup" };
    WQCheck(WQAppsSupportManifestFields(group, @"group.com.example", &parts, &error));
    WQCheck([parts isEqualToArray:@[@"Group"]]);
    NSMutableDictionary *noKind = [group mutableCopy];
    [noKind removeObjectForKey:@"Kind"];
    WQCheck(!WQAppsSupportManifestFields(noKind, @"group.com.example", NULL, &error));
    NSMutableDictionary *appParts = [group mutableCopy];
    appParts[@"Parts"] = @[@"Documents"];
    appParts[@"PartHashes"] = @{ @"Documents": @"aa" };
    WQCheck(!WQAppsSupportManifestFields(appParts, @"group.com.example", NULL, &error));
    NSMutableDictionary *appClaimsGroup = [WQBaseManifest() mutableCopy];
    appClaimsGroup[@"Kind"] = @"AppGroup";
    WQCheck(!WQAppsSupportManifestFields(appClaimsGroup, @"com.example.app", NULL, &error));
    NSMutableDictionary *appWithGroupPart = [WQBaseManifest() mutableCopy];
    appWithGroupPart[@"Parts"] = @[@"Group"];
    WQCheck(!WQAppsSupportManifestFields(appWithGroupPart, @"com.example.app", NULL, &error));

    // A container's metadata file at the top of a tree is iOS's: it is not
    // part of the hashes, so a group folder and its backup compare equal.
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"WQAppGroupTests-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *live = [base stringByAppendingPathComponent:@"live"], *copy = [base stringByAppendingPathComponent:@"copy"];
    for (NSString *dir in @[live, copy]) {
        WQCheck([fm createDirectoryAtPath:[dir stringByAppendingPathComponent:@"Library"] withIntermediateDirectories:YES attributes:nil error:nil]);
        WQCheck([[@"chat" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[dir stringByAppendingPathComponent:@"ChatStorage.sqlite"] atomically:YES]);
    }
    WQCheck([[@"meta" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[live stringByAppendingPathComponent:kWQContainerMetadataName] atomically:YES]);
    BOOL exists = NO;
    NSString *liveContent = WQAppsSupportTreeContentSignature(live, &exists, &error);
    NSString *copyContent = WQAppsSupportTreeContentSignature(copy, &exists, &error);
    WQCheck(liveContent && [liveContent isEqualToString:copyContent]);
    WQCheck([WQAppsSupportTreeSignature(live, NO, &exists, &error) isEqualToString:WQAppsSupportTreeSignature(copy, NO, &exists, &error)]);
    // Deeper down, a file with that name is ordinary content.
    WQCheck([[@"meta" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[[live stringByAppendingPathComponent:@"Library"] stringByAppendingPathComponent:kWQContainerMetadataName] atomically:YES]);
    WQCheck(![WQAppsSupportTreeContentSignature(live, &exists, &error) isEqualToString:copyContent]);
    [fm removeItemAtPath:base error:nil];
}

int main(void)
{
    @autoreleasepool {
        TestManifestTypes();
        TestNumericOrdering();
        TestBundleIdentifiers();
        TestJournalStates();
        TestTreeSignatures();
        TestTreeShapeDifferences();
        TestTreeIdentityChanges();
        TestContentListing();
        TestImportRoot();
        TestGroupImportRoot();
        TestCompareListingWithTree();
        TestAppGroups();
        if (failures) {
            fprintf(stderr, "%d Apps regression check(s) failed\n", failures);
            return 1;
        }
        puts("All Apps manifest/order/tree regression tests passed.");
    }
    return 0;
}

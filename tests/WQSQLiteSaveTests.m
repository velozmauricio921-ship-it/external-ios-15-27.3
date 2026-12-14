// Saving an edited copy back over a WAL database on the host: the app's
// pending WAL changes and the edit must both survive. An interrupted save
// must leave the old database readable, and stale sources must be refused.
#define WQ_ACCESS_TESTING 1
#import "../WQAccess.m"
#import "../WQSQLiteSave.m"
#include <stdlib.h>
#include <sys/wait.h>
SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator) { (void)allocator; return NULL; }
CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error)
{ (void)task; (void)entitlement; (void)error; return NULL; }

static void check(BOOL ok, NSString *name)
{
    if (!ok) { fprintf(stderr, "FAIL: %s\n", name.UTF8String); exit(1); }
    printf("PASS: %s\n", name.UTF8String);
}

static void exec(sqlite3 *db, const char *sql)
{
    char *err = NULL;
    if (sqlite3_exec(db, sql, NULL, NULL, &err) != SQLITE_OK) { fprintf(stderr, "sql: %s: %s\n", sql, err); exit(1); }
}

// An "app" database in WAL mode whose last rows are only in the -wal file,
// as when the app is killed.
static void makeAppDB(NSString *path)
{
    sqlite3 *db = NULL;
    check(sqlite3_open(path.fileSystemRepresentation, &db) == SQLITE_OK, @"create app database");
    exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;"
             "CREATE TABLE notes(id INTEGER PRIMARY KEY, text TEXT);"
             "INSERT INTO notes(text) VALUES ('one'),('two');");
    exec(db, "PRAGMA wal_checkpoint(TRUNCATE)");
    exec(db, "INSERT INTO notes(text) VALUES ('three, only in the WAL')");
    sqlite3_db_config(db, SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, 1, NULL);
    sqlite3_close(db);
}

static NSArray<NSString *> *textsOpened(NSString *path, int flags)
{
    sqlite3 *db = NULL;
    NSMutableArray *out = [NSMutableArray new];
    if (sqlite3_open_v2(path.fileSystemRepresentation, &db, flags, NULL) != SQLITE_OK) return out;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, "SELECT text FROM notes ORDER BY id", -1, &stmt, NULL) == SQLITE_OK)
        while (sqlite3_step(stmt) == SQLITE_ROW) [out addObject:@((const char *)sqlite3_column_text(stmt, 0))];
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return out;
}

static NSArray<NSString *> *texts(NSString *path) { return textsOpened(path, SQLITE_OPEN_READONLY); }
// A restored database opened the way the app would (it may need to create
// its -wal/-shm).
static NSArray<NSString *> *restoredTexts(NSString *path) { return textsOpened(path, SQLITE_OPEN_READWRITE); }

static unsigned long long sizeOf(NSString *path)
{
    struct stat st;
    return stat(path.fileSystemRepresentation, &st) == 0 ? (unsigned long long)st.st_size : 0;
}

// The viewer's copy: main + -wal into a private folder, opened read-write.
static sqlite3 *openCopy(NSString *original, NSString *copy)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtPath:copy error:nil];
    [fm removeItemAtPath:[copy stringByAppendingString:@"-wal"] error:nil];
    [fm removeItemAtPath:[copy stringByAppendingString:@"-shm"] error:nil];
    check([fm copyItemAtPath:original toPath:copy error:nil], @"copy main file");
    NSString *wal = [original stringByAppendingString:@"-wal"];
    if (sizeOf(wal)) check([fm copyItemAtPath:wal toPath:[copy stringByAppendingString:@"-wal"] error:nil], @"copy -wal");
    sqlite3 *db = NULL;
    check(sqlite3_open_v2(copy.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE, NULL) == SQLITE_OK, @"open copy");
    return db;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        if (argc == 4) {
            NSString *app = @(argv[1]), *copy = @(argv[2]);
            wq_test_backup_root = @(argv[3]);
            sqlite3 *db = openCopy(app, copy);
            exec(db, "CREATE TABLE large(payload); INSERT INTO large VALUES (zeroblob(2097152));");
            wq_test_stream_hook = ^(NSString *stage, NSString *__unused path) {
                if ([stage isEqualToString:@"sqliteBackupInProgress"]) _exit(42);
            };
            wq_sqlite_save(db, app, wq_sqlite_source_state(app), NULL, NULL, NULL);
            return 1;
        }
        NSString *base = [WQCanonicalVarPath(NSTemporaryDirectory().stringByResolvingSymlinksInPath) stringByAppendingPathComponent:
                          [@"WQSQLiteSaveTests-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        check([fm createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:nil], @"fixture folder");
        wq_test_backup_root = [base stringByAppendingPathComponent:@"Backups"];
        wq_test_app_backup_root = [base stringByAppendingPathComponent:@"AppBackups"];
        NSString *app = [base stringByAppendingPathComponent:@"app.sqlite"];
        NSString *copy = [base stringByAppendingPathComponent:@"copy/db.sqlite"];
        [fm createDirectoryAtPath:copy.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];

        makeAppDB(app);
        check(sizeOf([app stringByAppendingString:@"-wal"]) > 0, @"app has pending WAL frames");
        NSDictionary *state = wq_sqlite_source_state(app);
        check(state != nil && state[@"wal"] != NSNull.null, @"state records main and -wal");
        struct stat before;
        check(stat(app.fileSystemRepresentation, &before) == 0, @"stat app database");

        sqlite3 *db = openCopy(app, copy);
        exec(db, "UPDATE notes SET text='TWO (edited)' WHERE id=2; DELETE FROM notes WHERE id=1;");
        NSDictionary *after = nil;
        NSString *unit = nil, *error = nil;
        check(wq_sqlite_save(db, app, state, &after, &unit, &error), [@"save succeeds " stringByAppendingString:error ?: @""]);
        check([texts(app) isEqualToArray:@[@"TWO (edited)", @"three, only in the WAL"]], @"edit and the app's WAL-only row are both in the saved database");
        struct stat saved;
        check(stat(app.fileSystemRepresentation, &saved) == 0 && saved.st_ino == before.st_ino, @"database written in place (same inode)");
        check(unit.length && [fm fileExistsAtPath:unit], @"previous database kept in Backups");
        check([[fm contentsOfDirectoryAtPath:wq_test_backup_root error:nil] isEqualToArray:@[unit.lastPathComponent]],
              @"one Backups unit for the save (no stray main-only units)");
        // Restore the returned unit somewhere disposable: every row that was
        // committed before the save, including the WAL-only one, is there.
        NSString *backedMain = [unit stringByAppendingString:app];
        check([fm fileExistsAtPath:backedMain], @"unit holds the database under its original path");
        check([fm fileExistsAtPath:[backedMain stringByAppendingString:@"-wal"]] &&
              sizeOf([backedMain stringByAppendingString:@"-wal"]) == 0, @"unit holds an empty -wal beside it");
        NSString *restored = [base stringByAppendingPathComponent:@"restored/app.sqlite"];
        [fm createDirectoryAtPath:restored.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        check([fm copyItemAtPath:backedMain toPath:restored error:nil], @"restore the unit's main file alone");
        check([restoredTexts(restored) isEqualToArray:@[@"one", @"two", @"three, only in the WAL"]],
              @"restored backup has all pre-save rows, including the WAL-only one");
        // Restoring the whole unit over a live database with newer WAL frames.
        NSString *restored2 = [base stringByAppendingPathComponent:@"restored2/app.sqlite"];
        [fm createDirectoryAtPath:restored2.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        check([fm copyItemAtPath:backedMain toPath:restored2 error:nil] &&
              [fm copyItemAtPath:[backedMain stringByAppendingString:@"-wal"] toPath:[restored2 stringByAppendingString:@"-wal"] error:nil],
              @"restore the whole unit");
        check([restoredTexts(restored2) isEqualToArray:@[@"one", @"two", @"three, only in the WAL"]], @"whole-unit restore has all pre-save rows");
        // DR-02: restore only the backed-up main file over a live database
        // whose -wal holds newer frames, the way the file browser does.
        NSString *live = [base stringByAppendingPathComponent:@"live/app.sqlite"];
        [fm createDirectoryAtPath:live.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        makeAppDB(live);
        {
            sqlite3 *ldb = NULL;
            check(sqlite3_open(live.fileSystemRepresentation, &ldb) == SQLITE_OK, @"open live database");
            exec(ldb, "PRAGMA wal_autocheckpoint=0; INSERT INTO notes(text) VALUES ('four, newer than the backup')");
            sqlite3_db_config(ldb, SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, 1, NULL);
            sqlite3_close(ldb);
        }
        check(sizeOf([live stringByAppendingString:@"-wal"]) > 0, @"live database has newer WAL frames");
        NSString *restoreError = nil, *mainUnit = nil;
        check(wq_write_from_file_with_backup(live, backedMain, &mainUnit, &restoreError), @"write the backup's main file back");
        NSMutableArray *sideUnits = [NSMutableArray new];
        check(wq_sqlite_restore_sidecars(live, backedMain, sideUnits, &restoreError),
              [@"sidecars handled " stringByAppendingString:restoreError ?: @""]);
        check(sizeOf([live stringByAppendingString:@"-wal"]) == 0, @"live -wal replaced by the backup's empty one");
        check(sideUnits.count >= 1, @"the newer -wal is kept in Backups");
        check([restoredTexts(live) isEqualToArray:@[@"one", @"two", @"three, only in the WAL"]],
              @"restored database has the backup's rows, not the newer WAL's");
        NSString *plain = [base stringByAppendingPathComponent:@"plain.txt"];
        [@"x" writeToFile:plain atomically:NO encoding:NSUTF8StringEncoding error:nil];
        [@"y" writeToFile:[plain stringByAppendingString:@"-wal"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
        check(wq_sqlite_restore_sidecars(plain, plain, nil, NULL) && sizeOf([plain stringByAppendingString:@"-wal"]) == 1,
              @"files that aren't SQLite databases keep their -wal namesakes");
        // A backup whose -wal holds committed rows (database and -wal deleted
        // together), restored over a database with an empty live -wal: the
        // saved -wal comes back too, as when no live -wal exists.
        for (NSNumber *liveWal in @[@NO, @YES]) {
            NSString *sub = liveWal.boolValue ? @"emptywal" : @"nowal";
            NSString *saved = [base stringByAppendingPathComponent:[sub stringByAppendingString:@"-saved/app.sqlite"]];
            NSString *target = [base stringByAppendingPathComponent:[sub stringByAppendingString:@"/app.sqlite"]];
            [fm createDirectoryAtPath:saved.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            [fm createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            makeAppDB(saved);
            check(sizeOf([saved stringByAppendingString:@"-wal"]) > 0, @"saved -wal holds rows");
            check([fm copyItemAtPath:saved toPath:target error:nil], @"main file restored");
            if (liveWal.boolValue) [fm createFileAtPath:[target stringByAppendingString:@"-wal"] contents:[NSData data] attributes:nil];
            NSString *sideError = nil;
            check(wq_sqlite_restore_sidecars(target, saved, [NSMutableArray new], &sideError),
                  [NSString stringWithFormat:@"%@: sidecars restored %@", sub, sideError ?: @""]);
            check([restoredTexts(target) isEqualToArray:@[@"one", @"two", @"three, only in the WAL"]],
                  [sub stringByAppendingString:@": restored database has the saved -wal's rows"]);
        }
        check(after && ![after isEqualToDictionary:state], @"new state returned for the next save");

        // A second edit saves against the new state.
        exec(db, "INSERT INTO notes(text) VALUES ('four')");
        check(wq_sqlite_save(db, app, after, &after, NULL, &error), @"second save succeeds");
        check([texts(app).lastObject isEqualToString:@"four"], @"second edit saved");

        // The app wrote meanwhile: refuse, change nothing.
        sqlite3 *appDB = NULL;
        sqlite3_open(app.fileSystemRepresentation, &appDB);
        exec(appDB, "INSERT INTO notes(text) VALUES ('from the app')");
        sqlite3_close(appDB);
        NSArray *appRows = texts(app);
        exec(db, "INSERT INTO notes(text) VALUES ('stale edit')");
        check(!wq_sqlite_save(db, app, after, NULL, NULL, &error) && [texts(app) isEqualToArray:appRows],
              @"save refused after the app changed the database");
        sqlite3_close(db);

        // A hot rollback journal: refuse.
        NSDictionary *fresh = wq_sqlite_source_state(app);
        db = openCopy(app, copy);
        NSString *journal = [app stringByAppendingString:@"-journal"];
        [@"unfinished" writeToFile:journal atomically:YES encoding:NSUTF8StringEncoding error:nil];
        check(!wq_sqlite_save(db, app, fresh, NULL, NULL, &error) && [error containsString:@"-journal"], @"hot journal refused");
        [fm removeItemAtPath:journal error:nil];
        check(wq_sqlite_save(db, app, fresh, NULL, NULL, &error), @"saves once the journal is gone");
        sqlite3_close(db);

        // The saved database is sound for the app.
        sqlite3_open(app.fileSystemRepresentation, &appDB);
        sqlite3_stmt *stmt = NULL;
        sqlite3_prepare_v2(appDB, "PRAGMA integrity_check", -1, &stmt, NULL);
        BOOL ok = sqlite3_step(stmt) == SQLITE_ROW && strcmp((const char *)sqlite3_column_text(stmt, 0), "ok") == 0;
        sqlite3_finalize(stmt);
        sqlite3_close(appDB);
        check(ok, @"app database passes integrity_check");

        // Kill a separate saver after the first batch of pages. Reopening the
        // app database directly must see the old committed state, including WAL rows.
        NSString *interrupted = [base stringByAppendingPathComponent:@"interrupted.sqlite"];
        makeAppDB(interrupted);
        NSString *crashBackups = [base stringByAppendingPathComponent:@"CrashBackups"];
        const char *appArg = interrupted.fileSystemRepresentation;
        const char *copyArg = copy.fileSystemRepresentation;
        const char *backupArg = crashBackups.fileSystemRepresentation;
        pid_t child = fork();
        check(child >= 0, @"fork interrupted-save fixture");
        if (child == 0) {
            execl(argv[0], argv[0], appArg, copyArg, backupArg, (char *)NULL);
            _exit(127);
        }
        int status = 0;
        check(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 42,
              @"saver terminated during the SQLite transaction");
        check([restoredTexts(interrupted) isEqualToArray:@[@"one", @"two", @"three, only in the WAL"]],
              @"target app can reopen the old database with all committed rows after interruption");

        [fm removeItemAtPath:base error:nil];
        puts("All SQLite save tests passed.");
    }
    return 0;
}

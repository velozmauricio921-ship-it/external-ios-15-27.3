// The crash recorder, with real crashes: the test runs itself again as a
// child that installs the recorder and then dies in the named way.
#import "../WQCrash.h"
#include <signal.h>
#include <stdlib.h>
#include <sys/resource.h>

static void check(BOOL ok, NSString *name)
{
    if (!ok) { fprintf(stderr, "FAIL: %s\n", name.UTF8String); exit(1); }
    printf("PASS: %s\n", name.UTF8String);
}

static BOOL gPreviousExceptionHandlerRan;
static void previous_exception_handler(NSException *__unused exception) { gPreviousExceptionHandlerRan = YES; }

static void previous_signal_handler(int __unused signal)
{
    // Proof for the parent that the handler from before still ran.
    const char *marker = getenv("WQ_CRASH_TEST_MARKER");
    if (marker) fclose(fopen(marker, "w"));
    _exit(41);
}

static int child(NSString *mode, NSString *dir)
{
    // No core files or system crash dialogs for the deliberate crashes.
    struct rlimit none = { 0, 0 };
    setrlimit(RLIMIT_CORE, &none);
    if ([mode isEqualToString:@"chained-signal"]) signal(SIGSEGV, previous_signal_handler);
    if ([mode isEqualToString:@"chained-exception"]) NSSetUncaughtExceptionHandler(previous_exception_handler);
    wq_crash_install(dir, @"Test App 1.2 (34)\nTest Device", ^NSString *{ return @"log line one\nlog line two"; });
    if ([mode isEqualToString:@"clean"]) return 0;
    if ([mode isEqualToString:@"exception"]) {
        [NSException raise:@"WQTestException" format:@"row %d is out of range", 7];
    } else if ([mode isEqualToString:@"chained-exception"]) {
        @try {
            [NSException raise:@"WQTestException" format:@"chained"];
        } @catch (NSException *exception) {
            // As the runtime would for an uncaught one, without ending in abort().
            NSGetUncaughtExceptionHandler()(exception);
        }
        return gPreviousExceptionHandlerRan ? 42 : 1;
    } else if ([mode isEqualToString:@"segv"] || [mode isEqualToString:@"chained-signal"]) {
        raise(SIGSEGV);
    } else if ([mode isEqualToString:@"abort"]) {
        abort();
    }
    return 3;   // the crash did not end the process
}

// Runs the child and returns how it ended: its exit status, or 1000 + the
// signal that killed it.
static int run(NSString *mode, NSString *dir, NSString *marker)
{
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]];
    task.arguments = @[mode, dir];
    NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
    if (marker) environment[@"WQ_CRASH_TEST_MARKER"] = marker;
    task.environment = environment;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    check([task launchAndReturnError:nil], [@"launch child: " stringByAppendingString:mode]);
    [task waitUntilExit];
    return task.terminationReason == NSTaskTerminationReasonUncaughtSignal ? 1000 + task.terminationStatus : task.terminationStatus;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc > 2) return child(@(argv[1]), @(argv[2]));

        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"wq-crash-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        NSString *last = [dir stringByAppendingPathComponent:@"last-crash.txt"];

        check(wq_crash_take_report(dir) == nil, @"no report before the first run");

        check(run(@"clean", dir, nil) == 0, @"a clean run exits normally");
        check([fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"crash-pending.txt"]], @"the recorder made its folder and file");
        check(wq_crash_take_report(dir) == nil, @"a clean run leaves no report");
        check(![fm fileExistsAtPath:last], @"a clean run keeps no last-crash file");

        check(run(@"exception", dir, nil) == 1000 + SIGABRT, @"an uncaught exception still ends the process with SIGABRT");
        NSString *report = wq_crash_take_report(dir);
        check([report hasPrefix:@"Test App 1.2 (34)\nTest Device\nCode loaded at 0x"], @"the report starts with the header and load address");
        check([report containsString:@"Uncaught exception WQTestException: row 7 is out of range"], @"the report names the exception and its reason");
        check([report containsString:@"Stack where it was raised:"] && [report containsString:@"child"], @"the report has the raising stack");
        check([report containsString:@"Log before the crash:\nlog line one\nlog line two"], @"the report ends with the recent log");
        check(![report containsString:@"Crashed with SIGABRT"], @"the abort after an exception adds no second report");
        check([fm fileExistsAtPath:last], @"the taken report is kept as last-crash.txt");
        check(wq_crash_take_report(dir) == nil, @"a report is returned once");

        check(run(@"segv", dir, nil) == 1000 + SIGSEGV, @"a fatal signal still ends the process with that signal");
        report = wq_crash_take_report(dir);
        check([report containsString:@"Crashed with SIGSEGV"], @"the report names the signal");
        check([report containsString:@"Stack of the crashed thread:"] && [report containsString:@"0x"], @"the report has a stack");
        check(![report containsString:@"WQTestException"], @"an earlier report is not mixed into the next");

        check(run(@"abort", dir, nil) == 1000 + SIGABRT, @"abort() ends the process with SIGABRT");
        check([wq_crash_take_report(dir) containsString:@"Crashed with SIGABRT"], @"abort() is reported");

        check(run(@"clean", dir, nil) == 0 && wq_crash_take_report(dir) == nil, @"a clean run after crashes leaves no report");

        NSString *marker = [dir stringByAppendingPathComponent:@"previous-handler-ran"];
        check(run(@"chained-signal", dir, marker) == 41, @"a signal handler installed before still runs");
        check([fm fileExistsAtPath:marker], @"the earlier signal handler left its marker");
        check([wq_crash_take_report(dir) containsString:@"Crashed with SIGSEGV"], @"and the crash was recorded first");

        check(run(@"chained-exception", dir, nil) == 42, @"an exception handler installed before still runs");
        check([wq_crash_take_report(dir) containsString:@"Uncaught exception WQTestException: chained"], @"and the exception was recorded first");

        // A report far larger than anything real is cut, not refused.
        NSMutableData *huge = [NSMutableData dataWithLength:400 * 1024];
        memset(huge.mutableBytes, 'x', huge.length);
        [huge writeToFile:[dir stringByAppendingPathComponent:@"crash-pending.txt"] atomically:YES];
        check(wq_crash_take_report(dir).length == 256 * 1024, @"an oversized report is cut to the limit");

        [fm removeItemAtPath:dir error:nil];
        printf("All crash recorder tests passed.\n");
    }
    return 0;
}

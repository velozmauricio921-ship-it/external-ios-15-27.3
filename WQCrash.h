// Crash recorder: an uncaught exception or a fatal signal leaves a short
// report in a file, which the next launch puts into the Log. iOS keeps its own
// crash reports, but few people find them, and a report in the Log arrives
// with the bug report.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The report the previous run left in `dir`, or nil when it ended normally.
// The report is taken: it is kept as last-crash.txt in `dir` and not returned
// again. Call it before wq_crash_install.
NSString *_Nullable wq_crash_take_report(NSString *dir);

// Starts recording into `dir` (created when missing). `header` is written at
// the top of a report (version, device). `recentLog` (optional) supplies the
// end of the Log for an uncaught exception; it is not called for a signal.
// Handlers that were installed before (a host app's, when BAIJ STORE runs inside
// one) still run afterwards.
void wq_crash_install(NSString *dir, NSString *header, NSString *_Nullable (^_Nullable recentLog)(void));

NS_ASSUME_NONNULL_END

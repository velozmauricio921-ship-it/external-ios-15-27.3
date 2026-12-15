#import "WQCrash.h"
#import <fcntl.h>
#import <mach-o/dyld.h>
#import <signal.h>
#import <stdatomic.h>
#import <string.h>
#import <unistd.h>

// The file a running process writes into. It exists, empty, for the whole
// run: a signal handler may not create files. An empty one means no crash.
static NSString *const kWQCrashPending = @"crash-pending.txt";
static NSString *const kWQCrashLast = @"last-crash.txt";
static const NSUInteger kWQCrashMaxReport = 256 * 1024;

static int gCrashFD = -1;
static _Atomic int gCrashWritten;        // 1 once a report is in the file
static NSUncaughtExceptionHandler *gPreviousExceptionHandler;
static NSString *_Nullable (^gRecentLog)(void);
static char gCrashHeader[1024];          // preformatted: a signal handler can't format
static size_t gCrashHeaderLength;

static const int kWQCrashSignals[] = { SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP };
enum { kWQCrashSignalCount = sizeof(kWQCrashSignals) / sizeof(kWQCrashSignals[0]) };
static struct sigaction gPreviousActions[kWQCrashSignalCount];

NSString *wq_crash_take_report(NSString *dir)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *pending = [dir stringByAppendingPathComponent:kWQCrashPending];
    NSDictionary *attributes = [fm attributesOfItemAtPath:pending error:nil];
    if (![attributes[NSFileType] isEqual:NSFileTypeRegular] || !attributes.fileSize) return nil;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:pending];
    NSData *data = [handle readDataOfLength:kWQCrashMaxReport];
    [handle closeFile];
    NSString *last = [dir stringByAppendingPathComponent:kWQCrashLast];
    [fm removeItemAtPath:last error:nil];
    if (![fm moveItemAtPath:pending toPath:last error:nil]) [fm removeItemAtPath:pending error:nil];
    if (!data.length) return nil;
    // A report cut off in the middle of a character is still worth showing.
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

#pragma mark - Writing from a signal handler

// Only write(2), plain memory and the signal context here: no malloc, no
// locks, no Objective-C. backtrace() is not async-signal-safe, so the PC/LR
// and frame/stack pointers are taken from the signal context instead.
static void wq_crash_write(const char *text)
{
    size_t left = strlen(text);
    while (left > 0) {
        ssize_t n = write(gCrashFD, text, left);
        if (n <= 0) return;
        text += n;
        left -= (size_t)n;
    }
}

static void wq_crash_write_hex(uintptr_t value)
{
    char buffer[2 + sizeof(uintptr_t) * 2 + 1];
    size_t at = sizeof(buffer) - 1;
    buffer[at] = 0;
    do {
        buffer[--at] = "0123456789abcdef"[value & 0xf];
        value >>= 4;
    } while (value && at > 2);
    buffer[--at] = 'x';
    buffer[--at] = '0';
    wq_crash_write(buffer + at);
}

static const char *wq_crash_signal_name(int signal)
{
    switch (signal) {
        case SIGABRT: return "SIGABRT";
        case SIGSEGV: return "SIGSEGV";
        case SIGBUS:  return "SIGBUS";
        case SIGILL:  return "SIGILL";
        case SIGFPE:  return "SIGFPE";
        case SIGTRAP: return "SIGTRAP";
        default:      return "signal";
    }
}

static void wq_crash_restore_signals(void)
{
    for (int i = 0; i < kWQCrashSignalCount; i++) sigaction(kWQCrashSignals[i], &gPreviousActions[i], NULL);
}

static void wq_crash_signal(int signal, siginfo_t *info, void *__unused context)
{
    // An uncaught exception ends in abort(): its report is already there.
    if (gCrashFD >= 0 && !atomic_exchange(&gCrashWritten, 1)) {
        (void)write(gCrashFD, gCrashHeader, gCrashHeaderLength);
        wq_crash_write("Crashed with ");
        wq_crash_write(wq_crash_signal_name(signal));
        if (info && (signal == SIGSEGV || signal == SIGBUS)) {
            wq_crash_write(" at address ");
            wq_crash_write_hex((uintptr_t)info->si_addr);
        }
        wq_crash_write("\nStack of the crashed thread:\n");
        // The faulting registers, not a symbolic stack: walking the stack here
        // can allocate, which is not safe in a signal handler.
        ucontext_t *uc = context;
#if defined(__arm64__)
        if (uc) {
            wq_crash_write("pc "); wq_crash_write_hex((uintptr_t)uc->uc_mcontext->__ss.__pc);
            wq_crash_write(" lr "); wq_crash_write_hex((uintptr_t)uc->uc_mcontext->__ss.__lr);
            wq_crash_write(" fp "); wq_crash_write_hex((uintptr_t)uc->uc_mcontext->__ss.__fp);
            wq_crash_write(" sp "); wq_crash_write_hex((uintptr_t)uc->uc_mcontext->__ss.__sp);
            wq_crash_write("\n");
        }
#elif defined(__x86_64__)
        if (uc) {
            wq_crash_write("rip "); wq_crash_write_hex((uintptr_t)uc->uc_mcontext->__ss.__rip);
            wq_crash_write(" rbp "); wq_crash_write_hex((uintptr_t)uc->uc_mcontext->__ss.__rbp);
            wq_crash_write(" rsp "); wq_crash_write_hex((uintptr_t)uc->uc_mcontext->__ss.__rsp);
            wq_crash_write("\n");
        }
#endif
        fsync(gCrashFD);
    }
    // The handlers from before (a host app's, or the default that ends the
    // process and lets iOS write its own report) take it from here.
    wq_crash_restore_signals();
    raise(signal);
}

#pragma mark - Uncaught exceptions

static void wq_crash_exception(NSException *exception)
{
    if (gCrashFD >= 0 && !atomic_exchange(&gCrashWritten, 1)) {
        NSMutableString *report = [NSMutableString new];
        [report appendString:[[NSString alloc] initWithBytes:gCrashHeader length:gCrashHeaderLength encoding:NSUTF8StringEncoding] ?: @""];
        [report appendFormat:@"Uncaught exception %@: %@\n", exception.name, exception.reason ?: @"(no reason)"];
        [report appendString:@"Stack where it was raised:\n"];
        for (NSString *frame in exception.callStackSymbols) [report appendFormat:@"%@\n", frame];
        NSString *log = gRecentLog ? gRecentLog() : nil;
        if (log.length) [report appendFormat:@"Log before the crash:\n%@\n", log];
        NSData *data = [report dataUsingEncoding:NSUTF8StringEncoding];
        const char *bytes = data.bytes;
        size_t left = MIN(data.length, kWQCrashMaxReport);
        while (left > 0) {
            ssize_t n = write(gCrashFD, bytes, left);
            if (n <= 0) break;
            bytes += n;
            left -= (size_t)n;
        }
        fsync(gCrashFD);
    }
    if (gPreviousExceptionHandler) gPreviousExceptionHandler(exception);
}

void wq_crash_install(NSString *dir, NSString *header, NSString *(^recentLog)(void))
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *pending = [dir stringByAppendingPathComponent:kWQCrashPending];
        gCrashFD = open(pending.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        if (gCrashFD < 0) return;   // nowhere to write: leave every handler as it was
        // Where the app's code was loaded: with it, the addresses of a stack
        // can be matched to the build.
        NSString *top = [NSString stringWithFormat:@"%@\nCode loaded at 0x%lx (slide 0x%lx)\n", header,
                         (unsigned long)(uintptr_t)_dyld_get_image_header(0), (unsigned long)_dyld_get_image_vmaddr_slide(0)];
        const char *utf8 = top.UTF8String ?: "";
        gCrashHeaderLength = MIN(strlen(utf8), sizeof(gCrashHeader));
        memcpy(gCrashHeader, utf8, gCrashHeaderLength);
        gRecentLog = [recentLog copy];
        gPreviousExceptionHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(wq_crash_exception);
        // Its own stack, so running out of stack can be reported as well.
        static char alternate[64 * 1024];
        stack_t stack = { .ss_sp = alternate, .ss_size = sizeof(alternate), .ss_flags = 0 };
        sigaltstack(&stack, NULL);
        struct sigaction action;
        memset(&action, 0, sizeof(action));
        action.sa_sigaction = wq_crash_signal;
        action.sa_flags = SA_SIGINFO | SA_ONSTACK;
        sigemptyset(&action.sa_mask);
        for (int i = 0; i < kWQCrashSignalCount; i++) sigaction(kWQCrashSignals[i], &action, &gPreviousActions[i]);
    });
}

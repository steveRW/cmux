// Independent AppKit executable with no Ghostty link dependency.
#import <AppKit/AppKit.h>
#import <dispatch/dispatch.h>
#import <locale.h>
#import <signal.h>
#import <sys/resource.h>
#import <crt_externs.h>
#import <unistd.h>
#import <spawn.h>
#import <sys/wait.h>
#import <errno.h>
#import <string.h>

// Default path is observational; opt-in candidate policy is fixture-local.
// Capture values internally but report only changed environment variable names.
static NSDictionary *processSnapshot(void) {
    NSMutableDictionary *env = [NSMutableDictionary dictionary];
    for (char **p = *_NSGetEnviron(); p && *p; ++p) {
        const char *separator = strchr(*p, '=');
        if (!separator) continue;
        NSData *key = [NSData dataWithBytes:*p length:(NSUInteger)(separator-*p)];
        NSData *value = [NSData dataWithBytes:separator+1 length:strlen(separator+1)];
        env[key] = value;
    }
    struct sigaction pipeAction = {0};
    int signalResult = sigaction(SIGPIPE, NULL, &pipeAction);
    NSString *pipeDisposition = @"unavailable";
    if (signalResult == 0) {
        pipeDisposition = pipeAction.sa_handler == SIG_IGN ? @"ignored" :
                          pipeAction.sa_handler == SIG_DFL ? @"default" : @"custom";
    }
    struct rlimit limit = {0};
    BOOL limitOK = getrlimit(RLIMIT_NOFILE, &limit) == 0;
    const char *locale = setlocale(LC_ALL, NULL);
    NSString *allLocale = locale ? [NSString stringWithUTF8String:locale] ?: @"unavailable" : @"unavailable";
    const char *numeric = setlocale(LC_NUMERIC, NULL);
    NSString *numericLocale = numeric ? [NSString stringWithUTF8String:numeric] ?: @"unavailable" : @"unavailable";
    return @{@"environment": [env copy],
             @"SIGPIPE": pipeDisposition,
             @"SIGPIPE flags": signalResult == 0 ? @(pipeAction.sa_flags) : @"unavailable",
             @"LC_ALL": allLocale,
             @"LC_NUMERIC": numericLocale,
             @"softLimit": limitOK ? @((unsigned long long)limit.rlim_cur) : @"unavailable",
             @"hardLimit": limitOK ? @((unsigned long long)limit.rlim_max) : @"unavailable",
             @"RLIMIT_NOFILE": limitOK ? [NSString stringWithFormat:@"%llu/%llu",
                 (unsigned long long)limit.rlim_cur, (unsigned long long)limit.rlim_max] : @"unavailable",
             @"cwd": NSFileManager.defaultManager.currentDirectoryPath ?: @"unavailable"};
}

static void reportChanges(NSString *phase, NSDictionary *before, NSDictionary *after) {
    printf("PROCESS STATE %s\n", phase.UTF8String);
    for (NSString *key in @[@"SIGPIPE", @"SIGPIPE flags", @"LC_ALL", @"LC_NUMERIC", @"RLIMIT_NOFILE", @"cwd"]) {
        id old = before[key], current = after[key];
        if (![old isEqual:current]) {
            // Do not print the working directory or environment values.
            if ([key isEqualToString:@"cwd"]) puts("  cwd: changed");
            else printf("  %s: %s -> %s\n", key.UTF8String,
                        [old description].UTF8String, [current description].UTF8String);
        }
    }
    NSDictionary *oldEnv = before[@"environment"], *newEnv = after[@"environment"];
    NSMutableSet *keys = [NSMutableSet setWithArray:oldEnv.allKeys];
    [keys addObjectsFromArray:newEnv.allKeys];
    NSMutableArray *changed = [NSMutableArray array];
    for (NSData *key in keys) {
        id old = oldEnv[key], current = newEnv[key];
        if (old == current || [old isEqual:current]) continue;
        NSString *name = [[NSString alloc] initWithData:key encoding:NSUTF8StringEncoding];
        [changed addObject:name ?: @"<non-UTF8 name>"];
    }
    [changed sortUsingSelector:@selector(compare:)];
    printf("  changed environment keys (%lu): %s\n", (unsigned long)changed.count,
           [changed componentsJoinedByString:@", "].UTF8String);
    fflush(stdout);
}

static BOOL policyMatrix(void) {
    return getenv("CMUX_NATIVE_PROBE_POLICY_MATRIX") != NULL;
}

static BOOL check(BOOL passed, const char *description) {
    printf("%s %s\n", passed ? "PASS" : "FAIL", description);
    fflush(stdout);
    return passed;
}

static BOOL checkEnginePolicy(NSDictionary *before, NSDictionary *after) {
    BOOL ok = YES;
    NSDictionary *oldEnv = before[@"environment"], *newEnv = after[@"environment"];
    NSMutableSet *keys = [NSMutableSet setWithArray:oldEnv.allKeys];
    [keys addObjectsFromArray:newEnv.allKeys];
    BOOL onlyLanguage = YES;
    for (NSData *key in keys) {
        if ([oldEnv[key] isEqual:newEnv[key]]) continue;
        NSString *name = [[NSString alloc] initWithData:key encoding:NSUTF8StringEncoding];
        if (![name isEqualToString:@"LANG"] && ![name isEqualToString:@"LANGUAGE"]) onlyLanguage = NO;
    }
    ok &= check(onlyLanguage, "engine changed no environment keys except LANG/LANGUAGE");
    ok &= check([before[@"cwd"] isEqual:after[@"cwd"]], "engine preserved host working directory");
    NSNumber *softBefore = before[@"softLimit"], *softAfter = after[@"softLimit"];
    BOOL limits = [softBefore isKindOfClass:NSNumber.class] && [softAfter isKindOfClass:NSNumber.class] &&
        [before[@"hardLimit"] isKindOfClass:NSNumber.class] &&
        [before[@"hardLimit"] isEqual:after[@"hardLimit"]] &&
        softAfter.unsignedLongLongValue >= softBefore.unsignedLongLongValue;
    ok &= check(limits, "engine preserved hard descriptor limit and did not lower soft limit");
    ok &= check([after[@"SIGPIPE"] isEqual:@"ignored"], "engine installed expected SIGPIPE disposition");
    if (getenv("CMUX_NATIVE_PROBE_ALIGNED")) {
        BOOL stable = [before[@"LC_ALL"] isEqual:after[@"LC_ALL"]] &&
            [before[@"LC_NUMERIC"] isEqual:after[@"LC_NUMERIC"]] &&
            [before[@"SIGPIPE"] isEqual:after[@"SIGPIPE"]] && [oldEnv isEqual:newEnv];
        ok &= check(stable, "candidate aligned locale, signal disposition and environment preserved");
    }
    return ok;
}

static BOOL checkPipeSemantics(void) {
    struct sigaction disposition = {0};
    if (sigaction(SIGPIPE, NULL, &disposition) != 0 || disposition.sa_handler != SIG_IGN)
        return check(NO, "parent SIGPIPE policy available");
    int fds[2];
    if (pipe(fds) != 0) return check(NO, "create broken-pipe fixture");
    close(fds[0]);
    errno = 0;
    ssize_t written = write(fds[1], "x", 1);
    int writeError = errno;
    close(fds[1]);
    BOOL ok = check(written == -1 && writeError == EPIPE, "host broken pipe returns EPIPE without terminating");
    const char *path = getenv("CMUX_NATIVE_PROBE_POLICY_CHILD");
    if (!path) return check(NO, "policy child path supplied");
    posix_spawnattr_t attrs;
    int error = posix_spawnattr_init(&attrs);
    if (error != 0) return check(NO, "initialize spawn attributes");
    sigset_t defaults, mask;
    sigemptyset(&defaults);
    sigaddset(&defaults, SIGPIPE);
    sigemptyset(&mask);
    error = posix_spawnattr_setsigdefault(&attrs, &defaults);
    if (!error) error = posix_spawnattr_setsigmask(&attrs, &mask);
    if (!error) error = posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
    pid_t pid = -1;
    char *argv[] = {(char *)path, "--broken-pipe", NULL};
    if (!error) error = posix_spawn(&pid, path, NULL, &attrs, argv, *_NSGetEnviron());
    posix_spawnattr_destroy(&attrs);
    if (error) return check(NO, "spawn explicit signal-reset child");
    int status = 0;
    pid_t waited;
    do { waited = waitpid(pid, &status, 0); } while (waited < 0 && errno == EINTR);
    ok &= check(waited == pid && WIFSIGNALED(status) && WTERMSIG(status) == SIGPIPE,
                "explicit signal-reset subprocess terminated by SIGPIPE");
    return ok;
}

@protocol GhosttyProbe
- (void)startWithCompletion:(void (^)(BOOL))completion;
- (void)finish:(BOOL)passed reason:(NSString *)reason;
@end

@interface NativeProbeHost : NSObject <NSApplicationDelegate>
@property(nonatomic,strong) NSWindow *window;
@property(nonatomic,strong) NSMenu *menu;
@property(nonatomic,strong) NSBundle *module;
@property(nonatomic,strong) id<GhosttyProbe> probe;
@property(nonatomic,strong) NSDictionary *baseline;
@property(nonatomic) BOOL policyChecksPassed;
@end

@implementation NativeProbeHost
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    if (![NSBundle.mainBundle.bundleIdentifier hasPrefix:@"com.cmuxterm.app.debug.native-host-probe."]) exit(2);
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,320,200)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable
        backing:NSBackingStoreBuffered defer:NO];
    self.window.releasedWhenClosed = NO;
    self.window.title = @"Independent Native Host Fixture";
    [self.window makeKeyAndOrderFront:nil];
    self.menu = [[NSMenu alloc] initWithTitle:@"Fixture Host"];
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"Fixture Host" action:nil keyEquivalent:@""];
    item.submenu = [[NSMenu alloc] initWithTitle:@"Fixture Host"];
    [self.menu addItem:item];
    NSApp.mainMenu = self.menu;
    NSURL *url = [NSBundle.mainBundle.builtInPlugInsURL URLByAppendingPathComponent:@"GhosttyNativeProbe.bundle"];
    self.module = [NSBundle bundleWithURL:url];
    if (!self.module || self.module.isLoaded || NSClassFromString(@"CMUXGhosttyNativeProbe")) {
        puts("FAIL module absent or eagerly loaded"); exit(1);
    }
    puts("PASS host started without loading engine bundle"); fflush(stdout);
    self.baseline = processSnapshot();
    NSError *error = nil;
    if (![self.module loadAndReturnError:&error]) {
        fprintf(stderr,"FAIL loading engine: %s\n",error.localizedDescription.UTF8String); exit(1);
    }
    NSDictionary *loaded = processSnapshot();
    reportChanges(@"after bundle load versus host baseline", self.baseline, loaded);
    self.policyChecksPassed = !policyMatrix() || check([self.baseline isEqual:loaded], "bundle load preserved process snapshot");
    Class principal = self.module.principalClass;
    if (![principal instancesRespondToSelector:@selector(startWithCompletion:)] ||
        ![principal instancesRespondToSelector:@selector(finish:reason:)]) {
        puts("FAIL probe principal"); exit(1);
    }
    self.probe = [[principal alloc] init];
    [NSApp activateIgnoringOtherApps:YES];
    // A genuine deadline, not a polling or settling delay. The outer process
    // launcher also bounds a native deadlock during load/cleanup.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self.probe finish:NO reason:@"30-second fixture deadline"];
    });
    [self.probe startWithCompletion:^(BOOL passed) {
        NSDictionary *after = processSnapshot();
        reportChanges(@"after teardown versus host baseline", self.baseline, after);
        if (policyMatrix()) {
            self.policyChecksPassed &= checkEnginePolicy(self.baseline, after);
            self.policyChecksPassed &= checkPipeSemantics();
        }
        BOOL preserved = NSApp.delegate == self && NSApp.mainMenu == self.menu &&
                         self.window.isVisible;
        printf("%s host delegate, menu and original window survived engine teardown\n",
               preserved ? "PASS" : "FAIL");
        fflush(stdout);
        // Return to the run loop before process exit, including when setup
        // failed synchronously inside the principal call.
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL success = passed && preserved && self.policyChecksPassed;
            puts(success ? "RESULT: PASS" : "RESULT: FAIL");
            fflush(stdout);
            exit(success ? 0 : 1);
        });
    }];
    NSDictionary *initialized = processSnapshot();
    reportChanges(@"after surface initialization versus host baseline", self.baseline, initialized);
    if (policyMatrix()) self.policyChecksPassed &= checkEnginePolicy(self.baseline, initialized);
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // Candidate policy is applied only to this disposable test executable.
        if (getenv("CMUX_NATIVE_PROBE_ALIGNED")) {
            struct sigaction ignored = {0};
            ignored.sa_handler = SIG_IGN;
            sigemptyset(&ignored.sa_mask);
            if (sigaction(SIGPIPE, &ignored, NULL) != 0 || !setlocale(LC_ALL, "")) {
                puts("FAIL candidate fixture policy setup"); return 1;
            }
        }
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        NativeProbeHost *owner = [NativeProbeHost new];
        app.delegate = owner;
        [app run];
        (void)owner;
    }
    return 1;
}

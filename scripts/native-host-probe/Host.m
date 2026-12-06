// Independent AppKit executable with no Ghostty link dependency.
#import <AppKit/AppKit.h>
#import <dispatch/dispatch.h>
#import <locale.h>
#import <signal.h>
#import <sys/resource.h>
#import <crt_externs.h>
#import <unistd.h>

// Observational only: never restore or alter process-wide state in this fixture.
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
    return @{@"environment": [env copy],
             @"SIGPIPE": pipeDisposition,
             @"SIGPIPE flags": signalResult == 0 ? @(pipeAction.sa_flags) : @"unavailable",
             @"LC_ALL": locale ? [NSString stringWithUTF8String:locale] ?: @"unavailable" : @"unavailable",
             @"RLIMIT_NOFILE": limitOK ? [NSString stringWithFormat:@"%llu/%llu",
                 (unsigned long long)limit.rlim_cur, (unsigned long long)limit.rlim_max] : @"unavailable",
             @"cwd": NSFileManager.defaultManager.currentDirectoryPath ?: @"unavailable"};
}

static void reportChanges(NSString *phase, NSDictionary *before, NSDictionary *after) {
    printf("PROCESS STATE %s\n", phase.UTF8String);
    for (NSString *key in @[@"SIGPIPE", @"SIGPIPE flags", @"LC_ALL", @"RLIMIT_NOFILE", @"cwd"]) {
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
    reportChanges(@"after bundle load versus host baseline", self.baseline, processSnapshot());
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
        reportChanges(@"after teardown versus host baseline", self.baseline, processSnapshot());
        BOOL preserved = NSApp.delegate == self && NSApp.mainMenu == self.menu &&
                         self.window.isVisible;
        printf("%s host delegate, menu and original window survived engine teardown\n",
               preserved ? "PASS" : "FAIL");
        fflush(stdout);
        // Return to the run loop before process exit, including when setup
        // failed synchronously inside the principal call.
        dispatch_async(dispatch_get_main_queue(), ^{
            puts(passed && preserved ? "RESULT: PASS" : "RESULT: FAIL");
            fflush(stdout);
            exit(passed && preserved ? 0 : 1);
        });
    }];
    reportChanges(@"after surface initialization versus host baseline", self.baseline, processSnapshot());
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        NativeProbeHost *owner = [NativeProbeHost new];
        app.delegate = owner;
        [app run];
        (void)owner;
    }
    return 1;
}

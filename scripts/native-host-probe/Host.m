// Independent AppKit executable with no Ghostty link dependency.
#import <AppKit/AppKit.h>
#import <dispatch/dispatch.h>

@protocol GhosttyProbe
- (void)startWithCompletion:(void (^)(BOOL))completion;
- (void)finish:(BOOL)passed reason:(NSString *)reason;
@end

@interface NativeProbeHost : NSObject <NSApplicationDelegate>
@property(nonatomic,strong) NSWindow *window;
@property(nonatomic,strong) NSMenu *menu;
@property(nonatomic,strong) NSBundle *module;
@property(nonatomic,strong) id<GhosttyProbe> probe;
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
    NSError *error = nil;
    if (![self.module loadAndReturnError:&error]) {
        fprintf(stderr,"FAIL loading engine: %s\n",error.localizedDescription.UTF8String); exit(1);
    }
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

// Development-only probe. Not linked into cmux or its production tests.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#import <ghostty.h>

@interface CMUXGhosttyNativeProbe : NSObject
@property(nonatomic) ghostty_app_t runtime;
@property(nonatomic) ghostty_config_t configuration;
@property(nonatomic) ghostty_surface_t surface;
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSMutableData *output;
@property(nonatomic, copy) void (^completion)(BOOL);
@property(nonatomic) BOOL inputSent;
@property(nonatomic) BOOL frameRequested;
@property(nonatomic) BOOL finished;
- (void)startWithCompletion:(void (^)(BOOL))completion;
- (void)finish:(BOOL)passed reason:(NSString *)reason;
- (void)receiveOutput:(NSData *)bytes;
- (void)presented:(uint64_t)token;
@end

// C callbacks may run on Ghostty's IO/renderer threads. Copy callback bytes
// immediately and deliver events to the main queue; all probe state and AppKit
// calls stay on the main thread. The host retains the probe until process exit.
static void wakeup(void *userdata) {
    CMUXGhosttyNativeProbe *probe = (__bridge CMUXGhosttyNativeProbe *)userdata;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!probe.finished && probe.runtime) ghostty_app_tick(probe.runtime);
    });
}
static bool action(ghostty_app_t app, ghostty_target_s target, ghostty_action_s action) {
    // No application-level actions (open URL, new window, quit, etc.) are
    // authorized by this test fixture. Rendering is owned by Ghostty's layer.
    return false;
}
static bool readClipboard(void *data, ghostty_clipboard_e location, void *state) {
    return false;
}
static void confirmClipboard(void *data, const char *content, void *state,
                             ghostty_clipboard_request_e request) {}
static void writeClipboard(void *data, ghostty_clipboard_e location,
                           const ghostty_clipboard_content_s *content, size_t count, bool confirm) {}
static void closeSurface(void *userdata, bool processAlive) {
    // The independent host, not the engine, owns the window and teardown.
}
static void tee(void *userdata, const char *bytes, uintptr_t len) {
    CMUXGhosttyNativeProbe *probe = (__bridge CMUXGhosttyNativeProbe *)userdata;
    NSData *copy = [NSData dataWithBytes:bytes length:len];
    dispatch_async(dispatch_get_main_queue(), ^{ [probe receiveOutput:copy]; });
}
static void presented(void *userdata, uint64_t token) {
    CMUXGhosttyNativeProbe *probe = (__bridge CMUXGhosttyNativeProbe *)userdata;
    dispatch_async(dispatch_get_main_queue(), ^{ [probe presented:token]; });
}
static void renderFailed(void *userdata, uint64_t token, ghostty_render_presentation_status_e status) {
    CMUXGhosttyNativeProbe *probe = (__bridge CMUXGhosttyNativeProbe *)userdata;
    dispatch_async(dispatch_get_main_queue(), ^{
        [probe finish:NO reason:[NSString stringWithFormat:@"Metal frame %llu failed (%d)",
                                (unsigned long long)token, (int)status]];
    });
}

@implementation CMUXGhosttyNativeProbe
- (void)startWithCompletion:(void (^)(BOOL))completion {
    NSAssert(NSThread.isMainThread, @"main thread required");
    self.completion = completion;
    self.output = [NSMutableData data];
    // Do not parse the host's CLI flags or load the user's Ghostty config.
    static char program[] = "ghostty-native-host-probe";
    static char *argv[] = {program, NULL};
    if (ghostty_init(1, argv) != 0) {
        [self finish:NO reason:@"ghostty_init failed"]; return;
    }
    self.configuration = ghostty_config_new();
    if (!self.configuration) {
        [self finish:NO reason:@"config allocation failed"]; return;
    }
    // The pinned engine wraps shell commands in login + bash exec -l on macOS.
    // Use its direct argv form instead, with a relative fixture path in the
    // explicit disposable working directory; no expansion or login shell.
    BOOL policyMatrix = getenv("CMUX_NATIVE_PROBE_POLICY_MATRIX") != NULL;
    const char *config = policyMatrix
        ? "shell-integration = none\ncommand = direct:../PolicyChild\n"
        : "shell-integration = none\ncommand = direct:/bin/sh ../fixture.sh\n";
    ghostty_config_load_string(self.configuration, config, strlen(config), "native-host-probe");
    ghostty_config_finalize(self.configuration);
    ghostty_runtime_config_s runtime = {0};
    runtime.userdata = (__bridge void *)self;
    runtime.wakeup_cb = wakeup;
    runtime.action_cb = action;
    runtime.read_clipboard_cb = readClipboard;
    runtime.confirm_read_clipboard_cb = confirmClipboard;
    runtime.write_clipboard_cb = writeClipboard;
    runtime.close_surface_cb = closeSurface;
    self.runtime = ghostty_app_new(&runtime, self.configuration);
    if (!self.runtime) {
        [self finish:NO reason:@"runtime allocation failed"]; return;
    }
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,640,360)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    self.window.releasedWhenClosed = NO;
    self.window.title = @"Ghostty Native Engine Fixture";
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0,0,640,360)];
    self.window.contentView = view;
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];

    ghostty_surface_config_s surface = ghostty_surface_config_new();
    surface.platform_tag = GHOSTTY_PLATFORM_MACOS;
    surface.platform.macos.nsview = (__bridge void *)view;
    surface.userdata = (__bridge void *)self;
    surface.scale_factor = self.window.backingScaleFactor;
    surface.working_directory = getenv("CMUX_NATIVE_PROBE_DIRECTORY");
    // Preserve the direct command parsed above. The surface command option
    // would force a shell command regardless of the config prefix.
    surface.command = NULL;
    surface.wait_after_command = true;
    ghostty_env_var_s policyEnv[] = {{.key = "CMUX_NATIVE_PROBE_SURFACE_ONLY", .value = "surface-owned"}};
    if (policyMatrix) {
        surface.env_vars = policyEnv;
        surface.env_var_count = 1;
    }
    surface.pty_tee_cb = tee;
    surface.pty_tee_userdata = (__bridge void *)self;
    self.surface = ghostty_surface_new(self.runtime, &surface);
    if (!self.surface) {
        [self finish:NO reason:@"surface allocation failed"]; return;
    }
    if (!ghostty_surface_set_render_presented_callback(self.surface, presented, (__bridge void *)self) ||
        !ghostty_surface_set_render_failed_callback(self.surface, renderFailed, (__bridge void *)self)) {
        [self finish:NO reason:@"render completion callbacks unavailable"]; return;
    }
    NSRect pixels = [view convertRectToBacking:view.bounds];
    ghostty_surface_set_content_scale(self.surface, surface.scale_factor, surface.scale_factor);
    ghostty_surface_set_size(self.surface, (uint32_t)pixels.size.width, (uint32_t)pixels.size.height);
    NSNumber *display = self.window.screen.deviceDescription[@"NSScreenNumber"];
    if (display) ghostty_surface_set_display_id(self.surface, display.unsignedIntValue);
    ghostty_surface_set_renderer_realized(self.surface, true);
    ghostty_surface_set_occlusion(self.surface, false);
    ghostty_app_set_focus(self.runtime, true);
    ghostty_surface_set_focus(self.surface, true);
    ghostty_surface_size_s size = ghostty_surface_size(self.surface);
    if (!size.columns || !size.rows) {
        [self finish:NO reason:@"empty terminal grid"]; return;
    }
    printf("PASS actual Ghostty runtime and surface created (%u x %u cells)\n", size.columns, size.rows);
    fflush(stdout);
}

- (void)receiveOutput:(NSData *)bytes {
    if (self.finished || !self.surface) return;
    if (self.output.length + bytes.length > 65536) {
        [self finish:NO reason:@"fixture exceeded output bound"]; return;
    }
    if (self.output.length == 0) {
        printf("PTY tee received first %lu bytes\n", (unsigned long)bytes.length);
        fflush(stdout);
    }
    [self.output appendData:bytes];
    NSData *ready = [@"NATIVE_PROBE_READY" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *reply = [@"NATIVE_PROBE_REPLY_OK" dataUsingEncoding:NSUTF8StringEncoding];
    NSRange all = NSMakeRange(0,self.output.length);
    if (!self.inputSent && [self.output rangeOfData:ready options:0 range:all].location != NSNotFound) {
        self.inputSent = YES;
        const char input[] = "native-probe-input\n";
        // The pinned fork's committed-text API normalizes newline to CR.
        ghostty_surface_text_input(self.surface,input,sizeof(input)-1);
        puts("PASS actual PTY startup output and committed text sent"); fflush(stdout);
    }
    if (self.inputSent && !self.frameRequested &&
        [self.output rangeOfData:reply options:0 range:all].location != NSNotFound) {
        self.frameRequested = YES;
        puts("PASS child shell verified the exact input and returned its distinct response"); fflush(stdout);
        if (!ghostty_surface_request_render_with_token(self.surface, 1)) {
            [self finish:NO reason:@"render request rejected"];
        }
    }
}

- (void)presented:(uint64_t)token {
    if (self.finished || !self.frameRequested || token != 1) return;
    // This callback is emitted by the real pinned Metal renderer only after
    // the token's IOSurface has been presented. Not a screenshot/content test.
    puts("PASS tokened Metal frame presented"); fflush(stdout);
    [self finish:YES reason:@"engine, PTY round-trip and presentation qualified"];
}

- (void)finish:(BOOL)passed reason:(NSString *)reason {
    if (self.finished) return;
    self.finished = YES;
    printf("%s %s (PTY bytes=%lu, input=%d, frame=%d)\n",passed ? "PASS" : "FAIL",reason.UTF8String,
           (unsigned long)self.output.length, self.inputSent, self.frameRequested);
    fflush(stdout);
    if (self.surface) {
        ghostty_surface_free(self.surface);
        self.surface = NULL;
    }
    if (self.runtime) {
        ghostty_app_free(self.runtime);
        self.runtime = NULL;
    }
    if (self.configuration) {
        ghostty_config_free(self.configuration);
        self.configuration = NULL;
    }
    [self.window close];
    self.window = nil;
    void (^completion)(BOOL) = self.completion;
    self.completion = nil;
    if (completion) completion(passed);
}
@end

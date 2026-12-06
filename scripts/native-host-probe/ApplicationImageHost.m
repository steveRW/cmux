#import <AppKit/AppKit.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>

static BOOL check(BOOL condition, NSString *message) {
    fprintf(condition ? stdout : stderr, "%s %s\n", condition ? "PASS" : "FAIL",
            message.UTF8String);
    fflush(condition ? stdout : stderr);
    return condition;
}

@interface CMUXLoadFixtureDelegate : NSObject <NSApplicationDelegate>
@end
@implementation CMUXLoadFixtureDelegate
@end

static BOOL containsClass(NSArray<NSString *> *names, NSString *suffix) {
    for (NSString *name in names) {
        // Swift runtime class names may be demangled or mangled.
        if ([name hasSuffix:suffix]) {
            Class cls = NSClassFromString(name);
            if (cls != Nil) {
                printf("Registered original class: %s\n", name.UTF8String);
                return YES;
            }
        }
    }
    return NO;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 64;
        NSString *bundlePath = [NSString stringWithUTF8String:argv[1]];
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
        CMUXLoadFixtureDelegate *delegate = [CMUXLoadFixtureDelegate new];
        app.delegate = delegate;
        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Independent host fixture"];
        app.mainMenu = menu;
        NSWindow *window = [[NSWindow alloc]
            initWithContentRect:NSMakeRect(0, 0, 320, 200)
            styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed = NO;
        window.title = @"Independent host sentinel";
        NSArray<NSWindow *> *windowsBefore = app.windows.copy;
        NSApplicationActivationPolicy policy = app.activationPolicy;
        uint32_t imageCount = _dyld_image_count();

        NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];
        NSError *error = nil;
        if (!check(bundle != nil, @"disposable native bundle is discoverable")) return 1;
        if (![bundle loadAndReturnError:&error]) {
            fprintf(stderr, "FAIL load original CMux image: %s\n", error.description.UTF8String);
            return 1;
        }
        if (!check(bundle.isLoaded, @"original CMux Debug image loaded through NSBundle")) return 1;

        // Inspect only the registered classes; do not construct AppDelegate,
        // call main, start cmuxApp, create a CMux window or unload the image.
        unsigned int count = 0;
        const char **classNames = objc_copyClassNamesForImage(bundle.executablePath.fileSystemRepresentation, &count);
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (unsigned int i = 0; i < count; i++) {
            [names addObject:[NSString stringWithUTF8String:classNames[i]]];
        }
        free(classNames);
        printf("Registered image class count: %u\n", count);
        if (!check(containsClass(names, @"AppDelegate"), @"original CMux AppDelegate class registered")) return 1;
        if (!check(containsClass(names, @"CmuxMainWindow"), @"original CMux main-window class registered")) return 1;
        if (!check(app.delegate == delegate, @"host application delegate unchanged")) return 1;
        if (!check(app.mainMenu == menu, @"host main menu unchanged")) return 1;
        if (!check([app.windows isEqualToArray:windowsBefore] && [app.windows containsObject:window],
                   @"host window inventory unchanged")) return 1;
        if (!check(app.activationPolicy == policy, @"host activation policy unchanged")) return 1;

        NSString *hostRoot = NSBundle.mainBundle.bundlePath.stringByResolvingSymlinksInPath;
        for (uint32_t i = imageCount; i < _dyld_image_count(); i++) {
            const char *raw = _dyld_get_image_name(i);
            if (!raw) continue;
            NSString *path = [NSString stringWithUTF8String:raw].stringByResolvingSymlinksInPath;
            printf("Loaded image: %s\n", path.UTF8String);
            BOOL contained = [path hasPrefix:[hostRoot stringByAppendingString:@"/"]];
            BOOL system = [path hasPrefix:@"/System/"] || [path hasPrefix:@"/usr/lib/"] ||
                          [path hasPrefix:@"/Library/Apple/System/Library/"];
            if (!contained && !system) {
                fprintf(stderr, "FAIL unexpected external loaded image: %s\n", path.UTF8String);
                return 1;
            }
        }
        [window close];
        printf("RESULT: PASS original CMux application image load-only (not hosted startup or UI)\n");
        return 0;
    }
}

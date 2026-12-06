#import <AppKit/AppKit.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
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

// NSBundle's executable path is not necessarily the spelling dyld uses.
// Obtain the actual image name, then resolve Swift classes by qualified name.
static NSString *canonicalPath(const char *path) {
    if (!path) return nil;
    return [NSString stringWithUTF8String:path].stringByResolvingSymlinksInPath;
}

static NSSet<NSString *> *loadedImages(void) {
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        NSString *path = canonicalPath(_dyld_get_image_name(i));
        if (path) [paths addObject:path];
    }
    return paths;
}

static BOOL classBelongsToImage(Class cls, NSString *expectedPath) {
    NSString *owner = canonicalPath(class_getImageName(cls));
    if (owner && [owner isEqualToString:expectedPath]) return YES;
    // Non-generic Swift classes may be realized lazily. Check the metadata's
    // mapped image as an independent provenance check.
    Dl_info info = {0};
    if (dladdr((__bridge const void *)cls, &info) != 0) {
        NSString *mapped = canonicalPath(info.dli_fname);
        if (mapped && [mapped isEqualToString:expectedPath]) return YES;
    }
    fprintf(stderr, "Class provenance: %s owner=%s expected=%s\n",
            class_getName(cls), owner.UTF8String ?: "(unknown)", expectedPath.UTF8String);
    return NO;
}

static BOOL resolveOriginalClass(NSString *name, NSString *imagePath, Class superclass) {
    // Xcode's Debug product module name is cmux_DEV; retain the original cmux
    // spelling as a candidate. Require the exact class, not a suffix match.
    for (NSString *module in @[@"cmux_DEV", @"cmux"]) {
        NSString *qualified = [NSString stringWithFormat:@"%@.%@", module, name];
        Class cls = NSClassFromString(qualified);
        printf("Class lookup %s: %s\n", qualified.UTF8String, cls ? "found" : "not found");
        if (!cls) continue;
        if (class_getSuperclass(cls) != superclass) continue;
        if (!classBelongsToImage(cls, imagePath)) continue;
        printf("Verified original class: %s\n", class_getName(cls));
        return YES;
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
        NSSet<NSString *> *imagesBefore = loadedImages();

        NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];
        NSError *error = nil;
        if (!check(bundle != nil, @"disposable native bundle is discoverable")) return 1;
        if (![bundle loadAndReturnError:&error]) {
            fprintf(stderr, "FAIL load original CMux image: %s\n", error.description.UTF8String);
            return 1;
        }
        if (!check(bundle.isLoaded, @"original CMux Debug image loaded through NSBundle")) return 1;

        // Prove the executable image actually entered the host's address space.
        NSString *expected = bundle.executablePath.stringByResolvingSymlinksInPath;
        NSString *actualImageName = nil;
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *raw = _dyld_get_image_name(i);
            if ([canonicalPath(raw) isEqualToString:expected]) {
                actualImageName = [NSString stringWithUTF8String:raw];
                break;
            }
        }
        BOOL imagePresent = actualImageName != nil && ![imagesBefore containsObject:expected];
        BOOL passed = check(imagePresent, @"exact original CMux image newly mapped by dyld");
        if (imagePresent) {
            printf("Actual dyld image: %s\n", actualImageName.UTF8String);
            unsigned int count = 0;
            const char **names = objc_copyClassNamesForImage(actualImageName.fileSystemRepresentation, &count);
            printf("Image class inventory (diagnostic): %u\n", count);
            free(names);
            // Resolve metadata only; never instantiate either class.
            passed &= check(resolveOriginalClass(@"AppDelegate", expected, NSObject.class),
                            @"original CMux AppDelegate class resolved with image provenance");
            passed &= check(resolveOriginalClass(@"CmuxMainWindow", expected, NSWindow.class),
                            @"original CMux main-window class resolved with image provenance");
        }

        // Report every host sentinel even when a previous assertion failed.
        passed &= check(app.delegate == delegate, @"host application delegate unchanged");
        passed &= check(app.mainMenu == menu, @"host main menu unchanged");
        passed &= check([app.windows isEqualToArray:windowsBefore] && [app.windows containsObject:window],
                        @"host window inventory unchanged");
        passed &= check(app.activationPolicy == policy, @"host activation policy unchanged");

        NSString *hostRoot = NSBundle.mainBundle.bundlePath.stringByResolvingSymlinksInPath;
        for (NSString *path in loadedImages()) {
            if ([imagesBefore containsObject:path]) continue;
            printf("Loaded image: %s\n", path.UTF8String);
            BOOL contained = [path hasPrefix:[hostRoot stringByAppendingString:@"/"]];
            BOOL system = [path hasPrefix:@"/System/"] || [path hasPrefix:@"/usr/lib/"] ||
                          [path hasPrefix:@"/Library/Apple/System/Library/"];
            if (!contained && !system) {
                fprintf(stderr, "FAIL unexpected external loaded image: %s\n", path.UTF8String);
                passed = NO;
            }
        }
        if (!passed) return 1;
        [window close];
        printf("RESULT: PASS original CMux application image load-only (not hosted startup or UI)\n");
        return 0;
    }
}

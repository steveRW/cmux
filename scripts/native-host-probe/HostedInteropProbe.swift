// Development-only executable linked against the original Swift interop
// source and the exact pinned native engine. Fresh process per scenario.
import Darwin
import Foundation
import GhosttyKit

@main
struct HostedInteropProbe {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            print("FAIL \(message)")
            exit(1)
        }
        print("PASS \(message)")
    }

    static func env(_ key: String) -> String? {
        getenv(key).map { String(cString: $0) }
    }

    static func locale(_ category: Int32) -> String? {
        setlocale(category, nil).map { String(cString: $0) }
    }

    static func main() {
        guard let mode = env("CMUX_NATIVE_INTEROP_CASE"),
              let resources = env("CMUX_NATIVE_INTEROP_RESOURCES"),
              let engineResources = env("CMUX_NATIVE_INTEROP_ENGINE_RESOURCES") else { exit(2) }
        let context = GhosttyRuntimeCInterop.HostedContext(
            resourceDirectory: URL(fileURLWithPath: resources, isDirectory: true),
            engineResourceDirectory: URL(fileURLWithPath: engineResources, isDirectory: true),
            bundleIdentifier: "com.cmux.native-interop-fixture"
        )
        let keys = ["LANG", "LANGUAGE", "LC_ALL", "LC_COLLATE", "LC_CTYPE", "LC_MESSAGES", "LC_MONETARY", "LC_NUMERIC", "LC_TIME", "NO_COLOR", "SHELL", "GHOSTTY_RESOURCES_DIR"]
        func snapshot() -> [String: String] {
            Dictionary(uniqueKeysWithValues: keys.compactMap { key in env(key).map { (key, $0) } })
        }
        require(GhosttyRuntimeCInterop.hostedContext == nil, "initial context absent")
        if mode == "late" {
            require(GhosttyRuntimeCInterop.initialize() == 0, "ordinary standalone engine initialization")
            require(env("NO_COLOR") == nil, "standalone color policy preserved")
            require(!GhosttyRuntimeCInterop.prepareHostedInitialization(context), "late hosted selection rejected")
            require(GhosttyRuntimeCInterop.hostedContext == nil, "late request did not change mode")
        } else {
            require(setlocale(LC_ALL, "") != nil, "fixture locale established")
            var action = sigaction()
            action.__sigaction_u.__sa_handler = SIG_IGN
            sigemptyset(&action.sa_mask)
            action.sa_flags = 0
            require(sigaction(SIGPIPE, &action, nil) == 0, "fixture SIGPIPE established")
            if mode == "mismatched-time" {
                require(locale(LC_TIME) != "C", "fixture has non-C time locale")
                require(setenv("LC_TIME", "C", 1) == 0, "fixture environment differs from process time locale")
            }
            let before = snapshot()
            let beforeLocale = locale(LC_ALL)
            let selected = mode == "wrong-resource"
                ? GhosttyRuntimeCInterop.HostedContext(resourceDirectory: context.resourceDirectory,
                    engineResourceDirectory: context.resourceDirectory, bundleIdentifier: context.bundleIdentifier)
                : context
            let allowed = mode == "hosted" || mode == "bundled-resources"
            require(GhosttyRuntimeCInterop.prepareHostedInitialization(selected) == allowed, "hosted prerequisite decision")
            require(GhosttyRuntimeCInterop.hostedContext == selected, "owner context retained")
            require(!GhosttyRuntimeCInterop.prepareHostedInitialization(context), "context replacement rejected")
            let result = GhosttyRuntimeCInterop.initialize()
            require((result == 0) == allowed, "engine init matches prerequisite decision")
            require(GhosttyRuntimeCInterop.initialize() == result, "engine init result retained")
            require(snapshot() == before, "host environment preserved")
            require(locale(LC_ALL) == beforeLocale, "host locale preserved")
            if mode == "wrong-numeric" || mode == "mismatched-time" {
                // Only this disposable test repairs its input after refusal.
                // A rejected hosted context must not become runnable later.
                if mode == "wrong-numeric" {
                    require(setenv("LC_NUMERIC", "C", 1) == 0, "fixture corrected its invalid numeric policy")
                } else {
                    require(unsetenv("LC_TIME") == 0, "fixture corrected its mismatched time policy")
                }
                require(setlocale(LC_ALL, "") != nil, "fixture reapplied corrected locale")
                require(GhosttyRuntimeCInterop.initialize() == result, "rejected initialization stays rejected")
            }
            if allowed {
                guard let config = ghostty_config_new() else { exit(1) }
                ghostty_config_finalize(config)
                ghostty_config_free(config)
                print("PASS actual native config allocated and freed")
            }
        }
        print("RESULT: PASS \(mode)")
    }
}

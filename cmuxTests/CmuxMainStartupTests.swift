import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite(.serialized)
struct CmuxMainStartupTests {
    @Test
    func dedicatedWorkerAcceptsEachExistingMode() {
        let flags: [(String, CmuxWorkerEntrypoint.Mode)] = [
            ("--cmux-paste-preparation-worker", .paste),
            ("--cmux-simulator-worker", .simulator),
            ("--cmux-sidebar-render-worker", .render),
            ("--cmux-sidebar-interpreter-worker", .interpreter),
        ]
        for (flag, expected) in flags {
            let router = CmuxWorkerEntrypoint(arguments: ["worker", flag])
            #expect(router.workerOnlyMode == expected)
            #expect(router.standaloneMode == expected)
        }
    }

    @Test
    func dedicatedWorkerRejectsMissingUnknownOrAmbiguousModes() {
        let invalid: [[String]] = [
            ["worker"],
            ["worker", "--not-a-worker"],
            ["--cmux-sidebar-render-worker"],
            ["worker", "--cmux-sidebar-render-worker", "--cmux-simulator-worker"],
            ["worker", "--cmux-sidebar-render-worker", "--cmux-sidebar-render-worker"],
        ]
        for arguments in invalid {
            #expect(CmuxWorkerEntrypoint(arguments: arguments).workerOnlyMode == nil)
        }
    }

    @Test
    func standaloneWorkerPrecedenceAndPasteArgumentsArePreserved() {
        let ambiguous = CmuxWorkerEntrypoint(arguments: [
            "cmux", "--cmux-sidebar-render-worker", "--cmux-paste-preparation-worker",
        ])
        #expect(ambiguous.standaloneMode == .paste)
        #expect(ambiguous.workerOnlyMode == nil)

        let paste = CmuxWorkerEntrypoint(arguments: [
            "worker", "--cmux-paste-preparation-worker",
            "--cmux-paste-preparation-working-directory", "/tmp/fixture",
        ])
        #expect(paste.workerOnlyMode == .paste)
        #expect(CmuxWorkerEntrypoint(arguments: ["cmux"]).standaloneMode == nil)
    }

    /// Verifies the policy helper defaults to fatal while preserving overrides.
    @Test
    func exceptionCrashPolicyDefaultsToFatalAndPreservesExplicitOverrides() throws {
        let suiteName = "CmuxMainStartupTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        CmuxMain.installCrashOnExceptionsPolicy(defaults: defaults)
        #expect(defaults.bool(forKey: "NSApplicationCrashOnExceptions"))

        defaults.set(false, forKey: "NSApplicationCrashOnExceptions")
        CmuxMain.installCrashOnExceptionsPolicy(defaults: defaults)
        #expect(!defaults.bool(forKey: "NSApplicationCrashOnExceptions"))
    }

    /// Verifies production startup observes the fatal policy before workers or the app.
    @Test
    func productionStartupInstallsPolicyBeforeWorkerAndApp() throws {
        let suiteName = "CmuxMainStartupTests.\(UUID().uuidString)"
        let defaults = try #require(RecordingCrashPolicyDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var observations: [String] = []
        CmuxMain.runStartup(
            defaults: defaults,
            raiseFileDescriptorLimit: {},
            writeAppHostReceipt: {},
            routeWorkers: {
                #expect(defaults.didRegisterFatalPolicy)
                #expect(defaults.bool(forKey: "NSApplicationCrashOnExceptions"))
                observations.append("worker")
            },
            preloadSigningSecret: {},
            launchApp: {
                #expect(defaults.didRegisterFatalPolicy)
                #expect(defaults.bool(forKey: "NSApplicationCrashOnExceptions"))
                observations.append("app")
            }
        )

        #expect(observations == ["worker", "app"])
    }
}

private final class RecordingCrashPolicyDefaults: UserDefaults {
    private(set) var didRegisterFatalPolicy = false

    /// Records this invocation's policy registration independently of Foundation's global registration domain.
    override func register(defaults registrationDictionary: [String: Any]) {
        if registrationDictionary["NSApplicationCrashOnExceptions"] as? Bool == true {
            didRegisterFatalPolicy = true
        }
        super.register(defaults: registrationDictionary)
    }
}

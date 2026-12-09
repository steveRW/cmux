import Foundation
import Testing

@testable import CmuxSettings

@Suite(.serialized) struct SocketControlPasswordStoreTests {
    private func tempFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-pw-test-\(UUID().uuidString)")
            .appendingPathComponent("socket-control-password")
    }

    @Test func ownedPasswordStoreKeepsCredentialsAndSignalsSeparate() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-owned-password-\(UUID().uuidString)")
        let suite = "cmux-owned-password-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let center = NotificationCenter()
        let otherCenter = NotificationCenter()
        let hostedChanges = Counter()
        let otherChanges = Counter()
        let hostedToken = center.addObserver(
            forName: SocketControlPasswordStore.didChangeNotification, object: nil, queue: nil
        ) { _ in hostedChanges.increment() }
        let otherToken = otherCenter.addObserver(
            forName: SocketControlPasswordStore.didChangeNotification, object: nil, queue: nil
        ) { _ in otherChanges.increment() }
        defer {
            center.removeObserver(hostedToken)
            otherCenter.removeObserver(otherToken)
        }
        let standaloneURL = root.appendingPathComponent("standalone/password")
        let ownedURL = root.appendingPathComponent("hosted/password")
        let standalone = SocketControlPasswordStore(
            environment: ["CMUX_SOCKET_PASSWORD": "standalone-environment"],
            fileURL: standaloneURL,
            loadKeychainPassword: { "legacy-password" },
            deleteKeychainPassword: { false }
        )
        let owned = SocketControlPasswordStore(ownedFileURL: ownedURL, notificationCenter: center)
        let other = SocketControlPasswordStore(
            ownedFileURL: root.appendingPathComponent("other/password"),
            notificationCenter: otherCenter
        )
        try standalone.savePassword("standalone-file")
        try other.savePassword("other-file")
        #expect(otherChanges.value == 1)
        #expect(hostedChanges.value == 0)
        #expect(owned.passwordFileURL == ownedURL)
        #expect(owned.configuredPassword(allowLazyKeychainFallback: true) == nil)
        defaults.set(0, forKey: "socketControlPasswordMigrationVersion")
        owned.migrateLegacyKeychainPasswordIfNeeded(defaults: defaults)
        #expect(defaults.integer(forKey: "socketControlPasswordMigrationVersion") == 0)
        try owned.savePassword("owned-file")
        #expect(owned.verify(password: "owned-file", allowLazyKeychainFallback: true))
        #expect(!owned.verify(password: "standalone-environment", allowLazyKeychainFallback: true))
        #expect(hostedChanges.value == 1)
        #expect(otherChanges.value == 1)
        try owned.clearPassword()
        #expect(owned.configuredPassword(allowLazyKeychainFallback: true) == nil)
        #expect(hostedChanges.value == 2)
        #expect(otherChanges.value == 1)
        #expect(try standalone.loadPassword() == "standalone-file")
        #expect(try other.loadPassword() == "other-file")
        #expect(standalone.configuredPassword() == "standalone-environment")
    }

    @Test func environmentPasswordTakesPriority() {
        let store = SocketControlPasswordStore(
            environment: ["CMUX_SOCKET_PASSWORD": "fromenv"],
            fileURL: tempFileURL()
        )
        #expect(store.configuredPassword() == "fromenv")
        #expect(store.hasConfiguredPassword())
        #expect(store.verify(password: "fromenv"))
        #expect(!store.verify(password: "wrong"))
    }

    @Test func saveLoadClearRoundTrip() throws {
        let url = tempFileURL()
        let store = SocketControlPasswordStore(environment: [:], fileURL: url)
        #expect(try store.loadPassword() == nil)
        #expect(!store.hasConfiguredPassword())

        // The store trims surrounding whitespace and newlines.
        try store.savePassword("  secret\n")
        #expect(try store.loadPassword() == "secret")
        #expect(store.verify(password: "secret"))

        try store.clearPassword()
        #expect(try store.loadPassword() == nil)
        #expect(!store.hasConfiguredPassword())
    }

    @Test func savingWhitespaceOnlyPasswordClears() throws {
        let url = tempFileURL()
        let store = SocketControlPasswordStore(environment: [:], fileURL: url)
        try store.savePassword("secret")
        #expect(try store.loadPassword() == "secret")
        // A value that is empty after whitespace/newline trimming clears the stored password.
        try store.savePassword("   \n\t")
        #expect(try store.loadPassword() == nil)
    }

    @Test func verifyRejectsWrongCandidate() throws {
        let store = SocketControlPasswordStore(environment: [:], fileURL: tempFileURL())
        try store.savePassword("hunter2")
        #expect(store.verify(password: "hunter2"))
        #expect(!store.verify(password: "hunter3"))
        // A length mismatch must not be accepted (constant-time comparison).
        #expect(!store.verify(password: "hunter"))
        #expect(!store.verify(password: "hunter22"))
    }

    /// The password file is written by the installer / another process, not by
    /// `savePassword`, so the store must read a plain externally-authored file.
    @Test func loadsPasswordFromAnExternallyWrittenFile() throws {
        let url = tempFileURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try "hunter2".write(to: url, atomically: true, encoding: .utf8)

        let store = SocketControlPasswordStore(environment: [:], fileURL: url)
        #expect(try store.loadPassword() == "hunter2")
    }

    @Test func verifyFailsWhenNoPasswordIsConfigured() {
        let store = SocketControlPasswordStore(environment: [:], fileURL: tempFileURL())
        #expect(!store.verify(password: "swordfish"))
    }

    @Test func keychainFallbackOnlyConsultedWhenAllowed() {
        let counter = Counter()
        let store = SocketControlPasswordStore(
            environment: [:],
            fileURL: tempFileURL(),
            loadKeychainPassword: {
                counter.increment()
                return "fromkeychain"
            },
            deleteKeychainPassword: { true }
        )
        // Not consulted unless explicitly allowed.
        #expect(store.configuredPassword(allowLazyKeychainFallback: false) == nil)
        #expect(counter.value == 0)

        // Consulted only when allowed. The store holds no cache (it stays free of
        // shared mutable state), so each fallback-allowed read consults the keychain.
        #expect(store.configuredPassword(allowLazyKeychainFallback: true) == "fromkeychain")
        #expect(store.configuredPassword(allowLazyKeychainFallback: true) == "fromkeychain")
        #expect(counter.value == 2)
    }

    @Test func migrateMovesKeychainPasswordIntoFileOnce() throws {
        let url = tempFileURL()
        let deleted = Counter()
        let defaults = UserDefaults(suiteName: "cmux-pw-test-\(UUID().uuidString)")!
        let store = SocketControlPasswordStore(
            environment: [:],
            fileURL: url,
            loadKeychainPassword: { "legacy" },
            deleteKeychainPassword: {
                deleted.increment()
                return true
            }
        )

        store.migrateLegacyKeychainPasswordIfNeeded(defaults: defaults)
        #expect(try store.loadPassword() == "legacy")
        #expect(deleted.value == 1)

        // Second run is a no-op (migration version recorded).
        store.migrateLegacyKeychainPasswordIfNeeded(defaults: defaults)
        #expect(deleted.value == 1)
    }

    /// Reference-typed counter so the `@Sendable` keychain closures can record call counts.
    ///
    /// The keychain closures run inline and synchronously on the test thread while
    /// the store resolves a password; there is no concurrency, and the `.serialized`
    /// suite keeps it that way, so no synchronization primitive is needed.
    private final class Counter: @unchecked Sendable {
        // Mutated only from the single test thread (see the type doc comment).
        private nonisolated(unsafe) var count = 0
        var value: Int { count }
        func increment() { count += 1 }
    }
}

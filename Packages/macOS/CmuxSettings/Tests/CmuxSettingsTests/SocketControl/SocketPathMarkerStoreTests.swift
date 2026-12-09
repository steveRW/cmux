import Foundation
import Testing

@testable import CmuxSettings

@Suite struct SocketPathMarkerStoreTests {
    @Test func matchingMarkersAreClearedAcrossCurrentAndLegacyDirectories() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-marker-store-\(UUID().uuidString)", isDirectory: true)
        let current = root.appendingPathComponent("state", isDirectory: true)
        let legacy = root.appendingPathComponent("legacy", isDirectory: true)
        let tmpMarkerPath = root.appendingPathComponent("tmp-marker").path
        defer { try? FileManager.default.removeItem(at: root) }

        let store = SocketPathMarkerStore(
            bundleIdentifier: SocketPathMarkerFiles.stableBundleIdentifier,
            environment: [:],
            stateDirectory: current,
            legacyDirectory: legacy,
            tmpMarkerPath: tmpMarkerPath
        )
        let socketPath = "/tmp/cmux-marker-store.sock"
        store.record(socketPath)
        #expect(store.markerPaths().allSatisfy { FileManager.default.fileExists(atPath: $0) })

        store.clearIfMatching(socketPath)

        #expect(store.markerPaths().allSatisfy { !FileManager.default.fileExists(atPath: $0) })
    }

    @Test func ownedMarkerDoesNotPublishOrCleanStandaloneDiscovery() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-owned-marker-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let standalone = SocketPathMarkerStore(
            bundleIdentifier: SocketPathMarkerFiles.stableBundleIdentifier,
            environment: [:],
            stateDirectory: root.appendingPathComponent("standalone"),
            legacyDirectory: root.appendingPathComponent("legacy"),
            tmpMarkerPath: root.appendingPathComponent("tmp-marker").path
        )
        let marker = root.appendingPathComponent("hosted/last-socket-path")
        let owned = SocketPathMarkerStore(ownedMarkerURL: marker)
        let first = "/tmp/standalone-fixture.sock"
        let second = "/tmp/owned-fixture.sock"
        standalone.record(first)
        owned.record(second)
        #expect(owned.markerPaths() == [marker.path])
        #expect(try String(contentsOf: marker, encoding: .utf8) == second + "\n")
        owned.clearIfMatching(first)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        owned.clearIfMatching(second)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        for path in standalone.markerPaths() {
            #expect(try String(contentsOfFile: path, encoding: .utf8) == first + "\n")
        }
    }

    @Test func oversizedMarkerIsNeverLoadedOrRemoved() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-marker-oversized-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let store = SocketPathMarkerStore(
            bundleIdentifier: SocketPathMarkerFiles.stableBundleIdentifier,
            environment: [:],
            stateDirectory: root,
            legacyDirectory: nil,
            tmpMarkerPath: root.appendingPathComponent("tmp-marker").path
        )
        let markerPath = try #require(store.markerPaths().first)
        let expectedPath = "/tmp/cmux-marker-oversized.sock"
        let oversized = expectedPath + String(
            repeating: " ",
            count: SocketPathMarkerStore.maximumMarkerBytes
        )
        try oversized.write(toFile: markerPath, atomically: true, encoding: .utf8)

        store.clearIfMatching(expectedPath)

        #expect(FileManager.default.fileExists(atPath: markerPath))
    }
}

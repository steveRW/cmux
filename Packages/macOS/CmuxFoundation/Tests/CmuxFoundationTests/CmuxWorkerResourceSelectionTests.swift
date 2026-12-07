import Foundation
import Testing
@testable import CmuxFoundation

struct CmuxWorkerResourceSelectionTests {
    private struct Fixture {
        let directory: URL
        let host: URL
        let worker: URL
        let plainText: URL
        var paths: CmuxWorkerResourceSelection.Paths {
            .init(workerExecutableURL: worker, plainTextExecutableURL: plainText)
        }

        init() throws {
            let fm = FileManager.default
            directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            host = directory.appendingPathComponent("host")
            worker = directory.appendingPathComponent("worker")
            plainText = directory.appendingPathComponent("paste")
            for url in [host, worker, plainText] {
                try Data("fixture".utf8).write(to: url)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
        }

        func cleanup() { try? FileManager.default.removeItem(at: directory) }
    }

    @Test func hostedSelectionNeverUsesStandaloneFallback() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let selection = CmuxWorkerResourceSelection()
        var preparations = 0
        #expect(selection.selectHosted(f.paths, hostExecutableURL: f.host) { preparations += 1; return true })
        let paths = try #require(selection.resolve { Issue.record("standalone fallback called"); return nil })
        #expect(paths.workerExecutableURL.path == f.worker.resolvingSymlinksInPath().path)
        #expect(paths.plainTextExecutableURL?.path == f.plainText.resolvingSymlinksInPath().path)
        #expect(!selection.selectHosted(f.paths, hostExecutableURL: f.host) { preparations += 1; return true })
        #expect(preparations == 1)
    }

    @Test func ordinaryStandaloneResolutionPreventsLateSelection() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let selection = CmuxWorkerResourceSelection()
        let ordinary = CmuxWorkerResourceSelection.Paths(workerExecutableURL: f.host, plainTextExecutableURL: nil)
        #expect(selection.resolve { ordinary } == ordinary)
        #expect(!selection.selectHosted(f.paths, hostExecutableURL: f.host) { Issue.record("late engine preparation"); return true })
        #expect(selection.resolve { Issue.record("second fallback"); return nil } == ordinary)
    }

    @Test func invalidHostedPathsFailClosed() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let alias = f.directory.appendingPathComponent("host-link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.host)
        let hardLink = f.directory.appendingPathComponent("host-hard-link")
        try FileManager.default.linkItem(at: f.host, to: hardLink)
        let nonExecutable = f.directory.appendingPathComponent("not-executable")
        try Data().write(to: nonExecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: nonExecutable.path)
        let invalid: [CmuxWorkerResourceSelection.Paths] = [
            .init(workerExecutableURL: f.host, plainTextExecutableURL: f.plainText),
            .init(workerExecutableURL: alias, plainTextExecutableURL: f.plainText),
            .init(workerExecutableURL: hardLink, plainTextExecutableURL: f.plainText),
            .init(workerExecutableURL: f.worker, plainTextExecutableURL: f.host),
            .init(workerExecutableURL: f.worker, plainTextExecutableURL: f.worker),
            .init(workerExecutableURL: f.worker, plainTextExecutableURL: nil),
            .init(workerExecutableURL: f.directory, plainTextExecutableURL: f.plainText),
            .init(workerExecutableURL: nonExecutable, plainTextExecutableURL: f.plainText)
        ]
        for paths in invalid {
            let selection = CmuxWorkerResourceSelection()
            #expect(!selection.selectHosted(paths, hostExecutableURL: f.host) { Issue.record("invalid engine preparation"); return true })
            #expect(selection.resolve { Issue.record("unsafe fallback"); return f.paths } == nil)
            #expect(!selection.selectHosted(f.paths, hostExecutableURL: f.host) { Issue.record("retry after rejection"); return true })
        }
    }

    @Test func failedEnginePreparationRemainsRejected() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let selection = CmuxWorkerResourceSelection()
        #expect(!selection.selectHosted(f.paths, hostExecutableURL: f.host) { false })
        #expect(selection.resolve { Issue.record("fallback after engine refusal"); return f.paths } == nil)
        #expect(!selection.selectHosted(f.paths, hostExecutableURL: f.host) { Issue.record("engine retry"); return true })
    }

    @Test func missingStandaloneSelectionLatchesRejection() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let selection = CmuxWorkerResourceSelection()
        #expect(selection.resolve { nil } == nil)
        #expect(selection.resolve { Issue.record("late fallback"); return f.paths } == nil)
        #expect(!selection.selectHosted(f.paths, hostExecutableURL: f.host) { Issue.record("late engine selection"); return true })
    }
}

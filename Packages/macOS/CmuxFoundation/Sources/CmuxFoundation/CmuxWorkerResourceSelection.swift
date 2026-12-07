public import Foundation

/// The application-owned, one-time selection of executable paths for worker clients.
public final class CmuxWorkerResourceSelection: @unchecked Sendable {
    /// Executables used by all terminal paste, simulator and sidebar worker clients.
    public struct Paths: Sendable, Equatable {
        public let workerExecutableURL: URL
        public let plainTextExecutableURL: URL?

        public init(workerExecutableURL: URL, plainTextExecutableURL: URL?) {
            self.workerExecutableURL = workerExecutableURL
            self.plainTextExecutableURL = plainTextExecutableURL
        }
    }

    private enum State {
        case unselected
        case selected(Paths)
        case rejected
    }
    // SAFETY: all mutable state is protected by this lock.
    private let lock = NSLock()
    private var state: State = .unselected

    public init() {}

    /// Selects explicit hosted executables before any client resolves a path.
    /// Invalid paths or failed engine preparation latch rejection; never fall
    /// back to the host executable. The preparation closure must not reenter
    /// this selection. Standalone selection, once resolved, cannot be replaced.
    @discardableResult
    public func selectHosted(
        _ paths: Paths,
        hostExecutableURL: URL,
        prepareEngine: () -> Bool
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard case .unselected = state else { return false }
        state = .rejected
        guard let host = Self.canonicalExecutable(hostExecutableURL),
              let worker = Self.canonicalExecutable(paths.workerExecutableURL),
              let plainTextURL = paths.plainTextExecutableURL,
              let plainText = Self.canonicalExecutable(plainTextURL),
              Self.distinctExecutables(host, worker, plainText),
              prepareEngine() else { return false }
        state = .selected(Paths(workerExecutableURL: worker, plainTextExecutableURL: plainText))
        return true
    }

    /// Returns the selected paths, or selects the ordinary standalone paths
    /// exactly once. A nil standalone result or rejected hosted attempt is
    /// terminal. The fallback closure must not reenter this selection.
    public func resolve(standalone: () -> Paths?) -> Paths? {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .selected(let paths): return paths
        case .rejected: return nil
        case .unselected:
            guard let paths = standalone() else {
                state = .rejected
                return nil
            }
            state = .selected(paths)
            return paths
        }
    }

    private static func distinctExecutables(_ host: URL, _ worker: URL, _ plainText: URL) -> Bool {
        // Also reject hard-linked aliases of the host or either helper.
        let identities = [host, worker, plainText].compactMap { url -> [NSNumber]? in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
            return [device, inode]
        }
        return identities.count == 3 && Set(identities).count == 3
    }

    private static func canonicalExecutable(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        guard (try? canonical.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: canonical.path) else { return nil }
        return canonical
    }
}

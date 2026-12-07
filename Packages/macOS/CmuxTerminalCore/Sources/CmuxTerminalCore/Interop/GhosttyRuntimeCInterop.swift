public import Darwin
public import Foundation
public import GhosttyKit

// lint:allow free-function — @_silgen_name FFI declaration: the symbol is
// exported by libghostty without a public header entry, so it must be declared
// as a bare function signature for the linker to bind.
@_silgen_name("ghostty_surface_clear_selection")
private func cmux_ghostty_surface_clear_selection(_ surface: ghostty_surface_t) -> Bool

/// The one sanctioned seam for libghostty symbols that are linked by name
/// rather than imported through the GhosttyKit header.
///
/// cmux's libghostty fork exports a small number of symbols that are not part
/// of the public `ghostty.h` surface. Each one is declared privately in this
/// file with `@_silgen_name` and exposed as a static member here, so every
/// header-less FFI binding in the codebase lives behind a single type instead
/// of being scattered as bare function declarations.
// lint:allow namespace-type — sanctioned FFI seam: a holder for header-less
// @_silgen_name libghostty bindings; there is nothing to instantiate.
public struct GhosttyRuntimeCInterop {
    private static let initializationLock = NSLock()
    nonisolated(unsafe) private static var initializationResult: Int32?

    /// Immutable resource and identity inputs supplied by the application
    /// owner before any config parsing or terminal runtime is initialized.
    /// Engine resources may live separately from cmux's own CLI and scripts.
    public struct HostedContext: Sendable, Equatable {
        public let resourceDirectory: URL
        public let engineResourceDirectory: URL
        public let bundleIdentifier: String

        public init(resourceDirectory: URL, engineResourceDirectory: URL, bundleIdentifier: String) {
            self.resourceDirectory = resourceDirectory
            self.engineResourceDirectory = engineResourceDirectory
            self.bundleIdentifier = bundleIdentifier
        }
    }

    nonisolated(unsafe) private static var preparedHostedContext: HostedContext?
    // libghostty borrows C argv for its global state. Retain the small
    // synthetic vector for the lifetime of the process, just as the normal
    // process argv remains valid. Never hand it a temporary Swift buffer.
    nonisolated(unsafe) private static var hostedArguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?

    private init() {}

    /// Select the hosted route exactly once before any engine caller. A
    /// rejected initial hosted request remains hosted and fails closed;
    /// subsequent initialization must not fall back to standalone mutations.
    /// The owner must call this before creating the original app services.
    @discardableResult
    public static func prepareHostedInitialization(_ context: HostedContext) -> Bool {
        guard Thread.isMainThread else { return false }
        initializationLock.lock()
        defer { initializationLock.unlock() }
        guard initializationResult == nil, preparedHostedContext == nil else { return false }
        preparedHostedContext = context
        guard hostedPrerequisitesSatisfied(context) else {
            initializationResult = 1
            return false
        }
        return true
    }

    public static var hostedContext: HostedContext? {
        initializationLock.lock()
        defer { initializationLock.unlock() }
        return preparedHostedContext
    }

    private static func environment(_ key: String) -> String? {
        getenv(key).flatMap { String(validatingUTF8: $0) }
    }

    /// The host owns process-wide policies. Reject incompatible locale or
    /// resource settings instead of rewriting them at lazy-load time.
    /// The unchanged engine still performs its own C initialization;
    /// compatibility of its signals and FD behavior is a host qualification.
    private static func hostedPrerequisitesSatisfied(_ context: HostedContext) -> Bool {
        guard context.resourceDirectory.isFileURL, context.engineResourceDirectory.isFileURL,
              !context.bundleIdentifier.isEmpty,
              environment("LANG")?.isEmpty == false,
              environment("LC_NUMERIC") == "C",
              environment("LC_ALL")?.isEmpty != false,
              setlocale(LC_NUMERIC, nil).map({ String(cString: $0) }) == "C"
        else { return false }

        // Resolve the environment into a separate locale object, without
        // mutating the host's global locale. Its effective categories must
        // already match the process categories the engine will reapply.
        guard let candidate = newlocale(LC_ALL_MASK, "", nil) else { return false }
        defer { freelocale(candidate) }
        let categories: [(Int32, Int32)] = [
            (LC_COLLATE, LC_COLLATE_MASK), (LC_CTYPE, LC_CTYPE_MASK),
            (LC_MESSAGES, LC_MESSAGES_MASK), (LC_MONETARY, LC_MONETARY_MASK),
            (LC_NUMERIC, LC_NUMERIC_MASK), (LC_TIME, LC_TIME_MASK)
        ]
        for (category, mask) in categories {
            guard let current = setlocale(category, nil),
                  let expected = querylocale(mask, candidate),
                  String(cString: current) == String(cString: expected)
            else { return false }
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: context.resourceDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        isDirectory = false
        guard FileManager.default.fileExists(atPath: context.engineResourceDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        let expectedEngineResources = context.engineResourceDirectory.standardizedFileURL.resolvingSymlinksInPath()
        // The ReleaseFast engine uses an existing explicit launch env first,
        // then discovers terminfo adjacent to the host's app resources. Do
        // not set GHOSTTY_RESOURCES_DIR here or use cmux's module resource
        // root as an implicit process-global override.
        if let explicit = environment("GHOSTTY_RESOURCES_DIR"), !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path == expectedEngineResources.path
        }
        guard let hostResources = Bundle.main.resourceURL,
              FileManager.default.isReadableFile(atPath: hostResources.appendingPathComponent("terminfo/78/xterm-ghostty").path)
        else { return false }
        return hostResources.appendingPathComponent("ghostty", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path == expectedEngineResources.path
    }

    /// Initializes libghostty once for the process.
    public static func initialize() -> Int32 {
        initializationLock.lock()
        defer { initializationLock.unlock() }

        if let initializationResult {
            return initializationResult
        }

        if let context = preparedHostedContext {
            guard Thread.isMainThread, hostedPrerequisitesSatisfied(context),
                  let program = strdup("cmux") else {
                initializationResult = 1
                return 1
            }
            let arguments = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: 2)
            arguments.initialize(repeating: nil, count: 2)
            arguments[0] = program
            hostedArguments = arguments
            // Do not parse the host application's arguments, remove its
            // environment keys, or pin its locale from this Swift layer.
            let result = ghostty_init(1, arguments)
            initializationResult = result
            return result
        }

        if getenv("NO_COLOR") != nil {
            unsetenv("NO_COLOR")
        }

        let result = ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv)
        // ghostty_init applies the user's locale. Config parsing can now be the
        // first caller, before GhosttyApp's own re-pin, so restore the
        // CoreUI-safe numeric locale here for every caller.
        _ = setlocale(LC_NUMERIC, "C")
        initializationResult = result
        return result
    }

    /// Clears the active selection on a runtime surface.
    ///
    /// Mirrors `ghostty_surface_clear_selection` from the cmux libghostty
    /// fork. The surface pointer must be a live `ghostty_surface_t`; passing a
    /// freed pointer is undefined behavior, exactly as with any other ghostty
    /// C call.
    ///
    /// - Parameter surface: The live runtime surface to clear.
    /// - Returns: Whether the runtime cleared a selection.
    @discardableResult
    public static func clearSelection(_ surface: ghostty_surface_t) -> Bool {
        cmux_ghostty_surface_clear_selection(surface)
    }

}

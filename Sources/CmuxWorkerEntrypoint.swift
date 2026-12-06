import CmuxSidebarInterpreterClient
import CmuxSidebarRemoteRender
import CmuxSimulator
import CmuxSimulatorWorker
import Darwin

/// Routes an isolated worker process without entering normal app startup.
struct CmuxWorkerEntrypoint {
    /// Keep declaration order aligned with the standalone router's original
    /// precedence. Worker-only processes require one unambiguous mode instead.
    enum Mode: CaseIterable {
        case paste, simulator, render, interpreter

        var argument: String {
            switch self {
            case .paste: TerminalPastePreparationWorkerClient.workerModeArgument
            case .simulator: SimulatorWorkerClient.workerModeArgument
            case .render: RenderWorkerClient.workerModeArgument
            case .interpreter: InterpreterClient.workerModeArgument
            }
        }
    }

    private let arguments: [String]

    /// Creates a worker router for one process argument snapshot.
    init(arguments: [String]) {
        self.arguments = arguments
    }

    /// Preserve the original standalone app's worker selection behavior.
    var standaloneMode: Mode? {
        Mode.allCases.first { arguments.contains($0.argument) }
    }

    /// A dedicated helper may enter exactly one worker, never the GUI.
    /// argv[0] is not an option. Repeated flags are also ambiguous.
    var workerOnlyMode: Mode? {
        let requested = arguments.dropFirst().compactMap { argument in
            Mode.allCases.first { $0.argument == argument }
        }
        guard requested.count == 1 else { return nil }
        return requested[0]
    }

    /// Runs the requested worker instead of continuing normal app startup.
    func runIfRequested() {
        guard let mode = standaloneMode else { return }
        run(mode)
    }

    /// Entry for a separately packaged worker executable. No GUI fallback
    /// and no application composition, even with malformed mode arguments.
    func runWorkerOnly() -> Never {
        guard let mode = workerOnlyMode else {
            fputs("cmux worker requires exactly one worker-mode argument\n", stderr)
            exit(64)
        }
        run(mode)
    }

    private func run(_ mode: Mode) -> Never {
        switch mode {
        case .paste:
            exit(TerminalPastePreparationWorker().run(arguments: arguments))
        case .simulator:
            runSimulatorWorker()
        case .render:
            runSidebarRenderWorker()
        case .interpreter:
            runSidebarInterpreterWorker()
            exit(0)
        }
    }
}

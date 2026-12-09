# Native hosting feasibility probe

This development-only probe does not change cmux's executable, Xcode project,
settings, CLI, or standalone application behavior. It is not a native cmux
adapter or a terminal feature. The question is whether the exact GhosttyKit
engine can be loaded on demand in a separately owned AppKit process, create a
real surface, exchange input with a disposable PTY child, present a tokened
Metal frame and free its runtime without replacing the host window, menu or
delegate.

Baseline: cmux 3ba013ed9d312f5f683906879708d1443d04ec41, Ghostty
ef4f1570d62117ebc51e3b0f07ad4f34032267b6. Use the already verified prebuilt
GhosttyKit obtained by setup.sh. On a trusted macOS checkout with the
dependencies set up:

```sh
python3 scripts/verify-local.py
python3 scripts/native-host-probe/test_select_archive.py
bash scripts/probe-native-ghostty-host.sh
```

The first Mac attempt at e100cfd2 stopped before compilation because the
prebuilt XCFramework declares `ghostty-internal.a`, not `libghostty.a`. The
probe now selects the unique macOS slice for the current architecture from
`Info.plist`, checks the source/build stamps and archive architecture, and
prints phase diagnostics. Portable manifest regression tests cover the observed
filename, wrong slices, ambiguous entries, missing files and invalid stamps/paths.
No cache or upstream build changes are needed.

The script compiles two independent Objective-C binaries (the host links no
Ghostty symbols), packages and ad-hoc signs a unique temporary app and bundle,
verifies signatures, and executes only the isolated fixture host. It uses an
explicit empty/default engine configuration, a disposable home and fixed
shell script. Clipboard and app-level actions are denied in this fixture.
Real IO and renderer callbacks deliver copied events to the main queue; the
only timer is a failure deadline. The outer launcher bounds a stuck process.
A successful result does not prove exact rendered text, keyboard/IME behavior,
full cmux workspace/menus, worker routing, global state isolation, or safe
shutdown of the full application. Native Mac execution is required; source
inspection alone is not a passing test.

At 29584a01 the Mac compiled and signed both binaries, dynamically loaded the
engine and created a real 79 x 20 surface; the host survived teardown. The PTY
round-trip and render token were not observed before the deadline. The pinned
engine's Darwin command wrapper prepends `exec -l` to shell commands, so the
fixture now uses the config's `direct:/bin/sh ../fixture.sh` form instead of
a nested exec. The engine still uses the OS login wrapper; the direct command
does not invoke a login shell or expand a caller command. Child marker files
in the disposable working directory and PTY byte counts distinguish startup,
IO and renderer failures. Native rerun required.

The full native adapter still requires a source-grounded lifecycle boundary.
The standalone cmuxApp initializer performs password migration, CLI forwarding,
Rosetta relaunch, process environment changes, settings/auth/service composition,
appearance/language setup and delegate attachment. It cannot simply be invoked
inside another host. CmuxMain routes worker flags before SwiftUI startup;
worker re-execution must continue to target a dedicated executable, not the
host's executable. Audit all worker launchers, resource lookup, socket/CLI
identity, defaults, global monitors, session shutdown and Xcode target linkage
before sharing the actual existing window/workspace owner. Do not silently
substitute this engine probe for the full original application.

## First passing Mac result and remaining boundaries

At 9d954809087069695e8f0c4cc46722c1ca00b8c9 the independent signed host
reported RESULT: PASS: lazy load, 79 x 20 terminal, actual child startup and
exact committed input, distinct PTY response, tokened Metal frame, surface
cleanup and original host delegate/menu/window preservation. Both child
markers were present. The short-lived child exit warning is consistent with
the pinned Surface.zig childExited policy: Darwin short runtimes are treated
as abnormal regardless of exit code because login-wrapper status detection is
unreliable. The sandbox extension warning remains unexplained; do not infer
clean child exit status or exact rendered text.

The next observational fixture reports process-state differences before engine
load, after loading the bundle, after surface initialization and after teardown:
SIGPIPE disposition/flags, locale, descriptor limits, working directory and
changed environment key names (not values). It does not restore globals,
assert their isolation or qualify full CMux. Pinned Ghostty global.zig sets
SIGPIPE to ignore, initializes locale and raises descriptor limits, and owns
process-wide initialization state. CMux's GhosttyApp.initializeGhostty also
mutates NO_COLOR and SHELL. These are not host-neutral by default.

## Full application seam — preliminary source audit

Reuse AppDelegate.createMainWindow (10689 ff. at the baseline), not a new
terminal UI: it builds the original TabManager, ContentView environment,
CmuxMainWindow, MainWindowHostingView, MainWindowController, and registers
the real window context, persistence and close routing. It depends on the
existing app composition, including socket reservation, settings, shared
notification/configuration stores, cloud coordinator, and terminal controller.
The AppDelegate object itself is not yet safe to instantiate in the host:
its initializer and property initializers resolve Bundle.main identity,
support paths, UserDefaults.standard and service owners; configure starts
additional cloud/services work. cmuxApp.init performs migrations, process
routing, environment and delegate setup; never invoke it wholesale in EP.

The standalone CmuxMain.runStartup owns process policy and worker routing.
CmuxWorkerEntrypoint dispatches paste, simulator, render and interpreter
worker modes. TerminalPastePreparationWorkerClient's shared factory,
RenderWorkerClient+ReexecSelf, InterpreterClient+ReexecSelf and
SimulatorWorkerClientFactory default to Bundle.main.executableURL or argv[0].
Existing executable-URL injection seams should be reused; the native module
must target a dedicated signed CMux worker executable, never re-execute EP.
No worker routing, user settings, production app, host or target changes in
this observational checkpoint. Audit remaining call sites, composition,
resources, window focus, process globals and termination before implementation.

## Explicit worker routing preparation

The 5059b69d Mac probe passed again. Loading alone changed none of the
monitored settings. Initialization and teardown retained SIGPIPE ignored
(previously default) and LC_ALL en_US.UTF-8 (previously C). No changed
environment keys, descriptor limits, cwd, or SIGPIPE flags were reported.
The actual CMux GhosttyRuntimeCInterop and GhosttyApp initialization also
pin LC_NUMERIC to C, remove NO_COLOR, and set SHELL; config color parsing
can initialize the engine before a terminal window. EP's source inventory
finds only SO_NOSIGPIPE on its native browser control socket, not a process
signal or locale policy. These are observations, not authorization to
change host process policy.

The exact Mac git grep inventory located paste snapshot and preparation in
GhosttyTerminalView, simulator factory in SimulatorPanel, and render factory
in RemoteCustomSidebarHost. No production interpreter reexec caller was
found. The first routing change adds explicit mode-routed interpreter and
render client factories, makes the remote sidebar's lazy client factory an
injected constructor dependency, and exposes the existing paste snapshot
client with explicit executable ownership. Standalone defaults are unchanged;
the simulator already supports explicit executable URL injection. Focused
sidebar client tests exercise real fixture subprocesses at explicitly selected
paths and verify the worker mode arguments. This is preparation, not a wired
native CMux worker target. The native composition still must supply its own
signed worker executable and plain-text helper paths to every caller. Do not
fall back to the host's main executable in the hosted configuration. Other
main-binary assumptions (crash breadcrumbs, terminal identity, remote session
build information) require distinct identity/resource review.

## Worker routing qualification and dedicated entry contract

At 9c9aa4c1 the Mac static preflight passed all 17 checks, including syntax
parsing six Swift files. The two existing fixture products built and Swift
Testing executed both new explicit-worker tests successfully (2/2). This
qualifies the explicit interpreter/render client interface, not the eventual
native module's helper binary or its paste and simulator paths.

The next change centralizes worker selection in the existing
CmuxWorkerEntrypoint. The standalone path retains the original precedence and
no-worker return. The future dedicated helper has a non-returning entry:
exactly one recognized mode flag (excluding argv[0]) is required; missing,
unknown-only, duplicate, and conflicting worker modes exit with usage status
64 instead of falling through to app launch. All four existing worker loops
remain the dispatch destinations. Three app-host regression tests cover
selection, ambiguity rejection, and unchanged standalone precedence/paste
arguments. This commit does not yet build or install a helper, alter host
process settings, or change CmuxMain's standalone startup sequence.

## Dedicated worker executable build variant

At 1041c1a2 all 17 static checks and tagged standalone build-only validation
passed on the Mac (124 seconds, no running application/tag changes). The
three app-host selection tests remain unexecuted.

The existing app target now has an explicit CMUX_WORKER_ONLY compile-time
entry. It retains the worker process's descriptor and AppKit exception
policy, bypasses ordinary GUI composition, and calls the nonreturning
worker-only router. No argument can select normal GUI startup in this variant.
The standalone compilation path is unchanged. The build-only development
option --worker-only-probe selects that variant only for the cmux target,
uses the normal tagged staging and signing flow, verifies the actual
executable and runs its worker entry probe before cleanup. The first
invocation uses the real interpreter mode and checks a worker-only stderr
marker before trying malformed modes; verifies framed interpreter output,
invalid selection status, paste request rejection/ready byte and renderer
EOF. It does not access the personal clipboard or launch a simulator.
The explicit factory is also passed through CustomSidebarSurface, preserving
the default for existing standalone callers. Hosted application composition
must supply the real worker URL at the app-owned call sites.

This uses the same source graph to avoid duplicating the worker implementations
or immediately splitting the tightly coupled paste planner into another target.
The probe variant is a development executable, not the final packaged helper;
production helper packaging/resource paths, signing, simulator/actual paste
and render behavior and hosted composition remain open. No EP process policy
or native module catalog changes.


## Window-owned sidebar render worker identity

At 2aa33d75 the isolated signed worker-only variant passed all nine runtime
assertions on the Mac (928 seconds, all 17 static checks passed, no running
app, daemon or tag state changed). Simulator and full paste/render behavior
remain unqualified. The actual left sidebar, right sidebar and custom pane
render mounts all have the window's TabManager available. Supply the existing
explicit RenderWorkerClient factory through that owner, with an immutable URL
constructor parameter. Standalone default resolution is unchanged. The
future hosted composition must supply its qualified signed helper explicitly;
this is not a hosted composition or helper packaging implementation. No new
global service, fallback retry, or process-policy mutation is introduced.
The existing package fixture proved the explicit executable route; native
compilation and actual view mount coverage remain required for this wiring.

The pasteboard service and surface dependency bundle are existing static
transitional composition owners used throughout the app (not just terminal
views). Do not duplicate their state or replace ordinary clipboard consumers.
Both snapshot and preparation worker paths need an explicit owned executable,
and preparation must also resolve the existing plain-text helper. Simulator
creation and restore route through Workspace+SimulatorPane and the existing
SimulatorPanel factory. Audit their owner initialization order and ownership
scope before moving these seams; do not fall back to the host executable.

## Simulator and paste worker composition preparation

At 32cf372a the Mac passed 17/17 static checks and the warm standalone
build-only in 305 seconds; all three sidebar call sites forwarded to the
window-owned factory. No actual sidebar mount or app-host test was run.

Use the same immutable worker executable URL for sidebar and simulator
clients. The existing TabManager passes it through all four workspace
construction paths (normal creation, detached-surface workspace, restoration
and restore fallback); Workspace preserves the value through detach/attach.
Both existing simulator panel creation paths supply it to the original
SimulatorPanel factory. The existing location and camera cleanup ownership
scopes, injected test clients, restart behavior and standalone defaults are
retained. No new worker, simulator API, or runtime ownership policy.

Extract the existing pasteboard and image preparation construction into
explicit-URL factory methods on their existing GhosttyApp composition owner.
Standalone still constructs the same one shared pasteboard service, retains
the preparation lane, prewarmed plain-text helper, request deadlines, cleanup
and full-worker fallback behavior, and uses its original bundle paths. These
methods are preparation for hosted composition, not permission to create a
second clipboard service; the hosted path must wire the single shared owner
before any consumers and must not fall back to the host executable. The
existing static accesses remain until that composition is safely established.
Native compile and actual simulator/paste behavior remain unqualified.


## Relocated helper packaging qualification

At c0db5bd3 Steve recovered the successful Mac logs: the simulator factory's
selected disposable executable test ran and passed (one Swift Testing test),
and the warm standalone build-only passed in 277 seconds without replacing
the running app, daemon or tag state. The static preflight transcript was not
recovered. No actual simulator or clipboard operation was qualified.

The next worker-only probe additionally constructs a disposable helper app
at a different path using the already built worker-only Mach-O, its existing
Frameworks directory and conservative Resources closure. The original
plain-text paste helper is copied to its own explicit resource path; unrelated
Resources/bin commands are omitted. A fresh minimal helper Info.plist gives
the fixture a unique identity, without inheriting the standalone app's URL
handlers or startup metadata. Existing framework signatures are preserved;
both the helper and its plain-text executable must pass strict verification.
Reject links escaping the relocated bundle. The test executes the same real
interpreter, invalid-mode, paste-validation and render-EOF probes at the
relocated path with a scrubbed environment, plus the plain-text helper's
argument rejection before any pasteboard access. It reports linked libraries
for the subsequent dependency review and deletes the entire fixture.

The helper shape in this probe is a test fixture only, not a new EP native
module architecture or an approved production layout. The worker-only
variant still uses the full app source graph and conservatively retains
resources outside bin; size reduction and exact resource closure for full
simulator/paste/render behavior remain open. No helper is installed or
exported, no host module is registered, no production signing or entitlement
change is made. A development-only ad-hoc signature is not release signing.


### Relocation probe correction

The Mac qualification at ec2ad8b2 compiled successfully, passed 16 static
checks (Swift syntax skipped because no Swift changes), the original nine
worker checks, executable-copy and bin inventory assertions, and strict
relocated signature verification. The reload stopped after 56 seconds at
our containment assertion, before relocated execution. Resolve the temporary
root as well as the executable: on macOS /var aliases /private/var. The same
log also exposes Xcode's split Debug executable (original basename, sibling
.debug.dylib and __preview.dylib). Preserve the basename and signed sibling
companions if present, verify each, and report the debug library dependencies
alongside the executable's. Do not change install names, build flags, production
layout or signing policy to get the probe to pass. No Swift changes.


## Original application-image load feasibility

At 488d743f the Mac passed the signed original and relocated worker probes
(9/9 each), both signed Debug companions and all packaging checks, plain-text
missing-mode rejection, and clean tagged build-only completion in 69 seconds.
No real simulator or full clipboard/render operation has been qualified.

The next development-only probe uses the already compiled worker-variant Debug
image, which contains the original full application source graph. Copy its
signed debug dylib to a disposable native bundle and use an independent AppKit
host with the existing framework closure. The host loads via NSBundle, checks
registered original AppDelegate and CmuxMainWindow classes, and checks its own
delegate, menu, window inventory and activation policy remain unchanged. Report
newly loaded images and reject non-system images outside the disposable host.
Do not call main, initialize the original app delegate, launch a CMux window,
start any workers or unload the image. Use an isolated child environment and
clean up the fixture. The existing Debug image is a feasibility input, not a
production module target, principal ABI, approved resource layout or hosted
startup implementation. Actual app-level composition, scoped storage, worker
ownership, and final signing remain open. EP remains untouched.


### Application image discovery correction

At 1029dfd4 the independent fixture compiled, signed and strictly verified;
NSBundle loadAndReturnError returned success and isLoaded was true. The
objc_copyClassNamesForImage query returned zero and the original probe stopped
before checking host sentinels. Actual image mapping and class registration
were not independently demonstrated. Match the canonical dyld path against
the exact expected executable and pre-load image inventory; use the actual
dyld spelling for diagnostic enumeration. Resolve the exact qualified Swift
class names (cmux_DEV or cmux), require their expected superclass and verify
image provenance using class_getImageName or dladdr. Report all host sentinel
and new-image checks even if discovery fails. Do not instantiate the classes,
call the entry point, or weaken the assertion to accept a similarly named
class. This correction changes only the independent load-only probe.


## Unmodified Ghostty process-policy matrix

Retain the exact CMux-selected Ghostty source pin and existing GhosttyKit
build configuration. No EP Desktop, standalone runtime, or dependency
source changes. Run `./scripts/probe-native-ghostty-host.sh --policy-matrix`
on the Mac. Three fresh signed disposable hosts exercise missing locale
variables, explicit UTF-8 with low inherited soft descriptor limit, and
a candidate aligned locale/SIGPIPE policy before AppKit startup. All
retain real PTY round-trip and Metal token checks. The compiled terminal
fixture checks default SIGPIPE, surface-only environment and engine
resource path; reports locale and descriptor limits. The independent
host verifies EPIPE and a real signal-reset subprocess death by SIGPIPE.

Require unchanged process snapshot on bundle load, unchanged cwd/hard
limit, nondecreasing soft limit, and no unexpected environment keys
after init and teardown (LANG/LANGUAGE observational in unaligned cases).
The aligned case additionally requires unchanged locale, signal
disposition and environment; flags and soft limit remain observational.
NO_COLOR is a synthetic sentinel, not evidence about CMux Swift startup.
No user configuration or actual account state is used. This is a raw
engine fixture, not a production process-policy decision or actual
mixed-module qualification. Native execution pending.


## Hosted Swift startup ownership

The Mac raw engine policy matrix passed 3/3 at b64a5d2d; the separate host
policy and existing native-module regression are qualified. Keep the pinned
engine unchanged. The actual CMux Swift interop now has a one-time hosted
context selection before any config or runtime caller, with distinct CMux
resource root, expected engine resources and logical bundle identifier.
Reject late selection or incompatible effective locale/resource inputs.
The hosted branch supplies process-lifetime synthetic argv, not host CLI
arguments, and avoids standalone NO_COLOR removal and numeric re-pin.
The original GhosttyApp also skips process SHELL/NO_COLOR mutation and
numeric re-pin in this route; resolved shell remains per-surface. Actual
native surface assembly uses the owned CLI/script directory and identifier
instead of the host bundle. A nonempty inherited NO_COLOR becomes empty
only in that surface unless explicit configuration supplies a value.
This is not a claim that every client treats empty as absent.

Engine resource discovery remains the unmodified ReleaseFast path: a
matching preexisting launch environment or actual app Resources/terminfo
sentinel and adjacent ghostty directory. Never mutate global resource env
during hosted initialization. Hosted callers must establish compatible
process policy before selection; engine's internal initialization remains
unchanged. No original AppDelegate/window has been instantiated. Actual
config discovery/storage, worker owner hookup, CLI/socket and production
resource packaging are still open. The host context is a seam for the
original application owner, not a standalone replacement or registration.

Run `bash scripts/probe-native-ghostty-interop.sh` to compile the actual
Swift CInterop against the pinned archive and run five fresh-process cases:
aligned hosted init with a host CLI action argument, bundled resources
without a global override, wrong resources, wrong numeric locale, and
standalone init followed by late selection. A rejected initial context is
latched as failed, including if the fixture later repairs its locale.
Require the exact final case receipt, not exit zero alone. The existing
tagged standalone build-only verifies original app and surface wiring.
Neither test has executed on macOS yet; no full application qualification.

### Darwin locale SDK correction

At 559c507c Mac static preflight passed 17/17, but the independent Swift
compile failed: the macOS 26.5 SDK does not import LC_ALL_MASK or querylocale
into Swift. A package-local C target now includes xlocale.h explicitly,
compares all six categories against a separate environment-derived locale,
and frees it without changing process/thread locale. The independent probe
compiles and links the same C source used by the app package. A sixth
fresh-process case changes LC_TIME in the environment without changing the
process time category and requires refusal plus a latched failure after
repair. Re-run the original focused command, then the tagged app build.
No Ghostty dependency or EP policy changes. Native qualification pending.


## Original application worker ownership

At 64f4c3dc the Mac static preflight passed 17/17, the actual signed
Swift/Darwin/engine interop fixture passed 6/6 cases, and the tagged
standalone build-only completed in 704 seconds without changing running
app, daemon or tag state. The actual original application window has not
been hosted yet. The original AppDelegate.createMainWindow constructs the
real TabManager, ContentView and CmuxMainWindow. Its worker path had still
been implicit. Bind the app-owned full and plain-text helpers exactly once
before any original app services, together with the already-qualified
engine context. The shared pasteboard/preparation services and default
TabManager/Workspace constructors all resolve the same selection. The
original new-window path inherits its bootstrap manager's worker identity.
Reject late selection, failed engine preparation, missing/nonexecutable
helpers and aliases (including symlinks and hard links) of the host or each
other. Standalone resolution keeps the original bundle paths. The hosted
owner must abort startup if preparation returns false; the getter is an
invariant, not a recoverable host API. Signature/package containment remains
an owner/packaging obligation, not a claim of this executable-path check.

Five Swift Testing cases of the exact new resource-selection and test
sources passed in a minimal isolated Linux Swift 6.2.1 package with the
CmuxFoundation Swift 6 language/import flags. Native package and original
app compilation, actual worker invocation and window hosting remain open.
The next owner must address the original delegate's initializer (session
launch sentinel, watchdog, theme sync, sudo broker), configure (cloud/auth,
mobile, automation and global lifecycle observers), register/close (socket,
window/session persistence) and the many standard defaults and Bundle.main
consumers before instantiating the original application in the EP process.
Do not call cmuxApp.main, replace NSApp.delegate, launch the standalone
composition root, or silently install a second defaults domain globally.


## Original delegate composition and session ownership

The original AppDelegate now accepts an explicit session repository, the
matching preferences suite for session geometry/recovery markers, and a
live socket-configuration provider. Standalone construction retains its
existing repository identity, defaults, access mode and socket path. The
original geometry cache, autosave writer, previous-generation recovery and
crash-only removal paths all use the injected session defaults. The existing
socket reconciliation route reads the provider at each invocation, retaining
its original transport, authentication and live-setting behavior. A focused
app-host regression seeds an isolated backup and recovery marker, exercises
the original delegate recovery route, checks the process marker is untouched,
and verifies live socket resolution without binding a socket.

Split the original delegate initialization's process-startup tail from its
construction and separate the initial window dependency wiring from the
standalone configure method's service startup. No change to standalone
startup order, no second window graph, no new principal yet. This is an
ownership refactor, not permission to construct this delegate in EP Desktop:
the explicit constructor still runs standalone lifecycle, and other eager
properties, defaults, file locations, CLI discovery, socket transport state,
SwiftUI preferences, auth and app-wide hooks remain to be scoped. The
standalone test defaults swizzle must never be used by the hosted module.
Native qualification pending.


## Detached original delegate construction

The delegate has an explicit detached-module construction mode, which is
not a production principal or an activated application. In that mode the
original delegate does not install itself as AppDelegate.shared, attach
itself as surface route retirer, capture the standalone session launch
sentinel, start the process hang monitor or AgentChatThemeSync, construct
its standalone sudo broker, or allocate its process-forcing termination
watchdog. Process callbacks (launch, reopen, activation, unhide, Dock,
external URLs, quit, teardown and updater relaunch) and the original
standalone configure path refuse or return without running standalone
services. Quit reply and destructive asynchronous standalone cleanup paths
are independently guarded. The original delegate's SSH clipboard trust and
cloud banner store use the explicitly supplied preferences suite.

The focused existing app-host test now constructs the detached original
delegate and checks the application delegate, menu, activation policy,
window identities, shared CMux delegate and standard defaults identity
remain unchanged. It also exercises the detached quit/reopen/Dock/launch
callbacks and writes an owner-only banner dismissal, in addition to actual
session recovery and live socket resolution. This does not prove that every
eager original service or later window path is safe in an arbitrary host;
those remain unqualified. No hosted activation API is provided yet.

Termination design constraint: the host's existing prepare/validate/commit
protocol requires all approvals and final readiness checks before commit.
CMux's standalone terminate-later path detaches and can kill remote tmux
sessions, rolls back simulator state, saves the final session, terminates
agents, drains persistence and can veto on cleanup failure. Do not call
that path during hosted prepare, or arm the standalone force-exit watchdog.
A scoped module teardown path must preserve the host's veto contract and
address asynchronous cleanup without changing shared host policy implicitly.


## Original window graph and hosted close boundary

The detached delegate can now accept an explicit settings runtime and retained
notification collaborator. The original createMainWindow path uses the
owner's preferences for TabManager typed settings, workspace customization,
close warnings and initial sidebar geometry, the owner JSON store's file for
the per-window CmuxConfigStore, and the same defaults for SwiftUI AppStorage.
ContentView's four explicit standard-defaults reads/writes now use that
window's store; it reads the explicit notification collaborator without making
it an observed property. Standalone creation keeps its original config path.
The actual CmuxMainWindow, MainWindowController, ContentView, TabManager and
terminal graph remain the original implementation.

Detached creation requires prepared dependencies and explicit shared-owner
attachment; it does not invoke standalone configure or startup restore,
socket/mobile activation, global accessory startup scans, update checks or
whole-process activation. Exact window/controller identity controls
registration, decoration and close, not a potentially colliding identifier.
The last-window close uses the original running-work safety policy without
requesting NSApplication termination. The module quit shortcut passes to
the host. The app-host regression constructs the real original window using
an isolated preferences suite and config file, checks manager and config
identity, rejects a foreign same-identifier window, tests cancel/accept of a
running-terminal close and retires the original graph without closing the
sentinel or changing host menu/delegate/activation/defaults identity.

This is an isolated original-app window qualification seam, NOT the
production hosted principal or independent-host UI qualification. The
app-host test intentionally reuses the original notification/terminal
singletons in the isolated original app test process. Hosted config
parsing, notification persistence/delivery, settings outside this root
(including default-argument consumers and separately hosted accessories),
socket marker/password state, other process-wide hooks, full standalone
service parity, owned history and asynchronous teardown require further
scoping. Do not register or activate CMux in EP Desktop yet. Native
compilation and focused test execution are pending.

The focused window regression drives the actual AppKit performClose path for
both cancellation and confirmation. The modal response is revalidated
against the exact registered owner before close. Hosted window presentation
does not request unhide or application activation. Standalone creation
continues to choose its original notification singleton and config path.


## Original closed-item history ownership

At 46db3b13 the Mac passed static preflight 17/17 and the actual original
application and test target build-for-testing (exit 0). No native tests ran.
The detached window composition now requires an explicitly retained history
store in addition to settings and notifications. Original shared history call
sites resolve through the already attached CMux AppDelegate; the standalone
store retains its original lazy bundle-derived file path. Direct delegate
operations use that delegate's own store. An attached detached delegate without
prepared history is an invariant failure, not permission to read standalone
history. The module owner must supply an isolated persistence file and keep the
attached CMux delegate alive until its window graph and asynchronous callers
are quiescent. This is the existing single attached CMux owner, not support
for multiple concurrent CMux application owners or a new process policy.
The original history algorithms,
capacity, restore and persistence paths remain unchanged.

The existing focused window regression now also checks the explicit history
identity, persistence to a disposable file, reload, and preservation of the
previous standalone history revision and shared identity after detachment.
This does not yet qualify actual closed-panel/window recording or recovery in
an independent host. Chief feature gating, notification observation, restorable
agent index, storage packaging, and asynchronous teardown still require review.
Native compilation and actual test execution of this change are pending.


## Notification focus and hook configuration ownership

At 9b70117f the Mac passed the complete selected static recipe (17/17),
including four Swift files, and original application/test build-for-testing
with exit 0. No app-host tests executed. The existing notification focus
policy now resolves the attached detached owner's session defaults for the
suppress-when-focused and sound-when-focused preferences. The focused-window
check for a detached owner uses exact owned AppKit identity rather than the
standalone identifier convention. The existing standalone focus behavior is
unchanged. Desktop hook resolution uses the owner's window config, or the
owner's prepared global JSON path when no window context exists. An unprepared
detached owner fails closed; no fallback to standalone config. A detached
hook request resuming after an await refuses a changed attached owner.

The original-window regression adds deterministic owned/foreign-same-ID,
inactive and absent-window focus checks and validates owner defaults and
hook path selection. The detached-construction regression checks an unprepared
owner cannot resolve standalone hook configuration. This is a policy seam,
not a fully hosted notification service: feed/tombstone persistence, shared
notification store construction, native OS authorization/delivery, Dock badge,
phone forwarding, sound resources and async teardown still need ownership.
Native compilation and test execution are pending.


## Detached qualification notification data graph

At 9f84e7d2 Steve's native build-for-testing passed, including 17/17 static
checks; no native app-host tests ran. The existing notification store now
accepts explicit defaults and feed URL. Original shared callers resolve the
attached detached delegate's retained store; standalone retains its original
lazy singleton, default file and process services. Detached preparation rejects
the standalone store and mismatched preferences identity. Dismissed UUIDs,
feed persistence, active notifications and unread projections use the owned
instance. A feed drain waits for pending load/write tasks after admission stops;
its completion does not guarantee a successful disk write.

This is an explicitly qualification-only composition, not production delivery.
Within the store it refuses standalone OS authorization, scheduling, removal,
settings prompts, Dock badge updates, sound/command feedback and mobile/event
fan-out. The original-app test borrows the existing notification-center service
as an inert dependency; an independent host must supply the proper service and
route native notifications/categories/replies, sound staging and phone events
before enabling live delivery. Other app-wide observers, mutation bus, hooks,
cloud/sidebar services and resource dependencies still require audit. Do not
interpret these guards as approval to ship a feature-reduced CMux module.

The original-window regression now attaches a distinct notification store,
rejects the previous standalone store, checks shared identity and the original
store/Dock badge remain unchanged. A separate feed test restores and removes a
real notification, checks tombstones and standalone state, drains writes and
reloads the owned on-disk feed. These tests are authored, not run or compiled.


## Socket discovery and credential storage boundary

At 9bf8e8bc the Mac passed 17/17 selected static checks and the signed
original application/test build-for-testing (exit 0); no app-host tests ran.
The existing marker store now supports one explicit owned discovery file,
without stable/tagged/legacy or ambient tmp marker derivation. The password
store supports an explicit owned file and private change-notification center,
with no environment password, legacy keychain reads or migration side effects.
Standalone construction retains the same variants, paths, credential order,
migration and default notification center. The original TerminalController
constructor can receive the grouped storage collaborators, uses their initial
socket path and private authorization signal center, and skips ambient reload
CLI pointer cleanup for owned storage. This is a storage composition seam only;
no second controller or listener is constructed or started. Controller capability
identity, client discovery/environment, other global controller collaborators,
file-watcher/secret-store convergence, authentication and listener lifecycle
require further independent host qualification before enabling the socket.

Added package regressions for exact marker publication/cleanup and preservation
of standalone fixtures, explicit credential round trip and change signals,
and absence of legacy migration. These tests and native compilation are pending.


## Owned socket settings and capability composition

Mac qualification at caf80085: 17/17 static checks, 12/12 targeted
CmuxSettings Swift Testing tests, native app and test build-for-testing
passed. The existing Settings secret store now has an explicit owned
initializer using the same directory and private notification center as the
owned password store. Settings writes signal the existing server observer;
listener writes and clears update the owned Settings value stream. Standalone
initialization and its notification behavior remain unchanged. OwnedSocketStorage
retains that settings secret store and requires an already provisioned capability
authority; the TerminalController constructor uses it without deriving the
host bundle's Keychain service or audience. No signing algorithm, access mode,
relay authorization or standalone secret policy changes. The final owner still
must provision an independent secret and audience, pass its settings store
into SettingsRuntime, and qualify actual listener authorization and teardown.
No independent controller or listener is started. Added focused package
convergence and app composition tests; native compilation and execution pending.

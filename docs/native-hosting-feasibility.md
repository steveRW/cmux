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

#!/usr/bin/env python3
"""Exercise the actual signed worker-only executable; never launch the GUI."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

MARKER = b"CMUX_WORKER_ONLY_ENTRY_V1"
INTERPRETER = "--cmux-sidebar-interpreter-worker"
RENDER = "--cmux-sidebar-render-worker"
PASTE = "--cmux-paste-preparation-worker"
SIMULATOR = "--cmux-simulator-worker"


def check(condition, message):
    if not condition:
        raise RuntimeError(message)
    print("PASS " + message, flush=True)


def main():
    executable = Path(sys.argv[1]).resolve(strict=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(executable)], check=True)
    with tempfile.TemporaryDirectory(prefix="cmux-worker-entry-") as tmp:
        home = Path(tmp) / "home"
        home.mkdir()
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(("CMUX_", "GHOSTTY_", "DYLD_", "XDG_", "SSH_", "TMUX", "ZDOTDIR", "BASH_ENV", "ENV"))}
        env.update(HOME=str(home), ZDOTDIR=str(home),
                   CFFIXED_USER_HOME=str(home), TMPDIR=tmp,
                   PATH="/usr/bin:/bin:/usr/sbin:/sbin")
        for name in ("CONFIG", "DATA", "STATE", "CACHE"):
            env[f"XDG_{name}_HOME"] = str(home / name.lower())

        def run(args, payload=b""):
            result = subprocess.run([str(executable), *args], input=payload,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    env=env, cwd=tmp, timeout=20)
            if MARKER not in result.stderr.splitlines():
                raise RuntimeError("compiled worker-only entry marker absent; refusing invalid-mode invocations")
            return result

        # First prove the compile-time entry using a recognized worker flag.
        # Even an incorrectly compiled standalone binary would route this flag
        # to its interpreter, not ordinary GUI startup. Only then test rejects.
        request = json.dumps({"id": 73, "source": 'Text("native worker proof")', "state": {}}).encode()
        response = run([INTERPRETER], struct.pack(">I", len(request)) + request)
        check(response.returncode == 0, "worker-only interpreter exits cleanly on EOF")
        raw = response.stdout
        check(len(raw) >= 4 and struct.unpack(">I", raw[:4])[0] == len(raw) - 4,
              "one complete interpreter protocol response")
        decoded = json.loads(raw[4:])
        check(decoded.get("id") == 73 and decoded.get("node", {}).get("kind") == "text"
              and decoded["node"].get("text") == "native worker proof",
              "real interpreter worker returned the exact requested text")

        for args in ([], ["--not-a-worker"], [RENDER, RENDER], [RENDER, SIMULATOR]):
            result = run(args)
            check(result.returncode == 64 and not result.stdout,
                  "invalid worker selection refused: " + (repr(args) if args else "no arguments"))

        # The existing paste worker writes its ready byte before validating the
        # request directory. No pasteboard is accessed when that argument is
        # missing. Real paste and simulator qualification remain separate.
        result = run([PASTE])
        check(result.returncode == 64 and result.stdout == b"r",
              "paste worker reached existing request validation")
        result = run([RENDER])
        check(result.returncode == 0, "faceless render worker exits on EOF")
        print("RESULT: PASS worker-only executable entry (simulator and full paste/render behavior not exercised)", flush=True)


if __name__ == "__main__":
    main()

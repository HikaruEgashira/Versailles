#!/bin/sh
# Checks Mac and Linux placement with the real expressions for each kind of run (no network).
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
WORKFLOW=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)/.github/workflows/ci-mac.yml
[ -f "$WORKFLOW" ] || { echo "FAIL: ci-mac.yml not found at $WORKFLOW" >&2; exit 1; }

python3 -I - "$WORKFLOW" <<'PY'
import json
import re
import sys

from pathlib import Path

def decide(path, key, values):
    job = path.read_text(encoding="utf-8")
    expression = re.search(r"^ +" + key + r": \$\{\{ (.+) \}\}$", job, re.M).group(1)
    # GitHub's && and || return operands, like Python's and and or.
    translated = expression.replace("&&", " and ").replace("||", " or ")
    translated = re.sub(r"\b(?:github|vars)\.[\w.]+", lambda m: f"context({m.group(0)!r})", translated)
    return eval(translated, {"__builtins__": {}, "context": values.__getitem__, "fromJSON": json.loads})

mac = Path(sys.argv[1])

# name, event, repository the pull request comes from, MACOS_RUNNER, expected runner.
# A context property that is not there is null: a push has no pull request, a deleted fork no repository.
CASES = [
    ("the Mac tests need a desktop", "push", None, "offstage-macos", "offstage-macos-gui"),
    ("internal pull request with a desktop", "pull_request", "owner/app", "offstage-macos-gui", "offstage-macos-gui"),
    ("fork with a desktop configured", "pull_request", "someone/app", "offstage-macos-gui", "xcode-27"),
    ("deleted fork with a rented Mac", "pull_request", None, "offstage-macos", "xcode-27"),
    ("hosted Mac configured", "push", None, "xcode-27", "xcode-27"),
    ("push to main", "push", None, "own-mac", "own-mac"),
    ("pull request of this repository", "pull_request", "owner/app", "own-mac", "own-mac"),
    ("pull request from a fork", "pull_request", "someone/app", "own-mac", "xcode-27"),
    ("pull request from a deleted fork", "pull_request", None, "own-mac", "xcode-27"),
    ("push without the variable", "push", None, None, "xcode-27"),
    ("pull request of this repository without the variable", "pull_request", "owner/app", None, "xcode-27"),
    ("pull request from a fork without the variable", "pull_request", "someone/app", None, "xcode-27"),
]

failed = 0
total = 0
for name, event, head, variable, expected in CASES:
    for attempt in ("1", "2", "3", "4", "5"):
        first = attempt == "1"
        internal = event == "push" or head == "owner/app"
        values = {
            "github.event_name": event,
            "github.run_attempt": attempt,
            "github.repository": "owner/app",
            "github.event.pull_request.head.repo.full_name": head,
            "vars.MACOS_RUNNER": variable,
            "vars.LINUX_RUNNER": "instabox-large" if variable else None,
        }
        want_mac = expected if attempt in ("1", "3") else "xcode-27"
        want_linux = "instabox-large" if first and internal and variable else "ubuntu-latest"
        # Only the configured machine takes the whole suite. A hosted retry gets all four groups.
        parts = ["all"] if first and internal and variable else ["desktop", "runtime-a", "runtime-b", "runtime-c"]
        for path, key, want in [
            (mac, "runs-on", want_mac),
            (mac, "OFFSTAGE", want_mac == "offstage-macos-gui"),
            (mac.with_name("ci-imports.yml"), "runs-on", want_linux),
            (mac.with_name("ci-linux.yml"), "runs-on", want_linux),
            (mac.with_name("ci-linux.yml"), "part", parts),
        ]:
            got = decide(path, key, values)
            total += 1
            failed += got != want
            if got != want:
                print(f"FAIL: {name} attempt {attempt} {path.name} {key}: expected {want}, got {got}")
print(f"{total - failed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY

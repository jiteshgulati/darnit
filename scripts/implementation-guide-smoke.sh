#!/usr/bin/env bash
#
# implementation-guide-smoke.sh - Build the plugin docs/IMPLEMENTATION_GUIDE.md describes, then use it
#
# Usage: scripts/implementation-guide-smoke.sh [checkout-dir]
#
# Writes every code block the guide marks with
#
#   <!-- guide-file: PATH -->
#
# to PATH under a temporary directory (blocks with the same PATH are joined in
# order), installs darnit-core from the checkout (default: .) and the guide's
# darnit-mystandard package into a new virtual environment with pip, and
# fails unless:
#
#   - the package registers mystandard on both darnit.implementations and
#     darnit.frameworks,
#   - `darnit list` shows mystandard,
#   - `darnit audit -f mystandard` runs MS-DOC-01, and it fails on a
#     repository without a README,
#   - the Quick Start's my-standard.toml validates, and its MS-01 fails on
#     the same repository.
#
# A README that exists is not a PASS: the guide's file_exists steps do not set
# `existence = true`, so with a README the controls need review (WARN). A FAIL
# concluded by file_exists shows the framework was found, its TOML was read
# from the installed package, and the check ran.
#
# The guide's plugin once loaded without its darnit.frameworks entry point,
# so `darnit audit -f mystandard` reported "Framework 'mystandard' not found"
# for anyone who followed it (#1235). Every other check builds packages that
# live in this repository, not the guide's code.
#
# Requirements: python3 (with venv and pip), git, network access to PyPI.

set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }

checkout="$(cd "${1:-.}" && pwd)"
guide="$checkout/docs/IMPLEMENTATION_GUIDE.md"
[ -f "$guide" ] || fail "no guide at $guide"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# An operator config in the real home ([plugins] allowed, for example) would
# change what darnit loads.
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/.config" XDG_CACHE_HOME="$work/home/.cache"
mkdir -p "$HOME"

python3 - "$guide" "$work/guide" <<'PY'
import re, sys
from pathlib import Path

guide, out = Path(sys.argv[1]), Path(sys.argv[2])
lines = guide.read_text(encoding="utf-8").splitlines()
blocks = {}
for i, line in enumerate(lines):
    m = re.fullmatch(r"<!-- guide-file: (\S+) -->", line)
    if not m:
        continue
    if i + 1 >= len(lines) or not lines[i + 1].startswith("```"):
        sys.exit(f"FAIL: {guide.name}:{i + 1}: guide-file marker is not directly above a code block")
    end = next((j for j in range(i + 2, len(lines)) if lines[j].startswith("```")), None)
    if end is None:
        sys.exit(f"FAIL: {guide.name}:{i + 1}: code block is not closed")
    blocks.setdefault(m.group(1), []).append("\n".join(lines[i + 2 : end]))

expected = [
    "my-standard.toml",
    "darnit-mystandard/pyproject.toml",
    "darnit-mystandard/src/darnit_mystandard/__init__.py",
    "darnit-mystandard/src/darnit_mystandard/implementation.py",
    "darnit-mystandard/src/darnit_mystandard/mystandard.toml",
]
missing = [path for path in expected if path not in blocks]
if missing:
    sys.exit(f"FAIL: {guide.name} marks no code block for {', '.join(missing)}")
for path, parts in blocks.items():
    target = out / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("\n\n".join(parts) + "\n", encoding="utf-8")
    print(f"wrote {path}")
PY

python3 -m venv "$work/venv"
pip=("$work/venv/bin/pip" install --quiet --disable-pip-version-check)
"${pip[@]}" "$checkout/packages/darnit" || fail "pip install of darnit-core from $checkout failed"
"${pip[@]}" "$work/guide/darnit-mystandard" || fail "pip install of the guide's darnit-mystandard failed"
python="$work/venv/bin/python"
darnit="$work/venv/bin/darnit"

"$python" -I - <<'PY'
from importlib.metadata import entry_points

for group in ("darnit.implementations", "darnit.frameworks"):
    names = sorted(ep.name for ep in entry_points(group=group))
    print(f"{group}: {names}")
    if "mystandard" not in names:
        raise SystemExit(f"FAIL: the guide's package does not register mystandard on {group}")
PY

out="$work/list.txt"
"$darnit" list >"$out" 2>&1 || fail "darnit list exited with status $?"
grep -q -x -E "(INFO: )?  • mystandard" "$out" || { cat "$out"; fail "darnit list did not load mystandard"; }

repo="$work/repo"
mkdir -p "$repo"
git -C "$repo" init --quiet

# check_audit FRAMEWORK CONTROL: audit $repo and require exactly CONTROL, failing.
# $repo has no README, so file_exists concludes FAIL.
check_audit() {
  local report="$work/audit-${1//\//_}.json"
  "$darnit" audit -f "$1" -o json --no-fail "$repo" >"$report" || fail "darnit audit -f $1 exited with status $?"
  "$python" -I - "$report" "$2" <<'PY'
import json, sys

report, control = sys.argv[1], sys.argv[2]
with open(report, encoding="utf-8") as f:
    results = json.load(f)["results"]
statuses = {r["id"]: r["status"] for r in results}
print(f"audited: {statuses}")
if statuses != {control: "FAIL"}:
    raise SystemExit(f"FAIL: expected {{{control!r}: 'FAIL'}}, got {statuses}")
PY
}

check_audit mystandard MS-DOC-01

quickstart="$work/guide/my-standard.toml"
"$darnit" validate "$quickstart" || fail "the Quick Start's my-standard.toml does not validate"
check_audit "$quickstart" MS-01

echo "OK: the guide's plugin installs, is discovered, and audits"

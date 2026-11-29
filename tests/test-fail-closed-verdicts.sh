#!/usr/bin/env bash
# GAMP-SCOPE: construction-test
#
# Fail-closed verdicts in the containerlab backend.
#
# Two failure modes are pinned here, both measured in this repository:
#
#   1. Two renderer paths disagreed about which spelling means allow.
#      `CM/cpm_firewall_rules.py` accepted only "accept", `site/policy_rules.py`
#      accepted only "allow", so one contract rendered an accept rule in one path
#      and a drop rule in the other. `clabgen/s88/verdicts.py` is now the single
#      mapping: allow/accept permit, everything else -- including an absent or
#      misspelled action -- drops.
#
#   2. A filter chain hooked on forward or input must not default to accept. An
#      nft nat chain must default to accept to be usable, so those are exempt.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
clabgen_root="${repo_root}/clabgen"

fail() {
  echo "FAIL containerlab-fail-closed-verdicts: $*" >&2
  exit 1
}

[[ -d "${clabgen_root}" ]] || fail "expected clabgen sources under ${clabgen_root}"

# --- 1. one verdict mapping, fail closed ----------------------------------
python3 - "${repo_root}" <<'PYVERDICT' || fail "verdict mapping is not fail closed"
import sys

sys.path.insert(0, sys.argv[1])
from clabgen.s88.verdicts import verdict

cases = {
    "allow": "accept",
    "accept": "accept",
    "ALLOW": "accept",
    " Allow ": "accept",
    "deny": "drop",
    "drop": "drop",
    "reject": "drop",
    "": "drop",
    None: "drop",
    "permit": "drop",
    "accepted": "drop",
    "1": "drop",
}
bad = [(value, expected, verdict(value)) for value, expected in cases.items() if verdict(value) != expected]
if bad:
    for value, expected, actual in bad:
        print(f"  verdict({value!r}) = {actual!r}, expected {expected!r}", file=sys.stderr)
    raise SystemExit(1)
PYVERDICT

# --- 2. neither renderer path reimplements the mapping --------------------
if grep -rn --include='*.py' -E 'action[[:space:]]*=[[:space:]]*"accept" if .*action.*==.*"accept"' "${clabgen_root}" >/dev/null 2>&1; then
  fail "a renderer path still decides the verdict inline instead of using verdicts.py"
fi
if grep -rn --include='*.py' -E 'if .*get\("action"\)[[:space:]]*==[[:space:]]*"allow"' "${clabgen_root}" >/dev/null 2>&1; then
  fail "a renderer path still treats only 'allow' as permissive"
fi

# --- 3. forward/input filter hooks default to drop ------------------------
# A chain hooked with `priority mangle` carries mutation rules (MSS clamping),
# not verdicts. nft only permits hooking a filter chain, so such a chain must be
# `policy accept` or it would drop every packet it does not rewrite. That is a
# passthrough, not a security default, so it is the one exemption.
accept_hooks="$(
  python3 - "${clabgen_root}" <<'PYSCAN'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
pattern = re.compile(r"hook (forward|input).*policy accept")
bad = []
for path in sorted(root.rglob("*.py")):
    if "__pycache__" in path.parts:
        continue
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if pattern.search(line) and "priority mangle" not in line:
            bad.append(f"{path}:{number}: {line.strip()}")
print("\n".join(bad))
PYSCAN
)"
if [[ -n "${accept_hooks}" ]]; then
  echo "${accept_hooks}" >&2
  fail "a filter chain hooked on forward/input defaults to accept"
fi

echo "PASS containerlab-fail-closed-verdicts: one fail-closed verdict mapping, no forward/input hook defaults to accept"

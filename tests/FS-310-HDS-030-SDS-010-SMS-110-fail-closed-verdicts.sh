#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-CLAB-FS-310-HDS-030-SDS-010-SMS-110-FAIL-CLOSED-VERDICTS-001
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
# WHICH TABLE MAY DROP. TRACE: FS-310-HDS-010-SDS-010-SMS-130, "Base-chain
# verdict ownership" and seeded negative 3: exactly one chain per hook owns the
# verdict and carries `policy drop`; every other base chain on that hook is
# auxiliary and carries `policy accept`, because a drop verdict in any base chain
# wins while an accept ends only its own chain. This is a GAMP requirement, not a
# local convention: the SMS names the site that paid for getting it wrong.
#
# nftables evaluates every base chain on a hook and a
# `drop` verdict wins, while an `accept` verdict only ends that chain -- measured
# in a netns:
#
#   aux policy accept + main policy drop   -> dropped   (the main chain decides)
#   aux policy drop   + main policy accept -> dropped   (the aux chain kills
#                                                        everything unmatched)
#
# So an AUXILIARY table's forward chain must be `policy accept`: it is a
# passthrough that adds its own rules and lets the verdict-owning chain decide.
# `policy drop` there silently drops every packet that chain does not itself
# accept, which is an outage, not hardening -- measured on the cobalt HAT where
# the DNS gateway's auxiliary chain was set to drop and the tenant lost ping, DNS
# and cross-tenant resolution.
#
# The verdict-owning chain here is `inet filter forward`; that one must be
# `policy drop`. `priority mangle` chains are mutation, not verdict, and must
# accept.
scan_out="$(
  python3 - "${clabgen_root}" <<'PYSCAN'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
# The verdict-owning table. A forward chain anywhere else is auxiliary and must
# accept, or its policy becomes an accidental default-deny for the whole host.
# Per hook, the chain that owns the verdict. forward -> `inet fw` (it carries the
# policy rules); input -> `inet filter` (no other input base chain exists).
verdict_forward = re.compile(r"inet fw forward")
verdict_input = re.compile(r"inet filter input")
accept_hook = re.compile(r"hook (forward|input).*policy accept")
drop_hook = re.compile(r"hook (forward|input).*policy drop")
aux_accept = re.compile(r"inet (clab_guard|clab_dns_guard).*hook (forward|input).*policy accept")
accept_problems = []
drop_problems = []
for path in sorted(root.rglob("*.py")):
    if "__pycache__" in path.parts:
        continue
    for number, line in enumerate(path.read_text().splitlines(), 1):
        stripped = line.strip()
        if "priority mangle" in stripped:
            continue
        is_verdict = verdict_forward.search(stripped) or verdict_input.search(stripped)
        if accept_hook.search(stripped) and is_verdict:
            accept_problems.append(f"{path}:{number}: verdict-owning chain accepts: {stripped}")
        if drop_hook.search(stripped) and not is_verdict:
            drop_problems.append(f"{path}:{number}: auxiliary chain drops: {stripped}")
print("ACCEPT\n" + "\n".join(accept_problems))
print("DROP\n" + "\n".join(drop_problems))
PYSCAN
)"
accept_hooks="$(printf '%s\n' "${scan_out}" | sed -n '/^ACCEPT$/,/^DROP$/p' | sed '1d;$d')"
drop_hooks="$(printf '%s\n' "${scan_out}" | sed -n '/^DROP$/,$p' | sed '1d')"
if [[ -n "${accept_hooks}" ]]; then
  echo "${accept_hooks}" >&2
  fail "FS-310-HDS-010-SDS-010-SMS-130: the verdict-owning forward/input chain defaults to accept"
fi
if [[ -n "${drop_hooks}" ]]; then
  echo "${drop_hooks}" >&2
  fail "FS-310-HDS-010-SDS-010-SMS-130: an auxiliary forward/input base chain defaults to drop, which drops every packet it does not itself accept"
fi

echo "PASS containerlab-fail-closed-verdicts: one fail-closed verdict mapping; the verdict chain drops, auxiliary chains pass through"

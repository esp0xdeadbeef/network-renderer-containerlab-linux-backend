"""The one verdict mapping every containerlab renderer path uses.

A verdict is either explicitly permissive or it is not. The two renderer modules
in this package used to disagree about which spellings count:

  * `CM/cpm_firewall_rules.py` accepted only ``"accept"``;
  * `site/policy_rules.py` accepted only ``"allow"``.

So a contract that said ``"allow"`` produced an accept rule in one path and a
drop rule in the other, and the same model rendered two different firewalls. On
top of that, ``EM/base.py`` synthesised ``"action": "accept"`` rules for links the
contract never authorised.

Both spellings mean allow, and nothing else does. Anything absent, unknown or
misspelled is a drop, so a typo fails closed instead of failing open.
"""

from __future__ import annotations

from typing import Any

ACCEPT_SPELLINGS = frozenset({"allow", "accept"})


def verdict(action: Any) -> str:
    """Map a modeled action to an nft verdict, defaulting to drop."""
    if isinstance(action, str) and action.strip().lower() in ACCEPT_SPELLINGS:
        return "accept"
    return "drop"


def is_permitted(action: Any) -> bool:
    """Whether a modeled action permits traffic, on the same terms as verdict()."""
    return verdict(action) == "accept"

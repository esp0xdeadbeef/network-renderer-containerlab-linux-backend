from __future__ import annotations

import importlib
import json
import sys
from pathlib import Path


def _load_parser():
    return importlib.import_module("clabgen.parse-solver-json")


def _validate_canonical_input(input_path: Path) -> None:
    """Require a canonical realization bundle JSON input.

    FS-310-HDS-040-SDS-010-SMS-100: CPM output is not a public renderer input.
    """
    if not input_path.exists():
        raise SystemExit(f"canonical bundle JSON not found: {input_path}")
    if input_path.suffix not in (".json",):
        raise SystemExit(
            "generate-clab-config.py requires a canonical realization bundle (.json), "
            f"got: {input_path}"
        )


RECOGNIZED_CONNECTION_STATES = ("established,related",)


def _validate_return_rule_authority(cpm_input_path: Path) -> None:
    """FS-230-HDS-010-SDS-010-SMS-030 for the whole bundle.

    `clabgen/s88/CM/cpm_firewall_rules.py` rejects a return rule with no
    connection state, but only for rules that reach rule rendering -- so a
    reverse rule on a target that renders no ruleset was accepted. Measured on
    the FS-260-010 SIT mutant (a `returnRule` whose `connectionState` had been
    deleted): this renderer rendered it.

    The pass keys on `returnRule is True`, which is what the modelled rule
    asserts about itself and what the rendering guard checks first. It does NOT
    treat `direction: relation-reverse` alone as the signal: the released bundle
    legitimately carries relation-reverse projections whose `returnRule` is null
    (they never reach the firewall), and flagging those rejected a good bundle.

    Walking the document rather than a projected site record means the check
    does not depend on which carrier the rule arrives through, nor on that
    carrier's shape.
    """
    try:
        document = json.loads(cpm_input_path.read_text())
    except (OSError, ValueError):
        # The parser reports malformed input; this pass only judges authority.
        return

    def walk(node: object) -> None:
        if isinstance(node, dict):
            if node.get("returnRule") is True:
                state = node.get("connectionState")
                if isinstance(state, str) and not state:
                    state = None
                relation_id = (
                    node.get("relationId")
                    or node.get("comment")
                    or "<unknown>"
                )
                if state is None:
                    raise SystemExit(
                        "FS-230-HDS-010-SDS-010-SMS-030: reverse return rule "
                        f"{relation_id!r} carries no connection-state "
                        "restriction (reverse-new-flow authority invention)"
                    )
                if state not in RECOGNIZED_CONNECTION_STATES:
                    raise SystemExit(
                        "FS-230-HDS-010-SDS-010-SMS-030: forwarding rule "
                        f"{relation_id!r} carries unsupported connectionState "
                        f"{state!r}"
                    )
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for value in node:
                walk(value)

    walk(document)


def main() -> None:
    if len(sys.argv) != 4:
        raise SystemExit(
            "usage: generate-clab-config.py <canonical-realization-bundle.json> <topology_out> <bridges_out>"
        )

    cpm_input_path = Path(sys.argv[1])
    topology_out = Path(sys.argv[2])
    bridges_out = Path(sys.argv[3])

    _validate_canonical_input(cpm_input_path)
    _validate_return_rule_authority(cpm_input_path)

    parser = _load_parser()
    parser.write_outputs(cpm_input_path, topology_out, bridges_out)


if __name__ == "__main__":
    main()

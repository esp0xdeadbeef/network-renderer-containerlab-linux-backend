# network-renderer-containerlab-linux-backend

Containerlab/Linux renderer: consumes one validated canonical bundle and emits Containerlab topology, container runtime config and host bridge plan.

## Contract

The authoritative requirements and ownership matrix are in the canonical FS:
`network-codex-agent/GAMP/FS/README.md`. This repository's FS coverage:
FS-110 FS-150 FS-161 FS-168 FS-169 FS-230 FS-310 FS-315 FS-320 FS-321 FS-770 FS-780 FS-860 FS-870 FS-970

Every renderer/model layer consumes only its declared upstream contract (one
validated canonical realization bundle plus optional validated platform binding
for renderers); raw intent/inventory/CPM authority is never a renderer input.
Invalid, partial or ambiguous input fails visibly at the owning layer. Outputs
are deterministic and fail closed.

## API / usage

`generate-clab-config` (`nix run .#generate-clab-config -- <canonical-bundle.json> <topology.yml> <bridges.nix>`), `deploy-clab`, `libBySystem.<system>.renderer.canonical.hostModule`.

## Tests

```bash
./run-all-tests.sh
```

The suite is FS-driven and lives in `tests/`:
`tests/test_clab_render_contract.sh`.

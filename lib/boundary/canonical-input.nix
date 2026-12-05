# THE CANONICAL-INPUT BOUNDARY FOR network-renderer-containerlab-linux-backend.
#
# FS-172-HDS-020-SDS-010-SMS-010: a repository imports its input; it does not
# reconstruct it. The consumed-path declaration is only a proof when one named
# production place reads the canonical input and that place is the subject of
# the audit. This module is that place for this repository's site records:
# `boundary/consumed-paths.nix` declares exactly the pointer copied below, and
# `tests/FS-172-HDS-020-SDS-010-SMS-010-boundary-manifest.sh` proves the two
# sets agree in both directions.
#
# FS-310-HDS-040-SDS-010-SMS-100 / FS-310-HDS-040-SDS-010-SMS-102: the renderer
# maps a validated canonical realization bundle's canonical collections and
# nothing else. `canonicalSites.byEnterprise` is the producer's published site
# record tree; this reader copies it, it does not regroup, rename or derive it.
#
# FS-310-HDS-040-SDS-010-SMS-102 `CLAB_CANONICAL_FIELD_MISSING`: a bundle that
# cannot supply the site records fails closed here. It never renders an empty
# site set and never falls back to `network.data` or a raw control-plane model.
#
# This module supplies no value for an absent field: a missing required fact
# still fails in the layer that owns it (FS-172).
{ }:

{
  # The declared read. `flake.nix` forces this before it writes the renderer
  # input, so the production path reads the canonical site records through this
  # module instead of discovering them later in the Python renderer.
  siteRecords =
    bundle:
    let
      canonicalSites = bundle.canonical.canonicalSites or null;
      byEnterprise =
        if builtins.isAttrs canonicalSites then canonicalSites.byEnterprise or null else null;
    in
    if builtins.isAttrs byEnterprise then
      byEnterprise
    else
      throw "CLAB_CANONICAL_FIELD_MISSING: canonicalSites.byEnterprise is absent from the validated canonical bundle; the renderer maps the published site records and must not reconstruct them from the control-plane model (FS-310-HDS-040-SDS-010-SMS-102)";
}

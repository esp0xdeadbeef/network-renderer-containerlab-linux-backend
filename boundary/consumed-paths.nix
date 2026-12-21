# THE CONSUMED-PATH DECLARATION FOR network-renderer-containerlab-linux-backend.
#
# FS-172: "every canonical JSON pointer a repository reads
# is declared, and every declared pointer is actually read". The audit is
# `tests/FS-172.sh`; it fails while this
# list is empty.
#
# AUTHOR IT FROM THE FS ROWS THIS REPOSITORY IMPLEMENTS, NOT FROM WHAT THE CODE
# READS. A declaration copied out of the source is a description of the current
# implementation, which is exactly what the audit is supposed to constrain; adding
# a path to silence the audit is a lie about the boundary
# (FS-172 §Module Responsibilities).
#
# Entries are EXACT dotted pointers with the FS row that grants each one, e.g.
#
#   { pointer = "canonicalInterfaces.identity.name"; fs = "FS-310"; }
#
# A wildcard, a bracket, a prefix or a bare section name is not a declaration and
# fails as BOUNDARY_CONTRACT_WIDENED.
[
  # FS-310 names the canonical site collection a
  # renderer maps, and FS-310 makes it this renderer's
  # site input. The producer publishes the records both as a flat list and grouped
  # by enterprise (`canonical-sites.nix`); the solver iterates enterprise -> site,
  # so the grouped pointer is the exact one it maps. The whole published site
  # record is the fact set here -- the renderer reads its named fields and
  # re-derives none of them.
  {
    pointer = "canonicalSites.byEnterprise";
    fs = "FS-310";
    why = "the validated canonical bundle's site records, grouped by enterprise; the renderer's topology and runtime input and the one canonical collection this repository maps";
  }
]

# THE CONSUMED-PATH DECLARATION FOR network-renderer-access-endpoint-nixos.
#
# FS-172-HDS-020-SDS-010-SMS-010: "every canonical JSON pointer a repository reads
# is declared, and every declared pointer is actually read". The audit is
# `tests/FS-172-HDS-020-SDS-010-SMS-010-boundary-manifest.sh`.
#
# AUTHOR IT FROM THE FS ROWS THIS REPOSITORY IMPLEMENTS, NOT FROM WHAT THE CODE
# READS. A declaration copied out of the source is a description of the current
# implementation, which is exactly what the audit is supposed to constrain; adding
# a path to silence the audit is a lie about the boundary
# (FS-172-HDS-020-SDS-010-SMS-010 §Module Responsibilities).
#
# FS-310-HDS-040-SDS-010 names the canonical collections each renderer may read;
# this renderer reads Sites. A site record's facts carry the endpoint assignment
# records FS-720-HDS-030-SDS-010-SMS-041 owns, including assignment mode, bridge,
# static/DHCP address fields, and runtime address facts.
#
# Entries are EXACT dotted pointers with the FS row that grants each one.
# A wildcard, a bracket, a prefix or a bare section name is not a declaration and
# fails as BOUNDARY_CONTRACT_WIDENED.
[
  {
    pointer = "canonicalSites.sites";
    fs = "FS-310-HDS-040-SDS-010-SMS-100";
    why = "the published site collection named as this renderer's canonical input; no other collection is mapped";
  }
  {
    pointer = "canonicalSites.sites.facts";
    fs = "FS-310-HDS-040-SDS-010-SMS-100";
    why = "each published site record's complete facts; the site facts are the carrier of the endpoint assignment this renderer maps";
  }
  {
    pointer = "canonicalSites.sites.facts.endpointAssignment";
    fs = "FS-720-HDS-030-SDS-010-SMS-041";
    why = "the canonical endpoint assignment records: identity, mode, bridge, static/DHCP fields, and runtime address facts, mapped without inference";
  }
]

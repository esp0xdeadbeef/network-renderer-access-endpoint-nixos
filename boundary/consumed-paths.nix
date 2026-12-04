# THE CONSUMED-PATH DECLARATION FOR network-renderer-access-endpoint-nixos.
#
# FS-172-HDS-020-SDS-010-SMS-010: "every canonical JSON pointer a repository reads
# is declared, and every declared pointer is actually read". The audit is
# `tests/FS-172-HDS-020-SDS-010-SMS-010-boundary-manifest.sh`; it fails while this
# list is empty.
#
# AUTHOR IT FROM THE FS ROWS THIS REPOSITORY IMPLEMENTS, NOT FROM WHAT THE CODE
# READS. A declaration copied out of the source is a description of the current
# implementation, which is exactly what the audit is supposed to constrain; adding
# a path to silence the audit is a lie about the boundary (SMS-010 §Module
# Responsibilities).
#
# Entries are EXACT dotted pointers with the FS row that grants each one, e.g.
#
#   { pointer = "canonicalInterfaces.identity.name"; fs = "FS-310-HDS-040-SDS-010-SMS-100"; }
#
# A wildcard, a bracket, a prefix or a bare section name is not a declaration and
# fails as BOUNDARY_NOT_EXACT.
[ ]

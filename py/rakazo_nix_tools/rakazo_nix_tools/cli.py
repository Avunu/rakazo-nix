"""``rakazo-nix policy``: standards-core's commit-msg and pull request rules.

standards-core's other commands keep managed files and rulesets in other repositories.
This one has none of those to manage, so ``policy`` is the only command offered.
"""

from __future__ import annotations

import sys
from collections.abc import Sequence

from standards_core import cli

from rakazo_nix_tools.product import PRODUCT

USAGE = """\
usage: rakazo-nix policy (--commit-msg-file F | --pr) --major-free [--base-branch B]
       rakazo-nix --version
"""


def main(argv: Sequence[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if args[:1] in (["-h"], ["--help"]):
        print(USAGE, end="")
        return 0
    if args[:1] not in (["policy"], ["--version"]):
        print(USAGE, end="", file=sys.stderr)
        return 2  # standards-core's code for a bad invocation
    return cli.main(PRODUCT, args)

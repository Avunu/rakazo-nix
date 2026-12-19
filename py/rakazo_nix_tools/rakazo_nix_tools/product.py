"""What standards-core reads about this product.

Only ``policy --major-free`` runs here, which uses the identity and the way to call
``committed``. The rest is what ``Product`` requires; this repository has no managed
files, profiles or fleet.
"""

from __future__ import annotations

from pathlib import Path
from types import MappingProxyType

from standards_core.product import (
    Engine,
    Hooks,
    Identity,
    Markers,
    Modules,
    Pins,
    Product,
)
from standards_core.scaffold.context import Checkout, default_load_checkout

from rakazo_nix_tools import __version__

DOCS = "https://github.com/Avunu/rakazo-nix/tree/main/docs"


def load_checkout(root: Path) -> Checkout:
    return default_load_checkout(PRODUCT, root)


PRODUCT = Product(
    identity=Identity(
        name="rakazo-nix",
        cli="rakazo-nix",
        distribution="rakazo-nix-tools",
        version=__version__,
        table="rakazo-nix",
        env_prefix="RAKAZO_NIX",
        report_key="rakazo_nix",
        sync_command="rakazo-nix",
        opt_in_hint="rakazo-nix has no managed files to opt in to",
        docs_url=DOCS,
        config_required=False,
    ),
    markers=Markers(
        managed="rakazo-nix:managed",
        header="rakazo-nix:managed",
        header_local="edit only inside the rakazo-nix:local region.",
        local="rakazo-nix:local",
        block_begin=">>> rakazo-nix: {name} (managed) >>>",
        block_end="<<< rakazo-nix: {name} (managed) <<<",
        html_begin="<!-- rakazo-nix:begin {name} -->",
        html_end="<!-- rakazo-nix:end {name} -->",
    ),
    engine=Engine(
        flake_input="rakazo-nix",
        repo="Avunu/rakazo-nix",
        release_branch="release",
        url_key="dev-shell.rakazo-nix-url",
        install_spec=(
            "rakazo-nix-tools @ git+https://github.com/{owner}/{repo}@{rev}"
            "#subdirectory=py/rakazo_nix_tools"
        ),
        caller_stem="rakazo-nix-*",
        init_app="rakazo-nix",
        base_input="nix-devops",
    ),
    pins=Pins(dir=".rakazo-nix/pins"),
    modules=Modules(
        names=("dev-shell", "commits", "releases", "dependabot", "ci", "repo-policy")
    ),
    data_root=Path(__file__).resolve().parent,
    hooks=Hooks(
        load_checkout=load_checkout,
        discover=lambda checkout, cfg, modules: {},
        gates=lambda modules, cfg, facts: [],
        template_globals=lambda checkout, resolved, ctx: {},
    ),
    help=MappingProxyType({}),
)

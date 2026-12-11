# flake-parts' mkFlake with this flake's inputs merged under the consumer's, so a
# consuming flake declares only rakazo-nix. As frappe-nix and odoo-nix do it.
self:
{
  inputs ? { },
  ...
}:
config: self.inputs.flake-parts.lib.mkFlake { inputs = self.inputs // inputs; } config

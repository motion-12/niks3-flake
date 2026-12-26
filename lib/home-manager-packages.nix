# Puts `niks3-login` on the user's `$PATH` so the first (interactive) login is
# just `niks3-login`.
#
# Deliberately a *separate* module from lib/home-manager.nix: when home-manager
# manages `nix.conf` and `nix.settings` ends up empty (what `manageNixConf =
# false` produces), home-manager drops `home.packages` siblings of that branch —
# the helper silently vanished from `$PATH` (verified by building the
# home-manager profile). A module that touches no `nix.settings` is unaffected.
{ nixpkgs, lib }:
{ config, pkgs, ... }:
let
  cfg = config.services.niks3-login;

  login = import ./mk-niks3-login.nix {
    pkgs = nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system};
    inherit lib;
    inherit (cfg)
      issuer
      clientId
      host
      netrcFile
      ;
  };
in
{
  key = "niks3-home-manager-packages";

  config = lib.mkIf cfg.enable {
    home.packages = [ login ];
  };
}

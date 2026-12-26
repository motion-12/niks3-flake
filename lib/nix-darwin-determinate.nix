# Determinate Nix wiring for the niks3 client, kept separate from
# lib/nix-darwin.nix so that module never names `determinateNix` (which would
# make it fail to evaluate on a plain nix-darwin host).
#
# Import this *in addition to* `darwinModules.default`, and only on a host that
# also imports Determinate's nix-darwin module. Determinate's daemon ignores
# nix-darwin's `nix.settings`, so the cache settings are mirrored into
# `determinateNix.customSettings`, and the netrc is listed in
# `determinateNix.determinateNixd.authentication.additionalNetrcSources` (note
# the nesting — `determinateNixd` is a sub-option of `determinateNix`; it also
# rejects `netrc-file` as a `customSettings` key).
{ lib, ... }:
{ config, ... }:
let
  cfg = config.services.niks3-login;
in
{
  config = lib.mkIf cfg.enable {
    determinateNix = {
      customSettings = lib.mkMerge [
        (lib.mkIf (cfg.substituters != [ ]) { extra-substituters = cfg.substituters; })
        (lib.mkIf (cfg.publicKeys != [ ]) { extra-trusted-public-keys = cfg.publicKeys; })
      ];

      # Determinate Nixd reads extra netrc files from `additionalNetrcSources`;
      # nix-darwin's own `nix.settings` is disabled under determinate, so this is
      # the supported way to make the daemon read the token.
      determinateNixd.authentication.additionalNetrcSources = lib.optionals (cfg.netrcPath != null) [
        cfg.netrcPath
      ];
    };
  };
}

# A home-manager module that installs the niks3 login helper and keeps this
# machine's netrc token fresh.
#
# `niks3-login --refresh` silently mints a new token from the kubelogin cache and
# rewrites the netrc; a scheduled run means a pull from a gated cache never meets
# an expired token. This module installs `niks3-login` on the user's `$PATH` (so
# the first, interactive login is just `niks3-login`) and schedules the
# non-interactive refresh.
#
# It carries no deployment values: `issuer`, `clientId` and `host` are required
# options the consumer sets. The helper itself lives in lib/mk-niks3-login.nix
# (the one source of truth) and is built from this flake's own nixpkgs.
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
  # Mirrors the nix-darwin module's option set (lib/nix-darwin.nix); keep the two
  # in step.
  options.services.niks3-login = {
    enable = lib.mkEnableOption "the niks3 binary-cache login helper + token refresh";
    interval = lib.mkOption {
      type = lib.types.int;
      default = 180;
      description = "Seconds between non-interactive token refreshes.";
    };
    issuer = lib.mkOption {
      type = lib.types.str;
      description = "OIDC issuer URL (the provider realm). Required — no default.";
    };
    clientId = lib.mkOption {
      type = lib.types.str;
      description = "OIDC client id used for the device-code flow. Required — no default.";
    };
    host = lib.mkOption {
      type = lib.types.str;
      description = "Binary-cache host the netrc `machine` entry is written for. Required — no default.";
    };
    netrcFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Where the helper writes the token. `null` makes it write
        `''${XDG_CONFIG_HOME:-$HOME/.config}/nix/netrc`. With `manageNixConf =
        true` this module points Nix at it via `nix.settings.netrc-file`; with
        `manageNixConf = false` point Nix at it from the system config instead.
      '';
    };
    manageNixConf = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Set `nix.settings.netrc-file` (and default `nix.package`) so enabling
        this service is all a consumer needs. Set to `false` when home-manager
        may not manage `nix.conf` (e.g. determinate) — then set `netrc-file` in
        the system Nix config instead.
      '';
    };
  };

  # `lib.mkMerge` of `lib.mkIf` branches, with the gated nix.conf branch LAST.
  # Placement matters on this nixpkgs: making `nix.settings` empty (what
  # `manageNixConf = false` does) makes home-manager drop *sibling* definitions
  # that come after that branch — the systemd/launchd scheduling and the
  # `home.packages` helper silently vanished (verified by building the
  # home-manager generation). Keeping the gated branch last, after the plain
  # branches, keeps them. The branches use `lib.mkIf` (lazy conditions) rather
  # than `lib.optionalAttrs pkgs.stdenv… … // …`, which would force the `pkgs`
  # module argument while home-manager is still resolving it (infinite
  # recursion).
  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      (lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        systemd.user.services.niks3-login-refresh = {
          Unit.Description = "Refresh the niks3 binary-cache token";
          Service = {
            Type = "oneshot";
            ExecStart = "${login}/bin/niks3-login --refresh";
          };
        };
        systemd.user.timers.niks3-login-refresh = {
          Unit.Description = "Refresh the niks3 binary-cache token";
          Timer = {
            # A minute after boot, then every `interval`, catching up if the
            # machine slept through a run.
            OnBootSec = "1min";
            OnUnitActiveSec = "${toString cfg.interval}s";
            Persistent = true;
          };
          Install.WantedBy = [ "timers.target" ];
        };
      })
      (lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        launchd.agents.niks3-login-refresh = {
          enable = true;
          config = {
            ProgramArguments = [
              "${login}/bin/niks3-login"
              "--refresh"
            ];
            StartInterval = cfg.interval;
            RunAtLoad = true;
            ProcessType = "Background";
          };
        };
      })
      # The nix.conf wiring is opt-out (see `manageNixConf`) and must stay last
      # (see above). Point Nix at the netrc the helper writes, so enabling the
      # service is all a consumer needs to do — they never have to know the
      # path. With `netrcFile = null` the helper writes
      # `${XDG_CONFIG_HOME:-$HOME/.config}/nix/netrc`; `xdg.configHome` is the
      # same place by default. `lib.mkDefault` so a consumer's own
      # `nix.settings.netrc-file` / `nix.package` wins.
      (lib.mkIf cfg.manageNixConf {
        nix.settings = {
          netrc-file = lib.mkDefault (
            if cfg.netrcFile != null then cfg.netrcFile else "${config.xdg.configHome}/nix/netrc"
          );
        };
        # home-manager refuses to generate `nix.conf` (which declaring any
        # `nix.settings` asks it to do) while `nix.package` is null. Default it
        # to the consumer's Nix so `enable = true` works on its own.
        nix.package = lib.mkDefault pkgs.nix;
      })
    ]
  );
}

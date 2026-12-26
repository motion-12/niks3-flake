# A nix-darwin module that installs the niks3 login helper, points the host at the
# gated cache, and keeps this machine's netrc token fresh.
#
# The Darwin counterpart of lib/home-manager.nix: it puts `niks3-login` on the
# system `$PATH` (so the first login is just `niks3-login`), writes the cache
# substituter + public key into the host Nix config, seeds the netrc, and
# schedules `niks3-login --refresh` on a launchd interval.
#
# It carries no deployment values: `issuer`, `clientId`, `host`, `substituters`
# and `publicKeys` are required options the consumer sets.
#
# Determinate Nix ignores nix-darwin's `nix.settings`, so it needs extra wiring —
# that lives in the sibling module `lib/nix-darwin-determinate.nix`
# (`darwinModules.determinate`), which a determinate host imports on top of this
# one. Keeping it separate means this module never names `determinateNix`, so it
# evaluates on a plain nix-darwin host.
{ nixpkgs, lib }:
{
  config,
  pkgs,
  ...
}:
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

  primaryUser = config.system.primaryUser or null;

  # Where the helper writes the token. The launchd agent runs as the console
  # user, so default it to that user's `~/.config/nix/netrc` unless the consumer
  # sets `netrcFile` explicitly.
  #
  # Derive the path from `system.primaryUser`, NOT `config.users.users`:
  # nix-darwin's `nix` module derives `users.users` from `nix.settings`, so
  # reading the account here would make `nix.settings.netrc-file`
  # self-referential (infinite recursion).
  netrcPath =
    if cfg.netrcFile != null then
      cfg.netrcFile
    else if primaryUser != null then
      "/Users/${primaryUser}/.config/nix/netrc"
    else
      null;
in
{
  # Mirrors the home-manager module's option set (lib/home-manager.nix); keep the
  # two in step.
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
        Where the helper writes the token. `null` defaults to the primary user's
        `~/.config/nix/netrc`. The module also points Nix (or the determinate
        daemon) at this file.
      '';
    };
    substituters = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Cache substituter URLs to add (as `extra-substituters`).";
    };
    publicKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Trusted public keys for those substituters (as `extra-trusted-public-keys`).";
    };
    # The resolved netrc path, for the sibling determinate module (which mirrors
    # the netrc into the determinate daemon) and for inspection.
    netrcPath = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      internal = true;
      description = "Resolved netrc path (`netrcFile`, or the primary user's default).";
    };
  };

  config = lib.mkIf cfg.enable {
    services.niks3-login.netrcPath = netrcPath;

    # Put the helper on `$PATH` so the first login is just `niks3-login`.
    environment.systemPackages = [ login ];

    # launchd schedules the non-interactive refresh (as the console user).
    launchd.user.agents.niks3-login-refresh = {
      serviceConfig = {
        ProgramArguments = [
          "${login}/bin/niks3-login"
          "--refresh"
        ];
        StartInterval = cfg.interval;
        RunAtLoad = true;
        ProcessType = "Background";
      };
    };

    # Add the cache additively so host defaults survive, and point the daemon at
    # the netrc. (Ignored under determinate, which manages its own conf — see
    # `darwinModules.determinate`.)
    nix.settings = lib.mkMerge [
      (lib.mkIf (cfg.substituters != [ ]) { extra-substituters = cfg.substituters; })
      (lib.mkIf (cfg.publicKeys != [ ]) { extra-trusted-public-keys = cfg.publicKeys; })
      (lib.mkIf (netrcPath != null) { netrc-file = netrcPath; })
    ];

    # Determinate Nixd refuses to start if any `additionalNetrcSources` entry is
    # missing, and the netrc is written by a runtime user process, so seed an
    # empty, user-owned (0600) file at activation. Named activation scripts are
    # not run on their own — a built-in script must source them — so
    # `niks3-netrc` is hooked into `launchd`, which runs after user creation and
    # before launchd loads the daemon. `[ ! -e ]` keeps an existing token:
    # `niks3-login` replaces the file via `mktemp`+`mv`.
    system.activationScripts = lib.mkIf (netrcPath != null) {
      niks3-netrc.text = ''
        netrc=${lib.escapeShellArg netrcPath}
        if [ ! -e "$netrc" ]; then
          /usr/bin/install -d -o ${primaryUser} -m 700 "$(dirname "$netrc")"
          /usr/bin/install -o ${primaryUser} -m 600 /dev/null "$netrc"
        fi
      '';

      launchd.text = lib.mkBefore ''
        ${config.system.activationScripts.niks3-netrc.source}
      '';
    };
  };
}

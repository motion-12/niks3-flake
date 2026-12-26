# niks3-flake — an endpoint-free client for a gated niks3 binary cache.
#
# niks3's *read* path can be gated (callers authenticate against an OIDC
# provider), and Nix can only present credentials to an HTTP substituter through
# its netrc — there is no bearer-token or client-cert support, and niks3 takes
# the netrc *password* as the token. So a fresh token must live in a netrc file.
#
# This flake ships the one piece every consumer needs: the `niks3-login` helper
# that mints an OIDC token via the device-code flow and writes it into a Nix
# netrc, plus home-manager / nix-darwin modules that install the helper and keep
# the token fresh on a schedule.
#
# It deliberately carries NO deployment values: the OIDC issuer/client id, the
# cache host, and the substituter + public key are all supplied by the consumer
# (through the module options, or `lib.mkNiks3Login`). That keeps a concrete
# deployment — its endpoints and public key — out of this repository, and makes
# the flake a generic client for any gated niks3 cache.
{
  description = ''
    An endpoint-free client for a gated niks3 binary cache: the `niks3-login`
    OIDC helper (device flow -> a token in the Nix netrc) and scheduling modules
    for home-manager and nix-darwin. The OIDC issuer/client and cache host are
    supplied by the consumer.
  '';

  # The one input. home-manager and nix-darwin are supplied by the consumer when
  # they import the modules below, so this flake stays a single line in their
  # lock — the whole adoption story.
  inputs.nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0";

  outputs =
    { self, nixpkgs }:
    let
      lib = nixpkgs.lib;

      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      # Note the helper is built from THIS flake's own nixpkgs (the lock), using
      # the consumer's system, so its store path is a function of only (this
      # nixpkgs, the deployment values) — a consumer's nixpkgs bump cannot force
      # a rebuild. For that to hold, consumers must NOT set
      # `niks3-flake.inputs.nixpkgs.follows = "nixpkgs"`.
    in
    {
      # The pieces a consumer's own flake composes.
      lib = {
        # Build the `niks3-login` wrapper against your own `pkgs` and deployment:
        #   niks3.lib.mkNiks3Login { pkgs = ...; issuer = ...; clientId = ...; host = ...; }
        # (`netrcFile` is optional; without it the helper writes
        # `${XDG_CONFIG_HOME:-$HOME/.config}/nix/netrc`.)
        mkNiks3Login = args: import ./lib/mk-niks3-login.nix ({ inherit lib; } // args);
      };

      # There is deliberately no prebuilt `packages.niks3-login`: the helper
      # embeds the deployment values, so it can only be built by a consumer that
      # supplies them (via `lib.mkNiks3Login`, or the modules below).

      # Scheduling modules: install the helper and keep the netrc token fresh.
      # home-manager and nix-darwin pass `pkgs`, `config`, `lib` when they
      # evaluate the module; this flake closes over only its own nixpkgs. The
      # deployment values are required options — the consumer sets them.
      #
      # `default` composes the scheduler + the `$PATH` install as two modules
      # (see the comment in lib/home-manager-packages.nix).
      homeManagerModules.default =
        { ... }:
        {
          imports = [
            (import ./lib/home-manager.nix { inherit nixpkgs lib; })
            (import ./lib/home-manager-packages.nix { inherit nixpkgs lib; })
          ];
        };
      darwinModules.default = import ./lib/nix-darwin.nix { inherit nixpkgs lib; };
      # Import on a Determinate Nix host, in addition to `default`.
      darwinModules.determinate = import ./lib/nix-darwin-determinate.nix { inherit lib; };

      formatter = lib.genAttrs systems (system: nixpkgs.legacyPackages.${system}.nixfmt);

      devShells = lib.genAttrs systems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShell {
            packages = with pkgs; [
              nixfmt
              jq
              kubelogin-oidc
            ];
          };
        }
      );

      checks = lib.genAttrs systems (
        system:
        import ./checks {
          pkgs = nixpkgs.legacyPackages.${system};
          inherit lib;
        }
      );
    };
}

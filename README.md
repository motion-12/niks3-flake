# niks3-flake

An **endpoint-free client** for a [niks3](https://github.com/Mic92/niks3)
binary cache whose read path is *gated*: the `niks3-login` helper mints an OIDC
token via the device-code flow and writes it into a Nix netrc, plus
home-manager / nix-darwin modules that install the helper and keep the token
fresh.

Nix can only present credentials to an HTTP substituter through its **netrc** —
it has no bearer-token or client-cert support — and niks3 takes the netrc
**password** as the token, so a fresh token must live in that file. That is the
whole reason this repo exists.

It deliberately carries **no deployment values**. The OIDC issuer/client id, the
cache host, and the substituter + public key are all supplied by the consumer
(module options, or `lib.mkNiks3Login`). Point it at any gated niks3 cache; no
concrete deployment appears in this repository.

## What you get

| output | what it is |
| --- | --- |
| `lib.mkNiks3Login` | build the login helper — `niks3.lib.mkNiks3Login { pkgs; issuer; clientId; host; }` |
| `homeManagerModules.default` | a home-manager module: installs the helper, schedules the refresh, points Nix at the netrc |
| `darwinModules.default` | the nix-darwin counterpart (installs the helper, wires the cache, schedules the refresh) |
| `darwinModules.determinate` | extra wiring for a Determinate Nix host — import alongside `default` |
| `formatter`, `devShells.default`, `checks` | `nixfmt`; `nixfmt` + `jq` + `kubelogin-oidc`; the contract checks |

Supported systems: `x86_64-linux`, `aarch64-linux`, `aarch64-darwin`.

There is no prebuilt `packages.niks3-login`: the helper embeds the deployment
values, so only a consumer that supplies them can build it.

## Quickstart

Add the input and pick a module:

```nix
{
  inputs.niks3.url = "github:motion-12/niks3-flake";

  outputs = inputs@{ niks3, nix-darwin, ... }: {
    darwinConfigurations."me" = nix-darwin.lib.darwinSystem {
      modules = [
        niks3.darwinModules.default
        {
          services.niks3-login = {
            enable = true;
            issuer = "https://idp.example/realms/example";
            clientId = "example-cli";
            host = "cache.example";
            substituters = [ "https://cache.example" ];
            publicKeys = [ "cache.example-1:AbCd…" ];
          };
        }
      ];
    };
  };
}
```

The home-manager module takes the same `issuer`/`clientId`/`host` (it does not
wire substituters — set those in your own `nix.settings`).

### Options

| option | type | default | meaning |
| --- | --- | --- | --- |
| `services.niks3-login.enable` | bool | `false` | install the helper and schedule the refresh |
| `services.niks3-login.issuer` | str | — | OIDC issuer URL (required) |
| `services.niks3-login.clientId` | str | — | OIDC client id (required) |
| `services.niks3-login.host` | str | — | netrc `machine` host (required) |
| `services.niks3-login.interval` | int | `180` | seconds between refreshes |
| `services.niks3-login.netrcFile` | null or str | `null` | where the helper writes; `null` → the primary user's `~/.config/nix/netrc` (home-manager) / the console user's (nix-darwin) |
| `services.niks3-login.manageNixConf` | bool | `true` | *(home-manager)* set `nix.settings.netrc-file` (and default `nix.package`); set `false` where home-manager must not manage `nix.conf` |
| `services.niks3-login.substituters` | list of str | `[]` | *(nix-darwin)* cache substituters to add |
| `services.niks3-login.publicKeys` | list of str | `[]` | *(nix-darwin)* trusted public keys for those |

On Linux the module installs a systemd user timer (`niks3-login-refresh`, one
minute after boot then every `interval`, `Persistent`); on Darwin a launchd agent
with the equivalent settings.

The module puts `niks3-login` on `$PATH`, so the first (interactive) login is
just `niks3-login`; the schedule then runs `niks3-login --refresh`.

### Determinate Nix

Determinate's nix-darwin module disables nix-darwin's own `nix.settings` (so it
would ignore the cache config) and reads extra netrc files from
`determinateNix.determinateNixd.authentication.additionalNetrcSources` (note the
nesting — it also rejects `netrc-file` as a `customSettings` key), and it refuses
to start if a listed netrc is missing.

On a Determinate host, import `darwinModules.determinate` **in addition to**
`darwinModules.default` (with Determinate's own nix-darwin module). It mirrors
the cache into `determinateNix.customSettings` and lists the netrc in
`determinateNixd.authentication.additionalNetrcSources`; `default` seeds an empty
user-owned netrc at activation. Keeping it a separate module is deliberate —
`default` never names `determinateNix`, so it evaluates on a plain nix-darwin
host:

```nix
modules = [
  determinate.darwinModules.default
  niks3.darwinModules.default
  niks3.darwinModules.determinate   # Determinate hosts only
  { determinateNix.enable = true; services.niks3-login = { enable = true; /* … */ }; }
];
```

## The token helper

```
niks3-login             # interactive device flow (first login)
niks3-login --refresh   # non-interactive; refreshes silently and never blocks
```

- **`--refresh` never blocks.** It refreshes from the kubelogin cache under a
  `timeout 20`, writes nothing on failure, and exits non-zero — so a timer or
  agent can run it unattended without risk of a wedged unit.
- The script rewrites only the `machine <host>` entry, leaving every other netrc
  entry untouched, and `chmod 600`s the file.
- `NIKS3_NETRC` overrides where it writes; the default is
  `${XDG_CONFIG_HOME:-$HOME/.config}/nix/netrc`.
- To build against your own `pkgs`, use
  `niks3.lib.mkNiks3Login { pkgs; issuer; clientId; host; /* netrcFile; */ }`.

## The OIDC client

The helper authenticates via the device-code grant
(`urn:ietf:params:oauth:grant-type:device_code`) for the first login and the
refresh-token grant (`refresh_token`) so `--refresh` is non-interactive; it
requests the `offline_access` scope. The client must be a **public** client (no
client secret — it is a CLI), and the access token must carry whatever audience /
group claims your cache checks. Read access is gated server-side.

## Development

```sh
nix develop          # nixfmt + jq + kubelogin-oidc
nix fmt              # nixfmt (no directory argument)
nix flake check      # builds the host-system checks, evaluates the rest
```

CI (`.github/workflows/check.yml`) runs `nix flake check -L` on `x86_64-linux`,
which is also the only place the Linux build is exercised; the other systems are
evaluated, not built.

Checks:

- `script-surface` — greps the built wrapper for the kubelogin invocation, the
  device-code grant, the `offline_access` scope, the configured host, the
  `--refresh` mode and the `timeout 20` bound.
- `refresh-nonzero` — runs `niks3-login --refresh` with a scratch netrc and no
  cached token and asserts it exits non-zero (and writes nothing) within ~25s.

## License

MIT © Motion 12. See `LICENSE`.

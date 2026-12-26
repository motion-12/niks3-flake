# AGENTS.md

Guidance for AI coding agents working in this repo. Repo-specific and
non-obvious facts only; `README.md` is the full manual.

## What this is

An **endpoint-free client** for a gated niks3 binary cache, as a Nix flake
library. niks3's read path can be gated; Nix can only present credentials to an
HTTP substituter through its netrc, so this repo ships the `niks3-login` helper
(OIDC device flow → a token in the Nix netrc) and home-manager / nix-darwin
modules that install the helper and refresh the token on a schedule.

It carries **no deployment values** — the OIDC issuer/client id, cache host, and
substituter + public key are required options the consumer sets. Keep it that
way: a concrete endpoint must never be committed here.

## Layout — where to change what

| path | role |
| --- | --- |
| `flake.nix` | Outputs: `lib.mkNiks3Login`, the two modules, `formatter`, `devShells`, `checks`. |
| `lib/mk-niks3-login.nix` | The `niks3-login` wrapper (`writeShellApplication`): device flow, the `--refresh` mode, and the netrc rewrite. The **one source of truth** for the script. |
| `lib/home-manager.nix` | The home-manager module: `services.niks3-login.*`, a systemd user timer on Linux and a launchd agent on Darwin, plus the helper on `$PATH`. |
| `lib/nix-darwin.nix` | The nix-darwin module: same options, `launchd.user.agents`, cache wiring, the netrc seed. Never names `determinateNix`. |
| `lib/nix-darwin-determinate.nix` | Extra nix-darwin module (`darwinModules.determinate`) for Determinate hosts: mirrors the cache into `determinateNix.customSettings` + `determinateNixd.authentication.additionalNetrcSources`. |
| `checks/default.nix` | Wires the contract checks. |
| `checks/script-surface.nix` | Greps the built wrapper for the login surface. |
| `checks/refresh-nonzero.nix` | Runs `--refresh` unauthenticated and asserts it fails fast. |
| `.github/workflows/check.yml` | CI: `nix flake check -L` on `x86_64-linux`. |

## Invariants and gotchas (read before editing)

1. **No deployment values in this repo.** `issuer`, `clientId`, `host`,
   `substituters`, `publicKeys` are required options / arguments with no
   defaults, and the checks use `*.example.invalid` placeholders. Do not bake a
   real deployment in. (The repo may be public; a concrete endpoint must not
   appear in the tree or history.)

2. **The library has exactly one input (`nixpkgs`).** Its whole adoption story
   is a single line in a consumer's lock. Do not add `home-manager` or
   `nix-darwin` as inputs: the consumer supplies them when it imports
   `homeManagerModules.default` / `darwinModules.default`, and the modules take
   `{ config, pkgs, ... }` from *their* evaluation.

3. **Everything is built from this flake's own nixpkgs** (the lock), using the
   consumer's system, so the wrapper's store path is a function of only (this
   nixpkgs, the deployment values) and a consumer's nixpkgs bump cannot force a
   rebuild. For that to hold, consumers must **not** set
   `niks3-flake.inputs.nixpkgs.follows = "nixpkgs"`.

4. **The `--refresh` contract.** `niks3-login --refresh` is what the timers and
   agents run, so it must be safe to run unattended: it refreshes from the
   kubelogin cache under `timeout 20`, writes **nothing** if it cannot get a
   token, and exits **non-zero** — it must never hang. `checks/refresh-nonzero`
   pins that. Breaking the timeout or the non-zero exit breaks every scheduler.

5. **No prebuilt `packages.niks3-login`.** The helper embeds the deployment
   values, so it can only be built by a consumer that supplies them
   (`lib.mkNiks3Login`). Don't add a defaulted package.

6. **The two modules mirror each other.** Both declare the same
   `services.niks3-login` options and build the same script; the scheduler
   differs (systemd timer / home-manager launchd / nix-darwin
   `launchd.user.agents`). The home-manager module additionally wires
   `nix.conf` (unless `manageNixConf = false`); the nix-darwin module wires the
   cache and handles Determinate. Edit one, check the other.

7. **home-manager `config` is `lib.mkMerge` of `lib.mkIf` branches, with the
   gated `nix.conf` branch LAST — order is load-bearing.** An *empty*
   `nix.settings` (what `manageNixConf = false` produces) makes home-manager
   drop the *sibling* definitions that come after that branch — the scheduling
   and the `home.packages` helper silently vanish. Keep the gated nix branch
   last. The branches also use `lib.mkIf` (lazy) rather than
   `lib.optionalAttrs pkgs.stdenv… … // …`, which would force the `pkgs` module
   argument mid-resolution (infinite recursion).

8. **home-manager refuses to generate `nix.conf` while `nix.package` is null.**
   Declaring any `nix.settings` makes home-manager write `~/.config/nix/nix.conf`
   and assert `nix.package != null`. So the module also sets
   `nix.package = lib.mkDefault pkgs.nix` in the gated branch. Determinate pins
   `nix.package = null`, which is why `manageNixConf = false` exists.

9. **Determinate is a separate module, on purpose.** Determinate's nix-darwin
   module disables nix-darwin's `nix.settings` and reads extra netrc files from
   `determinateNix.determinateNixd.authentication.additionalNetrcSources`
   (note the nesting; it rejects `netrc-file` as a `customSettings` key), and
   refuses to start if a listed netrc is missing. That wiring lives in
   `lib/nix-darwin-determinate.nix` (`darwinModules.determinate`), **not** in
   `lib/nix-darwin.nix`: a `lib.mkIf useDeterminate { determinateNix…; }` still
   registers the definition and trips nix-darwin's undeclared-option check on a
   plain host, and an `options ? determinateNix` presence test in a `mkIf`
   condition forces `options`/`config` mid-fixpoint → infinite recursion. So
   `default` never names `determinateNix`, and a Determinate host imports
   `determinate` alongside it. `default` seeds the netrc at activation (hooked
   before launchd, `[ ! -e ]`-guarded) because determinate refuses to start
   without it.

10. **Nix only sees tracked files.** `git add -A` before `nix build` /
    `nix flake check`, or untracked `lib/` edits are invisible to the flake.

11. **`nix fmt`** takes no directory argument. The formatter is `nixfmt`.

## Verification

```sh
nix develop                       # nixfmt + jq + kubelogin-oidc
nix fmt                           # nixfmt
git add -A && nix flake check     # the two contract checks
```

`nix flake check` builds the current system's checks and evaluates the rest
(systems: `aarch64-darwin`, `aarch64-linux`, `x86_64-linux`). CI runs it on
`x86_64-linux`. There is no publish workflow: this repo only ships a script, so
its artefacts are cheap to build.

## Conventions

- Comments explain *why* (the constraint, the measured failure), not what the
  code says — match the existing tone.
- Commits are imperative and scoped (`feat:`, `fix:`, `docs:`, `chore:`); push
  to `origin/main`.

# `niks3-login --refresh` must fail fast — and write nothing — when there is no
# reachable OIDC provider and no cached token, rather than hanging the caller (a
# systemd timer or launchd agent). The script's own `timeout 20` bounds the
# refresh; the outer `timeout 25` is a safety net for the check itself. The
# values below are placeholders — this repo carries no concrete deployment.
{ pkgs, lib }:
let
  login = import ../lib/mk-niks3-login.nix {
    inherit pkgs lib;
    issuer = "https://idp.example.invalid/realms/example";
    clientId = "example-cli";
    host = "cache.example.invalid";
  };
in
pkgs.runCommand "niks3-login-refresh-nonzero" { } ''
  export HOME="$(mktemp -d)" # a scratch dir => no kubelogin token cache
  netrc="$(mktemp)"
  export NIKS3_NETRC="$netrc"

  if timeout 25 ${login}/bin/niks3-login --refresh; then
    echo "FAIL: --refresh succeeded with no reachable OIDC provider" >&2
    exit 1
  fi

  if grep -q password "$netrc"; then
    echo "FAIL: --refresh wrote a token without obtaining one" >&2
    exit 1
  fi

  touch $out
''

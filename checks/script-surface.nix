# The wrapper's contract surface. Building the check builds the helper, and the
# greps pin the pieces the login flow, the configured deployment and the
# scheduler rely on. The values below are placeholders — this repo carries no
# concrete deployment.
{ pkgs, lib }:
let
  issuer = "https://idp.example.invalid/realms/example";
  clientId = "example-cli";
  host = "cache.example.invalid";

  login = import ../lib/mk-niks3-login.nix {
    inherit
      pkgs
      lib
      issuer
      clientId
      host
      ;
  };
in
pkgs.runCommand "niks3-login-script-surface" { } ''
  login="${login}/bin/niks3-login"

  check() {
    if ! grep -qF -- "$2" "$1"; then
      echo "FAIL: niks3-login is missing this fragment: $2" >&2
      exit 1
    fi
  }

  check "$login" 'kubectl-oidc_login' "the kubelogin invocation"
  check "$login" '--grant-type=device-code' "the device-code flow"
  check "$login" '--oidc-extra-scope=offline_access' "the offline refresh scope"
  check "$login" '${host}' "the configured cache host"
  check "$login" '--refresh' "the non-interactive refresh mode"
  check "$login" 'timeout 20' "the never-block refresh timeout"

  touch $out
''

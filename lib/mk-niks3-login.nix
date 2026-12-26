# niks3-login — get an OIDC token for a niks3 binary cache and write it into a
# Nix netrc, so `nix` can pull from the gated read proxy.
#
# Nix cannot send a bearer token (nor a client cert) for a substituter: it only
# sends HTTP basic-auth from `netrc-file`, and niks3 takes the basic-auth
# *password* as the token. So a fresh token must live in a netrc file.
#
#   niks3-login             # interactive device flow (first login)
#   niks3-login --refresh   # non-interactive; silently refreshes from the
#                           # kubelogin cache, and never blocks (times out)
#
# Point Nix at the file it writes: `netrc-file = <path>` in nix.conf.
{
  pkgs,
  lib,
  issuer,
  clientId,
  host,
  netrcFile ? null,
}:
let
  netrcDefault =
    if netrcFile == null then "\${XDG_CONFIG_HOME:-$HOME/.config}/nix/netrc" else netrcFile;
in
pkgs.writeShellApplication {
  name = "niks3-login";
  runtimeInputs = with pkgs; [
    kubelogin-oidc
    jq
    coreutils
  ];
  text = ''
    issuer=${lib.escapeShellArg issuer}
    client_id=${lib.escapeShellArg clientId}
    host=${lib.escapeShellArg host}

    mode=interactive
    if [ "''${1:-}" = "--refresh" ]; then
      mode=refresh
    elif [ $# -gt 0 ]; then
      echo "usage: niks3-login [--refresh]" >&2
      exit 2
    fi

    netrc="''${NIKS3_NETRC:-${netrcDefault}}"
    mkdir -p "$(dirname "$netrc")"

    get_token() {
      if [ "$mode" = refresh ]; then
        timeout 20 kubectl-oidc_login get-token \
          --oidc-issuer-url="$issuer" --oidc-client-id="$client_id" \
          --grant-type=device-code --oidc-extra-scope=offline_access
      else
        kubectl-oidc_login get-token \
          --oidc-issuer-url="$issuer" --oidc-client-id="$client_id" \
          --grant-type=device-code --oidc-extra-scope=offline_access
      fi
    }

    if [ "$mode" = interactive ]; then
      echo "niks3-login: requesting an OIDC token from $issuer (device flow)..." >&2
      out=$(get_token)
    else
      out=$(get_token 2>/dev/null)
    fi
    tok=$(printf '%s' "$out" | jq -r '.status.token' 2>/dev/null)

    if [ -z "$tok" ] || [ "$tok" = "null" ]; then
      if [ "$mode" = interactive ]; then
        echo "niks3-login: the OIDC provider returned no token" >&2
      fi
      exit 1
    fi

    umask 077
    tmp="$(mktemp)"
    if [ -f "$netrc" ]; then
      awk -v h="$host" '
        function flush() { if (mach != "" && mach != h) print block; block = ""; mach = "" }
        /^[ \t]*machine[ \t]/ { flush(); mach = $2; block = $0; next }
        { block = (block == "" ? $0 : block "\n" $0) }
        END { flush() }
      ' "$netrc" > "$tmp"
    fi
    printf 'machine %s\n  login nix\n  password %s\n' "$host" "$tok" >> "$tmp"
    mv "$tmp" "$netrc"
    chmod 600 "$netrc"
    if [ "$mode" = interactive ]; then
      echo "niks3-login: wrote a fresh $host token to $netrc" >&2
    fi
  '';
}

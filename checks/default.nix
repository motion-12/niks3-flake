# The consumer-visible contract of the helper, asserted at build time so a
# refactor cannot silently drop a piece a consumer, a scheduler or the refresh
# path depends on. Each check lives in its own file.
{ pkgs, lib }:
{
  script-surface = import ./script-surface.nix { inherit pkgs lib; };
  refresh-nonzero = import ./refresh-nonzero.nix { inherit pkgs lib; };
}

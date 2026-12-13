#!/usr/bin/env bash
# GAMP-ID: FS-960-HDS-010-SDS-016-SMS-090
# GAMP-SCOPE: software-module-test (construction-only: builds the renderer
# host service closure; starts no Containerlab topology)
#
# Proves the runtime service executes the generator package from its system
# closure, not through `nix run`, and that the generator is in the built
# package's runtime closure. A source grep cannot show which store path the
# service will actually execute.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

fail() {
  echo "FAIL FS-960-HDS-010-SDS-016-SMS-090: $*" >&2
  exit 1
}

service_package() {
  local generator="$1"
  local expr="${tmp_dir}/service-$2.nix"
  sed "s|@GENERATOR@|${generator}|g" >"${expr}" <<'NIX'
let
  flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
  system = builtins.currentSystem;
  pkgs = flake.inputs.nixpkgs.legacyPackages.${system};
  eval = import (flake.inputs.nixpkgs + "/nixos/lib/eval-config.nix") {
    inherit system;
    modules = [
      (builtins.getEnv "REPO_ROOT" + "/host-module.nix")
      {
        boot.loader.grub.enable = false;
        fileSystems."/" = { device = "/dev/vda"; fsType = "ext4"; };
        system.stateVersion = "24.11";
      }
    ];
    specialArgs = {
      inherit pkgs;
      clabDeploymentHost = "s-router-clab";
      clabRendererInputJsonPath = "/tmp/bundle.json";
      clabRendererInventoryJsonPath = "/tmp/inventory.json";
      clabCanonicalBundleIdentity = "audit";
      clabCanonicalBindingIdentity = "audit";
      containerlabLinuxRendererInput = {};
      containerlabLinuxRendererSelf = builtins.getEnv "REPO_ROOT";
      containerlabLinuxGenerateClabConfig = @GENERATOR@;
    };
  };
in
  builtins.head (builtins.filter
    (p: (p.pname or p.name or "") == "s-router-clab-render-live")
    eval.config.environment.systemPackages)
NIX

  REPO_ROOT="${repo_root}" nix build --no-link --print-out-paths \
    --impure --no-write-lock-file --expr "$(<"${expr}")" 2>/dev/null
}

assert_service_closure() {
  local package="$1"
  local generator="$2"
  local label="$3"
  local script="${package}/bin/s-router-clab-render-live"

  [[ -x "${script}" ]] || fail "${label}: missing built service script: ${script}"
  grep -Fq "${generator}/bin/generate-clab-config" "${script}" \
    || fail "${label}: service script does not execute ${generator}/bin/generate-clab-config"
  if grep -Fq 'nix run' "${script}"; then
    fail "${label}: service script still invokes nix run"
  fi
  nix-store -qR "${package}" | grep -Fxq "${generator}" \
    || fail "${label}: generator ${generator} is not in the service runtime closure"
}

real_generator="$(nix build --no-link --print-out-paths --impure --no-write-lock-file \
  "path:${repo_root}#generate-clab-config" 2>/dev/null)" \
  || fail "failed to build the locked generate-clab-config package"

real_service="$(service_package 'flake.packages.${system}.generate-clab-config' real)" \
  || fail "failed to build the renderer service with the locked generator"
assert_service_closure "${real_service}" "${real_generator}" "real generator"

# Seeded negative: with a different generator package, the same assertion must
# reject the built service. This proves the check reads the actual closure
# instead of a source-file spelling.
fake_service="$(service_package 'pkgs.hello' fake)" \
  || fail "failed to build the seeded-negative renderer service"
if ( assert_service_closure "${fake_service}" "${real_generator}" "seeded negative" >/dev/null 2>&1 ); then
  fail "seeded negative: service built with pkgs.hello was accepted as using the real generator"
fi

echo "PASS FS-960-HDS-010-SDS-016-SMS-090"

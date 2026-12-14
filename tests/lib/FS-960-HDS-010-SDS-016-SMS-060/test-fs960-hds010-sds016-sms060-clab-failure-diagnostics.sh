#!/usr/bin/env bash
# GAMP-ID: FS-960-HDS-010-SDS-016-SMS-060
# GAMP-SCOPE: software-module-test (focused construction test)
# Tests CLAB failure diagnostic classification from the production deploy-clab.sh
# functions, build.sh cache-progress gate, and host-module host prerequisites.
# Non-destructive: uses fake binaries, no real Docker or Containerlab.
#
# Failure classes tested:
#  - privilege_failure: docker permission denied, sudo password required
#  - missing_artifacts: missing canonical bundle JSON, missing renderer inventory,
#    missing cache evidence
#  - deployment_failure: no running fabric containers, no non-loopback interface
#  - cache_build_save_progress: cache-miss save gate in build.sh
#  - host prerequisites: missing/read-only /etc/hosts rejected by host-module.nix
#
# Seeded negative: privilege_failure is NOT classified as deployment_failure.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
deploy_script="${repo_root}/deploy-clab.sh"
build_script="${repo_root}/docker-clab-frr-plus-tooling/build.sh"
host_module="${repo_root}/host-module.nix"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

fake_bin="${tmp_dir}/bin"
mkdir -p "${fake_bin}"

# This test verifies failure classification from deploy-clab.sh. The HAT
# full-test gate can oversubscribe the host enough for an inner GNU timeout to
# kill a fake command before it emits the diagnostic under test, so fake timeout
# in the isolated PATH and keep the classifier assertions unchanged.
cat >"${fake_bin}/timeout" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--foreground" ]]; then
  shift
fi
if (($# > 0)); then
  shift
fi
exec "$@"
SH
chmod +x "${fake_bin}/timeout"

# Extract the production functions under test from deploy-clab.sh.
extract_function() {
  local name="$1"
  awk -v fn="${name}" '$0 == fn "() {" { flag = 1 } flag { print } flag && $0 == "}" { exit }' "${deploy_script}"
}

functions_file="${tmp_dir}/deploy-clab-functions.sh"
{
  printf 'log() { printf "[deploy-clab] %%s\\n" "$*"; }\n'
  for fn in fail wait_for_docker ensure_tooling_image_cache verify_fabric_containers stop_containerlab_deploy run_containerlab_deploy_once; do
    extract_function "${fn}"
  done
} >"${functions_file}"
bash -n "${functions_file}"
# shellcheck source=/dev/null
source "${functions_file}"

# Keep this bounded but high enough for the HAT full-test gate, where this fake
# sudo/docker check runs under heavy cross-repo Nix/build parallel load.
docker_info_timeout_seconds=30
systemctl_timeout_seconds=1
deploy_timeout_seconds=30
deploy_idle_timeout_seconds=5
deploy_max_workers=1
containerlab_api_timeout=5s

failures=0
diagnostic_wait_seconds="${FS960_TEST_DOCKER_WAIT_SECONDS:-60}"

# ===========================================================================
# PRIVILEGE FAILURE TESTS (wait_for_docker diagnostics)
# ===========================================================================

# Test 1: Docker daemon not running — "Cannot connect" on stderr.
cat >"${fake_bin}/docker" <<'SH'
#!/usr/bin/env bash
echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2
exit 1
SH
chmod +x "${fake_bin}/docker"

cat >"${fake_bin}/systemctl" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "${fake_bin}/systemctl"

if (
  export PATH="${fake_bin}:${PATH}"
  export CLAB_DOCKER_WAIT_SECONDS=2
  export CLAB_TEST_EUID=1000
  export CLAB_TEST_DISABLE_SUDO=1
  wait_for_docker
) 2>"${tmp_dir}/test1.stderr"; then
  echo "FAIL test1: expected daemon-absence failure but got success" >&2
  failures=$((failures + 1))
else
  if grep -q 'docker did not become ready after 2s (daemon may not be running or unreachable)' "${tmp_dir}/test1.stderr"; then
    echo "PASS test1: daemon-absence distinguished [privilege_failure subclass: daemon-unreachable]"
  else
    echo "FAIL test1: wrong diagnostic for daemon absence" >&2
    cat "${tmp_dir}/test1.stderr" >&2
    failures=$((failures + 1))
  fi
fi

# Test 2: Permission denied — "Got permission denied" on stderr.
permission_bin="${tmp_dir}/bin-test2-permission"
mkdir -p "${permission_bin}"
cat >"${permission_bin}/docker" <<'SH'
#!/usr/bin/env bash
echo "Got permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock" >&2
exit 1
SH
chmod +x "${permission_bin}/docker"

if (
  export PATH="${permission_bin}:${fake_bin}:${PATH}"
  export CLAB_DOCKER_WAIT_SECONDS="${diagnostic_wait_seconds}"
  export CLAB_TEST_EUID=1000
  export CLAB_TEST_DISABLE_SUDO=1
  wait_for_docker
) 2>"${tmp_dir}/test2.stderr"; then
  echo "FAIL test2: expected permission-denied failure but got success" >&2
  failures=$((failures + 1))
else
  if grep -q 'docker permission denied — user not authorized to access Docker daemon' "${tmp_dir}/test2.stderr"; then
    echo "PASS test2: permission-denied distinguished [privilege_failure]"
  else
    echo "FAIL test2: wrong diagnostic for permission denied" >&2
    cat "${tmp_dir}/test2.stderr" >&2
    failures=$((failures + 1))
  fi
fi

# Test 3: sudo -n fails with "password is required".
sudo_password_bin="${tmp_dir}/bin-test3-sudo-password"
mkdir -p "${sudo_password_bin}"
cat >"${sudo_password_bin}/docker" <<'SH'
#!/usr/bin/env bash
echo "FAIL: docker called directly when sudo was expected" >&2
exit 99
SH
chmod +x "${sudo_password_bin}/docker"

cat >"${sudo_password_bin}/sudo" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == "-n" ]]; then
  echo "sudo: a password is required" >&2
  exit 1
fi
shift
exec "$@"
SH
chmod +x "${sudo_password_bin}/sudo"

if (
  export PATH="${sudo_password_bin}:${fake_bin}:${PATH}"
  export CLAB_DOCKER_WAIT_SECONDS="${diagnostic_wait_seconds}"
  export CLAB_TEST_EUID=1000
  wait_for_docker
) 2>"${tmp_dir}/test3.stderr"; then
  echo "FAIL test3: expected sudo-password failure but got success" >&2
  failures=$((failures + 1))
else
  if grep -q 'docker privilege check failed — sudo -n requires NOPASSWD' "${tmp_dir}/test3.stderr"; then
    echo "PASS test3: sudo-password-required distinguished [privilege_failure subclass: no-NOPASSWD]"
  else
    echo "FAIL test3: wrong diagnostic for sudo password" >&2
    cat "${tmp_dir}/test3.stderr" >&2
    failures=$((failures + 1))
  fi
fi

# ===========================================================================
# MISSING ARTIFACTS TESTS — execute the real deploy-clab.sh entrypoint
# ===========================================================================

printf '{}\n' >"${tmp_dir}/inventory.json"

# Test 4: Missing canonical bundle JSON.
if CLAB_RENDERER_ROOT="${repo_root}" \
  bash "${deploy_script}" --dry-run --work-dir "${tmp_dir}/test4-work" \
    "${tmp_dir}/nonexistent-bundle.json" "${tmp_dir}/inventory.json" \
    >/dev/null 2>"${tmp_dir}/test4.stderr"; then
  echo "FAIL test4: expected missing-bundle failure but got success" >&2
  failures=$((failures + 1))
else
  if grep -q 'missing or empty canonical bundle JSON' "${tmp_dir}/test4.stderr"; then
    echo "PASS test4: missing canonical bundle distinguished [missing_artifacts]"
  else
    echo "FAIL test4: wrong diagnostic for missing canonical bundle" >&2
    cat "${tmp_dir}/test4.stderr" >&2
    failures=$((failures + 1))
  fi
fi

# Test 5: Missing renderer inventory JSON.
printf '{"kind":"network-realization-bundle"}\n' >"${tmp_dir}/bundle.json"
if CLAB_RENDERER_ROOT="${repo_root}" \
  bash "${deploy_script}" --dry-run --work-dir "${tmp_dir}/test5-work" \
    "${tmp_dir}/bundle.json" "${tmp_dir}/nonexistent-inventory.json" \
    >/dev/null 2>"${tmp_dir}/test5.stderr"; then
  echo "FAIL test5: expected missing-inventory failure but got success" >&2
  failures=$((failures + 1))
else
  if grep -q 'missing or empty renderer inventory JSON' "${tmp_dir}/test5.stderr"; then
    echo "PASS test5: missing renderer inventory distinguished [missing_artifacts]"
  else
    echo "FAIL test5: wrong diagnostic for missing renderer inventory" >&2
    cat "${tmp_dir}/test5.stderr" >&2
    failures=$((failures + 1))
  fi
fi

# Test 6: Missing cache evidence — execute production ensure_tooling_image_cache
# against a builder that exits successfully without writing evidence.
fake_cache_repo="${tmp_dir}/fake-cache-renderer"
mkdir -p "${fake_cache_repo}/docker-clab-frr-plus-tooling"
cat >"${fake_cache_repo}/docker-clab-frr-plus-tooling/build.sh" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "${fake_cache_repo}/docker-clab-frr-plus-tooling/build.sh"

if (
  repo_root="${fake_cache_repo}"
  tooling_cache_evidence_file="${tmp_dir}/test6/missing-evidence.json"
  mkdir -p "${tmp_dir}/test6"
  ensure_tooling_image_cache
) >/dev/null 2>"${tmp_dir}/test6.stderr"; then
  echo "FAIL test6: expected missing-cache-evidence failure but got success" >&2
  failures=$((failures + 1))
else
  if grep -q 'missing Docker tooling image cache evidence' "${tmp_dir}/test6.stderr"; then
    echo "PASS test6: missing cache evidence distinguished [missing_artifacts]"
  else
    echo "FAIL test6: wrong diagnostic for missing cache evidence" >&2
    cat "${tmp_dir}/test6.stderr" >&2
    failures=$((failures + 1))
  fi
fi

# ===========================================================================
# DEPLOYMENT FAILURE TESTS — execute production verify_fabric_containers
# ===========================================================================

cat >"${tmp_dir}/non-empty.clab.yml" <<'YAML'
name: fabric
topology:
  nodes:
    router:
      kind: linux
YAML

# Test 7: No running fabric containers.
empty_ps_bin="${tmp_dir}/bin-test7-empty-ps"
mkdir -p "${empty_ps_bin}"
cat >"${empty_ps_bin}/docker" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "ps" ]]; then
  exit 0
fi
exit 2
SH
chmod +x "${empty_ps_bin}/docker"

if (
  export PATH="${empty_ps_bin}:${fake_bin}:${PATH}"
  topology_file="${tmp_dir}/non-empty.clab.yml"
  verify_fabric_containers "s-router"
) >/dev/null 2>"${tmp_dir}/test7.stderr"; then
  echo "FAIL test7: expected deployment failure but got success" >&2
  failures=$((failures + 1))
else
  if grep -q 'no running fabric containers found for lab s-router' "${tmp_dir}/test7.stderr"; then
    echo "PASS test7: deployment failure - no containers distinguished [deployment_failure]"
  else
    echo "FAIL test7: wrong diagnostic for deployment failure" >&2
    cat "${tmp_dir}/test7.stderr" >&2
    failures=$((failures + 1))
  fi
fi

# Test 8: Container has no non-loopback interface.
no_iface_bin="${tmp_dir}/bin-test8-no-iface"
mkdir -p "${no_iface_bin}"
cat >"${no_iface_bin}/docker" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  ps) printf 'clab-s-router-core-01\n' ;;
  exec) exit 1 ;;
  inspect) printf 'healthy\n' ;;
  *) exit 2 ;;
esac
SH
chmod +x "${no_iface_bin}/docker"

if (
  export PATH="${no_iface_bin}:${fake_bin}:${PATH}"
  topology_file="${tmp_dir}/non-empty.clab.yml"
  verify_fabric_containers "s-router"
) >/dev/null 2>"${tmp_dir}/test8.stderr"; then
  echo "FAIL test8: expected interface verification failure but got success" >&2
  failures=$((failures + 1))
else
  if grep -q 'container clab-s-router-core-01 has no non-loopback interface up' "${tmp_dir}/test8.stderr"; then
    echo "PASS test8: deployment failure - no non-loopback interface distinguished [deployment_failure]"
  else
    echo "FAIL test8: wrong diagnostic for interface verification" >&2
    cat "${tmp_dir}/test8.stderr" >&2
    failures=$((failures + 1))
  fi
fi

# ===========================================================================
# SEEDED NEGATIVES — production failure paths preserve category and context
# ===========================================================================

# Test 9: Permission denial must not be reported as deployment or artifact failure.
permission_seed_bin="${tmp_dir}/bin-test9-permission-seed"
mkdir -p "${permission_seed_bin}"
cat >"${permission_seed_bin}/docker" <<'SH'
#!/usr/bin/env bash
echo "Got permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock" >&2
exit 1
SH
chmod +x "${permission_seed_bin}/docker"

rm -f "${fake_bin}/sudo"

if (
  export PATH="${permission_seed_bin}:${fake_bin}:${PATH}"
  export CLAB_DOCKER_WAIT_SECONDS="${diagnostic_wait_seconds}"
  export CLAB_TEST_EUID=1000
  export CLAB_TEST_DISABLE_SUDO=1
  wait_for_docker
) 2>"${tmp_dir}/test9.stderr"; then
  echo "FAIL test9: expected failure but got success" >&2
  failures=$((failures + 1))
else
  stderr_text="$(cat "${tmp_dir}/test9.stderr")"
  if ! echo "${stderr_text}" | grep -q 'docker permission denied'; then
    echo "FAIL test9 (seeded negative): permission denied NOT classified as privilege_failure" >&2
    echo "  stderr: ${stderr_text}" >&2
    failures=$((failures + 1))
  elif echo "${stderr_text}" | grep -q 'no running fabric containers found'; then
    echo "FAIL test9 (seeded negative): privilege_failure misclassified as deployment_failure" >&2
    echo "  stderr: ${stderr_text}" >&2
    failures=$((failures + 1))
  elif echo "${stderr_text}" | grep -q 'missing or empty'; then
    echo "FAIL test9 (seeded negative): privilege_failure misclassified as missing_artifacts" >&2
    echo "  stderr: ${stderr_text}" >&2
    failures=$((failures + 1))
  else
    echo "PASS test9: seeded negative — privilege_failure correctly NOT misclassified as deployment or artifact failure"
  fi
fi

# Test 10: Production fail() preserves direct-host context and locked-source
# identity on privilege failure, without reporting deployment/artifact categories.
if (
  export PATH="${permission_seed_bin}:${fake_bin}:${PATH}"
  export CLAB_DOCKER_WAIT_SECONDS="${diagnostic_wait_seconds}"
  export CLAB_TEST_EUID=1000
  export CLAB_TEST_DISABLE_SUDO=1
  export CLAB_FAILURE_CONTEXT=direct-host-clab-audit
  export CLAB_LOCKED_SOURCE_IDENTITY=locked-hat-source-audit
  wait_for_docker
) 2>"${tmp_dir}/test10.stderr"; then
  echo "FAIL test10: seeded negative — privilege failure unexpectedly accepted" >&2
  failures=$((failures + 1))
elif grep -q 'docker permission denied' "${tmp_dir}/test10.stderr" \
  && grep -q '\[directHostContext=direct-host-clab-audit lockedSource=locked-hat-source-audit\]' "${tmp_dir}/test10.stderr" \
  && ! grep -q 'no running fabric containers found' "${tmp_dir}/test10.stderr" \
  && ! grep -q 'missing or empty' "${tmp_dir}/test10.stderr"; then
  echo "PASS test10: production privilege failure preserves context and does not misclassify"
else
  echo "FAIL test10: production privilege failure lost context or was misclassified" >&2
  cat "${tmp_dir}/test10.stderr" >&2
  failures=$((failures + 1))
fi

# Test 11: Production build.sh cache-progress gate distinguishes cache save in
# progress/missing from runtime absence, with corrected build-and-save recovery.
cache_progress_bin="${tmp_dir}/bin-test11-cache"
mkdir -p "${cache_progress_bin}"
cat >"${cache_progress_bin}/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
state_dir="${FAKE_DOCKER_STATE_DIR:?}"
image_id_file="${state_dir}/image-id"
case "${1:-}" in
  image)
    [[ "${2:-}" == "inspect" ]] || exit 2
    format=""
    if [[ "${3:-}" == "--format" ]]; then
      format="${4:-}"
    fi
    [[ -f "${image_id_file}" ]] || exit 1
    if [[ "${format}" == *".Config.Labels"* ]]; then
      printf '%s\n' "${CLAB_FRR_TOOLING_CACHE_KEY}"
    else
      cat "${image_id_file}"
    fi
    ;;
  build)
    printf 'sha256:built\n' >"${image_id_file}"
    ;;
  run)
    exit 0
    ;;
  save)
    shift
    output=""
    while (($# > 0)); do
      case "$1" in
        -o) output="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    [[ -n "${output}" ]] || exit 2
    mkdir -p "$(dirname "${output}")"
    printf 'fake image tar\n' >"${output}"
    ;;
  *) exit 2 ;;
esac
SH
chmod +x "${cache_progress_bin}/docker"

run_cache_progress_case() {
  local label="$1"
  local save_cache="$2"
  local case_dir="${tmp_dir}/test11-${label}"
  local cache_dir="${case_dir}/cache"
  local state_dir="${case_dir}/state"
  local cache_tar="${cache_dir}/tooling.tar"
  local evidence="${case_dir}/evidence.json"
  mkdir -p "${cache_dir}" "${state_dir}"
  set +e
  (
    export PATH="${cache_progress_bin}:${fake_bin}:${PATH}"
    export FAKE_DOCKER_STATE_DIR="${state_dir}"
    export CLAB_FRR_TOOLING_IMAGE="fake-tooling:${label}"
    export CLAB_FRR_TOOLING_CACHE_KEY="audit-cache-${label}"
    export CLAB_FRR_TOOLING_CACHE_DIR="${cache_dir}"
    export CLAB_FRR_TOOLING_CACHE_TAR="${cache_tar}"
    export CLAB_FRR_TOOLING_CACHE_IMAGE_ID_FILE="${cache_tar}.image-id"
    export CLAB_FRR_TOOLING_CACHE_EVIDENCE_JSON="${evidence}"
    export CLAB_FRR_TOOLING_SAVE_CACHE="${save_cache}"
    export CLAB_FRR_TOOLING_ALLOW_EXISTING_IMAGE=0
    "${build_script}"
  ) >"${case_dir}/stdout" 2>"${case_dir}/stderr"
  local rc=$?
  set -e
  printf '%s\n' "${rc}" >"${case_dir}/rc"
}

run_cache_progress_case missing-save 0
if [[ "$(cat "${tmp_dir}/test11-missing-save/rc")" != "0" ]] \
  && grep -q 'diagnostic.clab-cache-save-missing-before-ready' "${tmp_dir}/test11-missing-save/stderr" \
  && ! grep -q 'no running fabric containers found\|missing or empty' "${tmp_dir}/test11-missing-save/stderr"; then
  echo "PASS test11: seeded negative — cache build/save progress is not reported as generic runtime absence"
else
  echo "FAIL test11: cache build/save progress gate did not reject missing save distinctly" >&2
  cat "${tmp_dir}/test11-missing-save/stderr" >&2
  failures=$((failures + 1))
fi

run_cache_progress_case corrected 1
if [[ "$(cat "${tmp_dir}/test11-corrected/rc")" == "0" ]] \
  && [[ -s "${tmp_dir}/test11-corrected/cache/tooling.tar" ]] \
  && python3 - "${tmp_dir}/test11-corrected/evidence.json" <<'PY'
import json
import sys
from pathlib import Path
payload = json.loads(Path(sys.argv[1]).read_text())
assert payload["imageBuilt"] is True
assert payload["cacheSaved"] is True
assert payload["finalImageId"] == "sha256:built"
PY
then
  echo "PASS test11 recovery: corrected build-and-save path passes with cache artifact"
else
  echo "FAIL test11 recovery: corrected cache build/save path did not pass" >&2
  cat "${tmp_dir}/test11-corrected/stderr" >&2
  failures=$((failures + 1))
fi

# Test 12: Real deploy-clab failure carries custom context and locked source.
if CLAB_RENDERER_ROOT="${repo_root}" \
  CLAB_FAILURE_CONTEXT=direct-host-clab-audit \
  CLAB_LOCKED_SOURCE_IDENTITY=locked-hat-source-audit \
  bash "${deploy_script}" --dry-run --work-dir "${tmp_dir}/test12-work" \
    "${tmp_dir}/nonexistent-bundle.json" "${tmp_dir}/inventory.json" \
    >/dev/null 2>"${tmp_dir}/test12.stderr"; then
  echo "FAIL test12: expected deploy failure but got success" >&2
  failures=$((failures + 1))
elif grep -Fq '[directHostContext=direct-host-clab-audit lockedSource=locked-hat-source-audit]' "${tmp_dir}/test12.stderr"; then
  echo "PASS test12: deploy-clab fail diagnostics preserve direct-host context and locked source identity"
else
  echo "FAIL test12: deploy-clab fail diagnostics omit context or locked source identity" >&2
  cat "${tmp_dir}/test12.stderr" >&2
  failures=$((failures + 1))
fi

# Test 13: Containerlab deploy ERRO remains fail-closed under bounded retry.
if grep -q 'CLAB_DEPLOY_MAX_WORKERS' "${deploy_script}" &&
   grep -q 'CLAB_DEPLOY_IDLE_TIMEOUT_SECONDS' "${deploy_script}" &&
   grep -q 'CLAB_CONTAINERLAB_API_TIMEOUT' "${deploy_script}" &&
   grep -q 'deploy_max_workers=' "${deploy_script}" &&
   grep -q 'containerlab_api_timeout=' "${deploy_script}" &&
   grep -q 'run_containerlab_deploy_once()' "${deploy_script}" &&
   grep -q 'stop_containerlab_deploy()' "${deploy_script}" &&
   grep -q -- '--timeout "${containerlab_api_timeout}"' "${deploy_script}" &&
   grep -q -- '--max-workers' "${deploy_script}" &&
   grep -q 'Containerlab deploy emitted ERRO; stopping attempt' "${deploy_script}" &&
   grep -q 'Containerlab deploy produced no output' "${deploy_script}" &&
   grep -q 'failed to Statfs "/proc/0/ns/net"' "${deploy_script}" &&
   grep -q 'failed deploy links.*file exists' "${deploy_script}" &&
   grep -q 'Containerlab deploy did not complete cleanly' "${deploy_script}" &&
   grep -q 'CLAB_DEPLOY_MAX_WORKERS' "${host_module}" &&
   grep -q 'CLAB_DEPLOY_IDLE_TIMEOUT_SECONDS' "${host_module}" &&
   grep -q 'CLAB_CONTAINERLAB_API_TIMEOUT' "${host_module}" &&
   grep -q 'deploy_max_workers=' "${host_module}" &&
   grep -q 'deploy_idle_timeout_seconds=' "${host_module}" &&
   grep -q 'containerlab_api_timeout=' "${host_module}" &&
   grep -q 'stop_containerlab_deploy()' "${host_module}" &&
   grep -q -- '--timeout "$containerlab_api_timeout"' "${host_module}" &&
   grep -q -- '--max-workers' "${host_module}" &&
   grep -q 'containerlab deploy produced no output' "${host_module}" &&
   grep -q 'containerlab deploy emitted ERRO lines; refusing readiness marker' "${host_module}"; then
  erro_bin="${tmp_dir}/bin-test13-erro"
  mkdir -p "${erro_bin}"
  cat >"${erro_bin}/containerlab" <<'SH'
#!/usr/bin/env bash
printf 'ERRO injected deploy failure\n'
exit 0
SH
  chmod +x "${erro_bin}/containerlab"
  set +e
  (
    export PATH="${erro_bin}:${fake_bin}:${PATH}"
    topology_file="${tmp_dir}/non-empty.clab.yml"
    run_containerlab_deploy_once "${tmp_dir}/test13-deploy.log"
  ) >"${tmp_dir}/test13.stdout" 2>"${tmp_dir}/test13.stderr"
  erro_rc=$?
  set -e
  if [[ "${erro_rc}" == "66" ]] \
    && grep -q 'Containerlab deploy emitted ERRO; stopping attempt' "${tmp_dir}/test13.stdout" \
    && grep -q 'ERRO injected deploy failure' "${tmp_dir}/test13.stdout"; then
    echo "PASS test13: bounded Containerlab deploy keeps netns pid 0 and ERRO failures fail-closed"
  else
    echo "FAIL test13: Containerlab ERRO output was not fail-closed (rc=${erro_rc})" >&2
    cat "${tmp_dir}/test13.stdout" "${tmp_dir}/test13.stderr" >&2
    failures=$((failures + 1))
  fi
else
  echo "FAIL test13: Containerlab deploy retry/ERRO diagnostics can be masked" >&2
  failures=$((failures + 1))
fi

# Evaluate the real host-module assertions for /etc/hosts prerequisites.
eval_host_module() {
  local expr_file="$1"
  local stdout_file="$2"
  local stderr_file="$3"
  set +e
  nix eval --no-write-lock-file --impure --raw --file "${expr_file}" \
    >"${stdout_file}" 2>"${stderr_file}"
  local rc=$?
  set -e
  return "${rc}"
}

make_hosts_expr() {
  local path="$1"
  local extra="$2"
  local output="${3:-drvPath}"
  local result_expr='evaluated.config.system.build.toplevel.drvPath'
  if [[ "${output}" == "mode" ]]; then
    result_expr='if evaluated.config.environment.etc.hosts.enable then evaluated.config.environment.etc.hosts.mode else "disabled"'
  fi
  cat >"${path}" <<NIX
let
  source = builtins.toPath "${repo_root}";
  flake = builtins.getFlake (toString source);
  evaluated = flake.inputs.nixpkgs.lib.nixosSystem {
    system = builtins.currentSystem;
    modules = [
      (source + "/host-module.nix")
      ({ pkgs, lib, ... }: {
        _module.args.clabDeploymentHost = "s-router-clab";
        _module.args.clabRendererInputJsonPath = builtins.toFile "canonical-bundle.json" "{}";
        _module.args.clabRendererInventoryJsonPath = builtins.toFile "inventory.json" "{}";
        _module.args.containerlabLinuxRendererSelf = source;
        _module.args.containerlabLinuxGenerateClabConfig = pkgs.writeShellScriptBin "generate-clab-config" "exit 0";
        _module.args.containerlabLinuxRendererInput = {};
        ${extra}
        system.stateVersion = "26.05";
      })
    ];
  };
in ${result_expr}
NIX
}

# Test 14 (seeded negative): missing /etc/hosts fails host evaluation with the
# dedicated prerequisite diagnostic; restoring the default succeeds.
make_hosts_expr "${tmp_dir}/hosts-missing.nix" 'environment.etc.hosts.enable = lib.mkOverride 0 false;'
if eval_host_module "${tmp_dir}/hosts-missing.nix" "${tmp_dir}/test14.stdout" "${tmp_dir}/test14.stderr"; then
  echo "FAIL test14: seeded negative — host without /etc/hosts evaluated successfully" >&2
  failures=$((failures + 1))
elif grep -q 'diagnostic.clab-host-prerequisite-missing' "${tmp_dir}/test14.stderr"; then
  make_hosts_expr "${tmp_dir}/hosts-positive.nix" 'environment.etc.hosts.enable = false;' mode
  if eval_host_module "${tmp_dir}/hosts-positive.nix" "${tmp_dir}/test14-positive.stdout" "${tmp_dir}/test14-positive.stderr" \
    && [[ "$(cat "${tmp_dir}/test14-positive.stdout")" == "0644" ]]; then
    echo "PASS test14: missing /etc/hosts rejected with prerequisite diagnostic; recovery evaluates"
  else
    echo "FAIL test14 recovery: restored /etc/hosts prerequisite did not evaluate as copied 0644" >&2
    cat "${tmp_dir}/test14-positive.stdout" "${tmp_dir}/test14-positive.stderr" >&2
    failures=$((failures + 1))
  fi
else
  echo "FAIL test14: missing /etc/hosts failed without the prerequisite diagnostic" >&2
  cat "${tmp_dir}/test14.stderr" >&2
  failures=$((failures + 1))
fi

# Test 15 (seeded negative): read-only/symlink /etc/hosts is not accepted as a
# usable prerequisite and fails with the distinct non-writable diagnostic.
make_hosts_expr "${tmp_dir}/hosts-readonly.nix" 'environment.etc.hosts.mode = lib.mkOverride 0 "symlink";'
if eval_host_module "${tmp_dir}/hosts-readonly.nix" "${tmp_dir}/test15.stdout" "${tmp_dir}/test15.stderr"; then
  echo "FAIL test15: seeded negative — read-only /etc/hosts evaluated successfully" >&2
  failures=$((failures + 1))
elif grep -q 'diagnostic.clab-host-prerequisite-not-writable' "${tmp_dir}/test15.stderr"; then
  echo "PASS test15: read-only /etc/hosts rejected with the non-writable diagnostic"
else
  echo "FAIL test15: read-only /etc/hosts failed without the non-writable diagnostic" >&2
  cat "${tmp_dir}/test15.stderr" >&2
  failures=$((failures + 1))
fi

# ===========================================================================
# Summary
# ===========================================================================
if (( failures > 0 )); then
  echo "FAIL FS-960-HDS-010-SDS-016-SMS-060: ${failures} test(s) failed" >&2
  exit 1
fi

echo "PASS FS-960-HDS-010-SDS-016-SMS-060: all failure diagnostic classification predicates covered"

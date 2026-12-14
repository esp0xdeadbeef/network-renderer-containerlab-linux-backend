#!/usr/bin/env bash
# GAMP-ID: FS-960-HDS-010-SDS-016-SMS-020
# GAMP-SCOPE: construction-only fake-Docker/static contract test; no real Docker
# daemon, image build, or nixos-shell VM is started
# Tests CLAB Docker/VM tooling readiness: pinned base image, FRR binaries,
# tooling package commands, build/save/verify ordering, and cache evidence
# JSON emission. Executes the production run-in-vm.sh readiness/deploy
# functions and build.sh cache builder against fake Docker/Containerlab
# binaries; Dockerfile package/digest declarations remain source-contract
# checks. This is not proof of a built image or live VM behavior.
#
# FS-780-HDS-010-SDS-010-SMS-020 Acceptance Predicates:
#  1. Docker wait/readiness in VM runner (run-in-vm.sh)
#  2. FRR tooling base image pinned by digest
#  3. FRR binaries present (staticd, bgpd, zebra)
#  4. Tooling packages present (tcpdump, ping, traceroute, curl, etc.)
#  5. Build/save/verify ordering: verify after build, before save
#  6. No Alpine packages (must use Debian PPP path)
#  7. Cache evidence JSON schema in build script
#  8. update-repo-cache-with-vm.sh contract checks
#  9. VM example harness fail-closes runtime validation failures
# 10. CLAB WAN runtime commands use valid nftables/NAT syntax
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
script="${repo_root}/run-in-vm.sh"
dockerfile="${repo_root}/docker-clab-frr-plus-tooling/Dockerfile"
build_script="${repo_root}/docker-clab-frr-plus-tooling/build.sh"
vm_examples_test="${repo_root}/tests/FS-780-HDS-010-SDS-010-SMS-010.sh"

failures=0

# ---------------------------------------------------------------------------
# Test 1: VM runner Docker readiness
# ---------------------------------------------------------------------------
if grep -q 'docker_wait_seconds=' "${script}" &&
   grep -q 'wait_for_docker()' "${script}" &&
   grep -q 'deploy_containerlab()' "${script}" &&
   grep -q 'run_containerlab_deploy_once()' "${script}" &&
   grep -q 'CLAB_DEPLOY_TIMEOUT_SECONDS' "${script}" &&
   grep -q 'CLAB_DEPLOY_IDLE_TIMEOUT_SECONDS' "${script}" &&
   grep -q 'CLAB_CONTAINERLAB_API_TIMEOUT' "${script}" &&
   grep -q 'CLAB_DEPLOY_MAX_WORKERS' "${script}" &&
   grep -q -- '--timeout "${containerlab_api_timeout}"' "${script}" &&
   grep -q -- '--max-workers "${deploy_max_workers}"' "${script}" &&
   grep -q 'stop_containerlab_deploy()' "${script}" &&
   grep -q 'Containerlab deploy emitted ERRO; stopping attempt' "${script}" &&
   grep -q 'Containerlab deploy produced no output' "${script}" &&
   grep -q 'CLAB_SYSTEMCTL_TIMEOUT_SECONDS' "${script}" &&
   grep -q 'CLAB_DOCKER_INFO_TIMEOUT_SECONDS' "${script}" &&
   grep -q 'failed to Statfs "/proc/0/ns/net"' "${script}" &&
   grep -q 'failed deploy links.*file exists' "${script}" &&
   grep -q 'systemctl start docker' "${script}" &&
   grep -q 'docker_cmd.* info' "${script}" &&
   grep -q 'docker did not become ready' "${script}" &&
   grep -q 'CLAB_DEPLOY_ATTEMPTS' "${repo_root}/tests/lib/vm-lifecycle.sh" &&
   grep -q 'CLAB_DEPLOY_IDLE_TIMEOUT_SECONDS' "${repo_root}/tests/lib/vm-lifecycle.sh" &&
   grep -q 'CLAB_CONTAINERLAB_API_TIMEOUT' "${repo_root}/tests/lib/vm-lifecycle.sh" &&
   grep -q 'CLAB_DEPLOY_MAX_WORKERS' "${repo_root}/tests/lib/vm-lifecycle.sh" &&
   grep -q 'CLAB_VM_VALIDATION_TIMEOUT_SECONDS' "${repo_root}/tests/lib/vm-lifecycle.sh" &&
   grep -q 'if ! ssh_vm_once "' "${repo_root}/tests/lib/vm-lifecycle.sh" &&
   grep -q 'if ! guard_vm_runtime_log "${validation_log}"; then' "${repo_root}/tests/lib/vm-lifecycle.sh" &&
   rg -q 'if ! run_in_vm_validation "\$\{validation_log\}"; then' \
     "${repo_root}/tests/lib/FS-780-HDS-010-SDS-010-SMS-010"; then
  echo "PASS test1: VM runner Docker readiness"
else
  echo "FAIL test1: VM runner Docker readiness" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 2: FRR tooling base image pinned by digest
# ---------------------------------------------------------------------------
if grep -q 'debian:bookworm-slim@sha256:' "${dockerfile}" &&
   grep -q 'debian:bookworm-slim@sha256:' "${build_script}"; then
  echo "PASS test2: FRR tooling base image pinned by digest"
else
  echo "FAIL test2: FRR tooling base image not pinned by digest" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 3: Build script tooling verification and cache evidence
# ---------------------------------------------------------------------------
if grep -q 'verify_tooling_image()' "${build_script}" &&
   grep -q 'docker run --rm --entrypoint /bin/sh "$IMAGE"' "${build_script}" &&
   grep -q 'docker load -i "${CACHE_TAR}"' "${build_script}" &&
   grep -q -- '--pull=false' "${build_script}" &&
   grep -q -- '--label "${LABEL_KEY}=${CACHE_KEY}"' "${build_script}" &&
   grep -q 'docker save "$IMAGE" -o "${CACHE_TAR}"' "${build_script}" &&
   grep -q 'CLAB_FRR_TOOLING_CACHE_EVIDENCE_JSON' "${build_script}"; then
  echo "PASS test3: build script tooling verification and cache pipeline"
else
  echo "FAIL test3: build script missing tooling verification or cache pipeline" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 4: Cache evidence JSON schema
# ---------------------------------------------------------------------------
if grep -q '"schema": "clab-frr-tooling-cache-evidence.v1",' "${build_script}" &&
   grep -q '"cachePresentAtStart": bool_env("CACHE_PRESENT_AT_START")' "${build_script}" &&
   grep -q '"cacheLoaded": bool_env("CACHE_LOADED")' "${build_script}" &&
   grep -q '"imageBuilt": bool_env("CACHE_BUILT")' "${build_script}"; then
  echo "PASS test4: cache evidence JSON schema emits all required fields"
else
  echo "FAIL test4: cache evidence JSON schema incomplete" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 5: Dockerfile tooling packages
# ---------------------------------------------------------------------------
if grep -q 'apt-get install -y --no-install-recommends' "${dockerfile}" &&
   grep -q 'rm -rf /var/lib/apt/lists/' "${dockerfile}" &&
   grep -q 'ripgrep' "${dockerfile}" &&
   grep -q 'nmap' "${dockerfile}"; then
  echo "PASS test5: Dockerfile has apt-get cleanup and tooling packages"
else
  echo "FAIL test5: Dockerfile missing tooling packages or apt cleanup" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 6: FRR binaries present in Dockerfile and build script
# ---------------------------------------------------------------------------
if grep -q 'test -x /usr/lib/frr/staticd' "${dockerfile}" &&
   grep -q 'test -x /usr/lib/frr/staticd' "${build_script}" &&
   grep -q 'test -x /usr/lib/frr/bgpd' "${dockerfile}" &&
   grep -q 'test -x /usr/lib/frr/bgpd' "${build_script}" &&
   grep -q 'test -x /usr/lib/frr/zebra' "${dockerfile}" &&
   grep -q 'test -x /usr/lib/frr/zebra' "${build_script}"; then
  echo "PASS test6: FRR binaries (staticd, bgpd, zebra) verified"
else
  echo "FAIL test6: FRR binary verification incomplete" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 7: Tooling package commands (22 tools)
# ---------------------------------------------------------------------------
tooling_ok=1
for command_name in tcpdump ping traceroute curl vim rg nmap nft less pppd pppoe pppoe-server pppoe-sniff dhcpcd udhcpc udhcpd vtysh python3 jq kea-dhcp4 kea-dhcp6 clab-protected-reservation-materializer; do
  if ! grep -q 'command -v "$cmd"' "${build_script}"; then
    echo "FAIL test7: build script must verify 'command -v' for package commands before cache export" >&2
    tooling_ok=0
    break
  fi
  if ! grep -q "${command_name}" "${dockerfile}" && ! grep -q "${command_name}" "${build_script}"; then
    echo "FAIL test7: FRR tooling package command ${command_name} must be present in Dockerfile or builder verification" >&2
    tooling_ok=0
    break
  fi
done
if (( tooling_ok == 1 )); then
  echo "PASS test7: all 22 tooling package commands verified"
else
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 8: Build/save/verify ordering (verify after build, before save)
# ---------------------------------------------------------------------------
build_line="$(grep -n 'docker build' "${build_script}" | head -n1 | cut -d: -f1)"
save_line="$(grep -n 'docker save "$IMAGE" -o "${CACHE_TAR}"' "${build_script}" | head -n1 | cut -d: -f1)"
verify_line="$(
  awk -v build="${build_line}" -v save="${save_line}" '
    NR > build && NR < save && /verify_tooling_image/ { print NR; exit }
  ' "${build_script}"
)"
if [[ -n "${build_line}" && -n "${verify_line}" && -n "${save_line}" &&
      "${build_line}" -lt "${verify_line}" && "${verify_line}" -lt "${save_line}" ]]; then
  echo "PASS test8: build → verify → save ordering correct"
else
  echo "FAIL test8: FRR tooling builder must verify package commands after build and before cache save" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 9 (seeded negative): No unpinned base images
# ---------------------------------------------------------------------------
if grep -qE 'frrouting/frr:latest|debian:latest|bookworm-slim($|")' "${dockerfile}" "${build_script}"; then
  echo "FAIL test9: FRR tooling base image must be pinned by digest, not latest or tag-only" >&2
  failures=$((failures + 1))
else
  echo "PASS test9: seeded negative — no unpinned/latest base images"
fi

# ---------------------------------------------------------------------------
# Test 10 (seeded negative): No Alpine packages
# ---------------------------------------------------------------------------
if grep -q 'apk add' "${dockerfile}" "${build_script}"; then
  echo "FAIL test10: FRR tooling image must not use the Alpine PPP package path" >&2
  failures=$((failures + 1))
else
  echo "PASS test10: seeded negative — no Alpine apk packages"
fi

# ---------------------------------------------------------------------------
# Test 11: update-repo-cache-with-vm.sh contract checks
# ---------------------------------------------------------------------------
cache_update="${repo_root}/docker-clab-frr-plus-tooling/update-repo-cache-with-vm.sh"
if [[ -f "${cache_update}" ]]; then
  checks_ok=1
  grep -q 'compile_example_cpm "${example}" "${cpm_json}"' "${cache_update}" || checks_ok=0
  grep -q './start-vm.sh "${cpm_json}"' "${cache_update}" || checks_ok=0
  grep -q 'CLAB_FRR_TOOLING_REPO_CACHE_DIR' "${cache_update}" || checks_ok=0
  grep -q 'renderer repository is under /nix/store' "${cache_update}" || checks_ok=0
  grep -q 'user-supplied cache/export directory' "${cache_update}" || checks_ok=0
  grep -q 'must not point into /nix/store' "${cache_update}" || checks_ok=0
  grep -q 'CLAB_FRR_TOOLING_CACHE_DIR="${cache_dir}"' "${cache_update}" || checks_ok=0
  grep -q 'test -s "${cache_tar}"' "${cache_update}" || checks_ok=0
  grep -q 'test -s "${cache_id}"' "${cache_update}" || checks_ok=0
  grep -q 'docker run --rm --entrypoint /bin/sh clab-frr-plus-tooling:latest' "${cache_update}" || checks_ok=0
  grep -q 'test -x /usr/lib/frr/staticd' "${cache_update}" || checks_ok=0
  grep -q 'shutdown -h now' "${cache_update}" || checks_ok=0
  if (( checks_ok == 1 )); then
    echo "PASS test11: update-repo-cache-with-vm.sh contract checks"
  else
    echo "FAIL test11: update-repo-cache-with-vm.sh contract incomplete" >&2
    failures=$((failures + 1))
  fi
else
  echo "SKIP test11: update-repo-cache-with-vm.sh not found"
fi

# ---------------------------------------------------------------------------
# Test 12: VM example runtime failures must fail-close
# ---------------------------------------------------------------------------
if [[ -x "${vm_examples_test}" ]] &&
   rg -q 'if ! run_in_vm_validation "\$\{validation_log\}"; then' \
     "${repo_root}/tests/lib/FS-780-HDS-010-SDS-010-SMS-010" &&
   grep -q 'if ! ssh_vm_once "' "${repo_root}/tests/lib/vm-runtime-targets.sh" &&
   rg -q 'extract_runtime_target_tenant_dataplane_checks' \
     "${repo_root}/tests/lib/FS-780-HDS-010-SDS-010-SMS-010" &&
   rg -q 'check_runtime_target_tenant_dataplane' \
     "${repo_root}/tests/lib/FS-780-HDS-010-SDS-010-SMS-010" &&
   grep -q 'ip route get 8.8.8.8 from ${source4} iif ${tenant_if}' "${repo_root}/tests/lib/vm-runtime-targets.sh" &&
   rg -q 'return 1' "${repo_root}/tests/lib/FS-780-HDS-010-SDS-010-SMS-010" &&
   grep -q 'FATAL VM-backed Containerlab validation emitted runtime errors' "${repo_root}/tests/lib/vm-runtime-log-guard.sh" &&
   grep -q 'NETWORK_REPO_RUNTIME_TEST_OK' "${repo_root}/tests/lib/run-sms-cases.sh" &&
   rg -q '^# GAMP-EXECUTION: live$' \
     "${repo_root}/tests/lib/FS-780-HDS-010-SDS-010-SMS-010" &&
   grep -q 'exec bash.*tests/test.sh' "${repo_root}/run-all-tests.sh"; then
  echo "PASS test12: VM example runtime validation fail-closes"
else
  echo "FAIL test12: VM example runtime validation can be masked" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 13: CLAB WAN command rendering avoids invalid runtime syntax
# ---------------------------------------------------------------------------
if ! grep -q 'str(ipv4.get("clientAddress"))' "${repo_root}/clabgen/s88/CM/linux_wan_dynamic.py" &&
   grep -q 'meta l4proto icmpv6 accept' "${repo_root}/clabgen/s88/CM/firewall_wan.py" &&
   ! grep -q 'ipv6-icmp' "${repo_root}/clabgen/s88/CM/firewall_wan.py" &&
   ! grep -q 'ipv6-icmp' "${repo_root}/fabric.clab.example.yml" &&
   ! grep -q 'ipv6-icmp' "${repo_root}/run-in-vm.example-output.txt"; then
  echo "PASS test13: CLAB WAN command rendering uses valid NAT and nftables syntax"
else
  echo "FAIL test13: CLAB WAN command rendering still allows invalid runtime syntax" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Test 14: run-in-vm diagnostics avoid false main-table internet probes
# ---------------------------------------------------------------------------
if grep -q 'skipped: no main-table default route' "${repo_root}/run-in-vm.sh" &&
   grep -q 'if docker exec "$c" sh -c '\''ip route show default | grep -q "^default "'\''; then' "${repo_root}/run-in-vm.sh" &&
   grep -q 'docker exec "$c" ip route get 8.8.8.8 || true' "${repo_root}/run-in-vm.sh" &&
   grep -q 'docker exec "$c" traceroute -I -n -w 1 -q 1 -m 8 8.8.8.8 || true' "${repo_root}/run-in-vm.sh"; then
  echo "PASS test14: run-in-vm diagnostics skip nodes without main default routes"
else
  echo "FAIL test14: run-in-vm still emits false main-table internet probes" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Behavioral construction checks with a fake Docker/Containerlab substrate:
# execute the production run-in-vm.sh readiness/deploy functions and the real
# build.sh cache builder. No real Docker daemon, image build, or VM is started.
# ---------------------------------------------------------------------------
exec_tmp="$(mktemp -d)"
trap 'rm -rf "${exec_tmp}"' EXIT
vm_funcs="${exec_tmp}/run-in-vm-functions.sh"
{
  awk '$0 == "wait_for_docker() {" { f = 1 } f { print } f && $0 == "}" { exit }' "${script}"
  awk '$0 == "stop_containerlab_deploy() {" { f = 1 } f { print } f && $0 == "}" { exit }' "${script}"
  awk '$0 == "run_containerlab_deploy_once() {" { f = 1 } f { print } f && $0 == "}" { exit }' "${script}"
  awk '$0 == "deploy_containerlab() {" { f = 1 } f { print } f && $0 == "}" { exit }' "${script}"
} >"${vm_funcs}"
bash -n "${vm_funcs}"

vm_bin="${exec_tmp}/vm-bin"
mkdir -p "${vm_bin}"
cat >"${vm_bin}/timeout" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--foreground" ]]; then shift; fi
if (($# > 0)); then shift; fi
exec "$@"
SH
cat >"${vm_bin}/systemctl" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cat >"${vm_bin}/docker" <<'SH'
#!/usr/bin/env bash
if [[ "${FAKE_VM_DOCKER_MODE:-ok}" == "permission" ]]; then
  echo "Got permission denied while trying to connect to the Docker daemon socket" >&2
  exit 1
fi
exit 0
SH
cat >"${vm_bin}/containerlab" <<'SH'
#!/usr/bin/env bash
printf 'ERRO injected deploy failure\n'
exit 0
SH
chmod +x "${vm_bin}/timeout" "${vm_bin}/systemctl" "${vm_bin}/docker" "${vm_bin}/containerlab"

if (
  export PATH="${vm_bin}:${PATH}"
  source "${vm_funcs}"
  docker_wait_seconds=1
  docker_info_timeout_seconds=1
  systemctl_timeout_seconds=1
  CLAB_TEST_EUID=0
  wait_for_docker
) >/dev/null 2>"${exec_tmp}/wait-ok.err"; then
  echo "PASS test15: run-in-vm wait_for_docker accepts a ready daemon"
else
  echo "FAIL test15: run-in-vm wait_for_docker rejected a ready daemon" >&2
  cat "${exec_tmp}/wait-ok.err" >&2
  failures=$((failures + 1))
fi

if (
  export PATH="${vm_bin}:${PATH}"
  source "${vm_funcs}"
  docker_wait_seconds=1
  docker_info_timeout_seconds=1
  systemctl_timeout_seconds=1
  CLAB_TEST_EUID=0
  export FAKE_VM_DOCKER_MODE=permission
  wait_for_docker
) >/dev/null 2>"${exec_tmp}/wait-deny.err"; then
  echo "FAIL test15: run-in-vm wait_for_docker accepted permission denial" >&2
  failures=$((failures + 1))
elif grep -q 'docker permission denied' "${exec_tmp}/wait-deny.err"; then
  echo "PASS test15: run-in-vm wait_for_docker distinguishes permission denial"
else
  echo "FAIL test15: run-in-vm wait_for_docker failed without permission diagnostic" >&2
  cat "${exec_tmp}/wait-deny.err" >&2
  failures=$((failures + 1))
fi

set +e
(
  export PATH="${vm_bin}:${PATH}"
  source "${vm_funcs}"
  topo_file="${exec_tmp}/fabric.clab.yml"
  printf 'name: fabric\n' >"${topo_file}"
  deploy_timeout_seconds=10
  deploy_idle_timeout_seconds=1
  deploy_attempts=1
  deploy_retry_delay_seconds=0
  deploy_max_workers=1
  containerlab_api_timeout=1s
  deploy_containerlab
) >"${exec_tmp}/deploy-erro.out" 2>"${exec_tmp}/deploy-erro.err"
deploy_erro_rc=$?
set -e
if [[ "${deploy_erro_rc}" != "0" ]] \
  && grep -q 'Containerlab deploy emitted ERRO; stopping attempt' "${exec_tmp}/deploy-erro.err"; then
  echo "PASS test15: run-in-vm deploy_containerlab fails closed on Containerlab ERRO"
else
  echo "FAIL test15: run-in-vm deploy_containerlab accepted ERRO output (rc=${deploy_erro_rc})" >&2
  cat "${exec_tmp}/deploy-erro.out" "${exec_tmp}/deploy-erro.err" >&2
  failures=$((failures + 1))
fi

build_bin="${exec_tmp}/build-bin"
mkdir -p "${build_bin}"
cat >"${build_bin}/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
state_dir="${FAKE_DOCKER_STATE_DIR:?}"
call_log="${FAKE_DOCKER_CALL_LOG:?}"
image_id_file="${state_dir}/image-id"
case "${1:-}" in
  image)
    [[ "${2:-}" == "inspect" ]] || exit 2
    format=""
    if [[ "${3:-}" == "--format" ]]; then format="${4:-}"; fi
    [[ -f "${image_id_file}" ]] || exit 1
    if [[ "${format}" == *".Config.Labels"* ]]; then
      printf '%s\n' "${CLAB_FRR_TOOLING_CACHE_KEY}"
    else
      cat "${image_id_file}"
    fi
    ;;
  build)
    printf 'build\n' >>"${call_log}"
    printf 'sha256:built-readiness\n' >"${image_id_file}"
    ;;
  run)
    printf 'verify\n' >>"${call_log}"
    shift
    script_arg=""
    while (($# > 0)); do
      script_arg="$1"
      shift
    done
    [[ "${script_arg}" == *"command -v"* ]] || { echo "missing tool verification script" >&2; exit 1; }
    grep -Fq 'test -x /usr/lib/frr/staticd' <<<"${script_arg}" || exit 1
    ;;
  save)
    printf 'save\n' >>"${call_log}"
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
chmod +x "${build_bin}/docker"

build_case="${exec_tmp}/build-case"
mkdir -p "${build_case}/cache" "${build_case}/state"
build_tar="${build_case}/cache/tooling.tar"
build_evidence="${build_case}/evidence.json"
build_calls="${build_case}/calls.log"
: >"${build_calls}"
if (
  export PATH="${build_bin}:${PATH}"
  export FAKE_DOCKER_STATE_DIR="${build_case}/state"
  export FAKE_DOCKER_CALL_LOG="${build_calls}"
  export CLAB_FRR_TOOLING_IMAGE="fake-readiness-tooling:latest"
  export CLAB_FRR_TOOLING_CACHE_KEY="readiness-cache-key"
  export CLAB_FRR_TOOLING_CACHE_DIR="${build_case}/cache"
  export CLAB_FRR_TOOLING_CACHE_TAR="${build_tar}"
  export CLAB_FRR_TOOLING_CACHE_IMAGE_ID_FILE="${build_tar}.image-id"
  export CLAB_FRR_TOOLING_CACHE_EVIDENCE_JSON="${build_evidence}"
  export CLAB_FRR_TOOLING_SAVE_CACHE=1
  export CLAB_FRR_TOOLING_ALLOW_EXISTING_IMAGE=0
  "${build_script}"
) >"${exec_tmp}/build.out" 2>"${exec_tmp}/build.err" \
  && [[ -s "${build_tar}" ]] \
  && [[ "$(tr '\n' ' ' <"${build_calls}")" == "build verify save " ]] \
  && python3 - "${build_evidence}" <<'PY'
import json
import sys
from pathlib import Path
payload = json.loads(Path(sys.argv[1]).read_text())
assert payload["schema"] == "clab-frr-tooling-cache-evidence.v1"
assert payload["cachePresentAtStart"] is False
assert payload["imageBuilt"] is True
assert payload["cacheSaved"] is True
assert payload["finalImageId"] == "sha256:built-readiness"
PY
then
  echo "PASS test15: build.sh builds, verifies, then saves cache with matching evidence"
else
  echo "FAIL test15: build.sh did not execute build -> verify -> save with cache evidence" >&2
  cat "${exec_tmp}/build.out" "${exec_tmp}/build.err" >&2
  cat "${build_calls}" >&2 || true
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
if (( failures > 0 )); then
  echo "FAIL FS-960-HDS-010-SDS-016-SMS-020: ${failures} test(s) failed" >&2
  exit 1
fi

echo "PASS FS-960-HDS-010-SDS-016-SMS-020: Docker/VM readiness acceptance predicates covered"

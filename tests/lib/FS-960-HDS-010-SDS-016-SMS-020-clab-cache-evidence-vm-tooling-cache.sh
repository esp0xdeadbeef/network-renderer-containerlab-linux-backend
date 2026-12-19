#!/usr/bin/env bash
# GAMP-SCOPE: library helper for host/VM tooling cache staging; not a test entrypoint
set -euo pipefail

ensure_host_tooling_image_cache() {
  local current_id=""
  local cached_id=""

  mkdir -p "${host_cache_root}"

  if ! docker version >/dev/null 2>&1; then
    log "host Docker daemon unavailable; skipping host-side ${tooling_image} cache export"
    host_tooling_cache_available=0
    return 0
  fi

  while ! mkdir "${host_image_cache_lock}" 2>/dev/null; do
    sleep 1
  done

  trap 'rmdir "${host_image_cache_lock}" >/dev/null 2>&1 || true' RETURN

  if ! docker image inspect "${tooling_image}" >/dev/null 2>&1; then
    log "building ${tooling_image} on host"
    ( cd "${repo_root}" && ./docker-clab-frr-plus-tooling/build.sh )
  fi

  current_id="$(docker image inspect --format '{{.Id}}' "${tooling_image}")"
  if [[ -f "${host_image_cache_id}" ]]; then
    cached_id="$(<"${host_image_cache_id}")"
  fi

  if [[ ! -f "${host_image_cache_tar}" || "${cached_id}" != "${current_id}" ]]; then
    log "exporting ${tooling_image} to host cache"
    docker save -o "${host_image_cache_tar}.tmp" "${tooling_image}"
    mv "${host_image_cache_tar}.tmp" "${host_image_cache_tar}"
    printf '%s\n' "${current_id}" > "${host_image_cache_id}"
  fi
}

stage_tooling_cache_into_vm() {
  local host_id
  local vm_id=""

  ensure_host_tooling_image_cache
  if [[ "${host_tooling_cache_available}" -ne 1 ]]; then
    return 0
  fi
  host_id="$(<"${host_image_cache_id}")"

  vm_id="$(ssh_vm_once "test -f '${vm_image_cache_id}' && cat '${vm_image_cache_id}'" 2>/dev/null || true)"
  if [[ "${vm_id}" == "${host_id}" ]]; then
    return 0
  fi

  log "staging ${tooling_image} cache into the VM"
  scp_vm_file "${host_image_cache_tar}" "${vm_image_cache_tar}"
  scp_vm_file "${host_image_cache_id}" "${vm_image_cache_id}"
}

tooling_cache_self_test() {
  local tmp
  tmp="$(mktemp -d)"
  mkdir -p "${tmp}/bin" "${tmp}/cache"
  cat >"${tmp}/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  version) exit 0 ;;
  image)
    if [[ " $* " == *" --format "** ]]; then
      printf 'sha256:selftest\n'
    fi
    exit 0
    ;;
  save)
    shift
    out=""
    while (($# > 0)); do
      case "$1" in
        -o) out="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    [[ -n "${out}" ]] || exit 2
    mkdir -p "$(dirname "${out}")"
    printf 'fake image tar\n' >"${out}"
    ;;
  *) exit 2 ;;
esac
DOCKER
  chmod +x "${tmp}/bin/docker"
  (
    export PATH="${tmp}/bin:${PATH}"
    repo_root="${tmp}"
    host_cache_root="${tmp}/cache"
    host_image_cache_tar="${tmp}/cache/tooling.tar"
    host_image_cache_id="${tmp}/cache/tooling.image-id"
    host_image_cache_lock="${tmp}/cache/lock"
    tooling_image="fake-tooling:selftest"
    host_tooling_cache_available=1
    log() { :; }
    ensure_host_tooling_image_cache
    [[ -s "${host_image_cache_tar}" ]] || { echo "FAIL tooling-cache helper wrote no tar" >&2; exit 1; }
    [[ "$(cat "${host_image_cache_id}")" == "sha256:selftest" ]] || { echo "FAIL tooling-cache helper wrote wrong image id" >&2; exit 1; }
    scp_log="${tmp}/scp.log"
    vm_image_cache_tar="${tmp}/vm-cache/tooling.tar"
    vm_image_cache_id="${tmp}/vm-cache/tooling.image-id"
    : > "${scp_log}"
    fake_vm_id=""
    ssh_vm_once() { printf '%s\n' "${fake_vm_id}"; }
    scp_vm_file() { printf '%s\n' "$1" >> "${scp_log}"; }
    stage_tooling_cache_into_vm
    grep -Fq "${host_image_cache_tar}" "${scp_log}" || { echo "FAIL tooling-cache helper did not stage the cache tar" >&2; exit 1; }
    grep -Fq "${host_image_cache_id}" "${scp_log}" || { echo "FAIL tooling-cache helper did not stage the cache image id" >&2; exit 1; }
    : > "${scp_log}"
    fake_vm_id="sha256:selftest"
    stage_tooling_cache_into_vm
    [[ ! -s "${scp_log}" ]] || { echo "FAIL tooling-cache helper restaged an already-current VM cache" >&2; exit 1; }
  )
  local rc=$?
  rm -rf "${tmp}"
  return "${rc}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  tooling_cache_self_test
  echo "PASS tooling-cache helper"
fi

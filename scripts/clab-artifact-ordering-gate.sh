#!/usr/bin/env bash
# GAMP-ID: FS-960-HDS-010-SDS-016-SMS-040
# GAMP-SCOPE: production marker/artifact ordering gate; construction-only logic
#
# Parent HAT readiness consumes render-live output only after the service marker
# reports complete-success and network-artifacts reports ready.  The gate is a
# function so the production consumer and the focused construction test run the
# same implementation instead of a test-local mirror.
check_marker_artifact_ordering() {
  local marker_json="$1"
  local artifacts_json="$2"
  local action="$3"  # "consume-fabric", "start-containers", or "inspect-containerlab"

  local phase result service_name artifacts_state

  phase="$(jq -r '.phase // ""' <<<"${marker_json}")"
  result="$(jq -r '.result // ""' <<<"${marker_json}")"
  service_name="$(jq -r '.serviceName // ""' <<<"${marker_json}")"
  artifacts_state="$(jq -r '.["network-artifacts"] // ""' <<<"${artifacts_json}")"

  # Gate 1: render-live marker must be from the correct service
  if [[ "${service_name}" != "s-router-clab-render-live" ]]; then
    echo "diagnostic.render-live-signal-missing: expected marker from s-router-clab-render-live, got ${service_name:-none}" >&2
    return 1
  fi

  # Gate 2: marker must be complete-success before fabric.clab.yml consumption
  if [[ "${action}" == "consume-fabric" ]]; then
    if [[ "${phase}" != "complete" || "${result}" != "success" ]]; then
      echo "diagnostic.render-live-signal-missing: cannot consume fabric.clab.yml before render-live complete-success (phase=${phase:-none}, result=${result:-none})" >&2
      return 2
    fi
  fi

  # Gate 3: network-artifacts must be ready before Docker container startup
  if [[ "${action}" == "start-containers" ]]; then
    if [[ "${phase}" != "complete" || "${result}" != "success" ]]; then
      echo "diagnostic.render-live-signal-missing: cannot start containers before render-live complete-success (phase=${phase:-none}, result=${result:-none})" >&2
      return 2
    fi
    if [[ "${artifacts_state}" != "ready" ]]; then
      echo "diagnostic.premature-container-start: cannot start Docker containers before network-artifacts readiness (state=${artifacts_state:-none})" >&2
      return 3
    fi
  fi

  # Gate 4: containerlab state inspection must wait for marker and artifacts.
  if [[ "${action}" == "inspect-containerlab" ]]; then
    if [[ "${phase}" != "complete" || "${result}" != "success" || "${artifacts_state}" != "ready" ]]; then
      echo "diagnostic.artifact-ordering-violation: cannot inspect Docker/containerlab state before render-live complete-success and network-artifacts readiness (phase=${phase:-none}, result=${result:-none}, artifacts=${artifacts_state:-none})" >&2
      return 4
    fi
  fi

  return 0
}

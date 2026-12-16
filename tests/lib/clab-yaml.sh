#!/usr/bin/env bash
# GAMP-SCOPE: library helper sourced by CLAB topology tests; not a test entrypoint
# The implementation and direct self-test live in the trace-named helper.
set -euo pipefail
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_here}/FS-310-HDS-030-SDS-010-SMS-112-render-clab-example-clab-yaml.sh"
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  clab_yaml_self_test
  echo "PASS clab-yaml helper"
fi

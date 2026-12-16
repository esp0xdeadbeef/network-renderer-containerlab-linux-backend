#!/usr/bin/env bash
# GAMP-SCOPE: library helper that compiles and renders a CLAB example; not a test entrypoint
# The implementation and its direct self-test live in the trace-named helper so
# there is one authoritative copy; this path is the stable import used by tests.
set -euo pipefail
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_here}/FS-310-HDS-030-SDS-010-SMS-112-render-clab-example.sh"
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  render_clab_example_self_test
  echo "PASS render-clab-example helper"
fi

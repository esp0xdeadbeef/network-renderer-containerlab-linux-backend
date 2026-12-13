#!/usr/bin/env bash
# GAMP-ID: FS-960-HDS-010-SDS-016-SMS-090
# GAMP-SCOPE: software-module-test (construction-only CLI alias)
#
# Keep one executable case. The former source-grep copy could pass without
# evaluating the service closure; this alias runs the real closure assertion.
set -euo pipefail
repo_root="${SMS_TEST_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
exec bash "${repo_root}/tests/lib/FS-960-HDS-010-SDS-016-SMS-090/test-fs960-hds010-sds016-sms090-clab-generator-runtime-closure.sh" "$@"

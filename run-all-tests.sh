#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
mapfile -t tests < <(find tests -maxdepth 1 -type f \( -name 'test-*.sh' -o -name 'test_*.sh' -o -name 'test_*.py' \) | sort)
if (( ${#tests[@]} == 0 )); then
  echo "FAIL: no tests discovered" >&2
  exit 1
fi
for test in "${tests[@]}"; do
  echo "=== $test ==="
  case "$test" in
    *.py) python3 "$test" ;;
    *.sh) bash "$test" ;;
  esac
done
echo "PASS: ${#tests[@]} test file(s)"

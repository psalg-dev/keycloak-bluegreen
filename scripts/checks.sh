#!/usr/bin/env bash
# Run the offline checks (shellcheck + the four bash test scripts) inside the checks image
# (Dockerfile.checks), so they run without installing shellcheck/bats on the host. Mirrors
# .github/workflows/checks.yml. Run from anywhere: bash scripts/checks.sh
set -euo pipefail
cd "$(dirname "$0")/.."

img=${CHECKS_IMAGE:-kcbg-checks}
docker build -q -f Dockerfile.checks -t "$img" . >/dev/null

# Git Bash/MSYS mangles -v /foo:/bar; on Windows pass a Windows-style host path and disable conversion.
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*)
    host_path="$(cygpath -m "$(pwd)")"
    export MSYS_NO_PATHCONV=1
    ;;
  *) host_path="$(pwd)" ;;
esac

exec docker run --rm -v "$host_path:/repo" -w /repo "$img" bash -c '
set -euo pipefail
shellcheck -x scripts/*.sh scripts/lib/kc.sh oracle/check-db.sh oracle/bootstrap.sh scripts/security/*.sh
bash scripts/test-lib.sh
bash scripts/test-demo.sh
bash scripts/test-gate.sh
bash scripts/test-report.sh
echo "checks: all passed"
'

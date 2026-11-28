#!/usr/bin/env bash
# verify-color.sh <color> [compat]: the Verify-idle phase — the pre-flip checks on the idle color, before it takes
# traffic (docs/prod-pipeline.md). check-cluster (isolation) always runs; `compat` adds the shared-DB safety pre-flight
# (patch path only, on a throwaway pod). check-config runs inside config.sh after every stage. kcwarden and the live
# probes stay nightly jobs: they audit the public/active color, not the idle one.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib/kc.sh
TAG="verification"
color=${1:?color}
scripts/verify/check-cluster.sh "$color"
[[ ${2:-} != compat ]] || scripts/verify/compat-check.sh "$(state activeColor)" "$color"
log "OK verify kc-$color"

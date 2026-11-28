#!/usr/bin/env bash
# compat-check.sh <active-color> <target-color>: the shared-DB safety pre-flight (patch path). `kc.sh
# update-compatibility metadata` runs on a THROWAWAY pod with the ACTIVE color's image + env (records what the shared
# DB currently has), then `check` runs on a throwaway pod with the TARGET color's image + env (compares its config
# against it). Never inside a live pod: the command re-augmented the build into the writable dir and the next restart
# booted it (wl:slice5-6); a throwaway pod's filesystem is discarded, so it is safe there. Exits 0 when shared-DB-safe.
# NOTE: the demo dropped this pre-flight, so the exact subcommand spelling and that `metadata` persists to the DB (not a
# pod-local file) have not been run live — verify once.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib/kc.sh
TAG="verification"
active=${1:?active-color} target=${2:?target-color}

# run_check <color> <subcommand>: one throwaway pod, one kc.sh invocation, the color's own image, env and envFrom
# (DB URL/creds, schema, proxy headers) copied from its StatefulSet, so the check connects exactly as the color does.
run_check() {
  local color=$1 sub=$2 p="compat-$RANDOM" phase
  kubectl -n "$NS" get sts "kc-$color-keycloak" -o json \
    | jq --arg p "$p" --arg sub "$sub" --arg ns "$NS" '{apiVersion:"v1",kind:"Pod",
        metadata:{name:$p,namespace:$ns},
        spec:{restartPolicy:"Never",
          containers:[{name:"compat",image:(.spec.template.spec.containers[0].image),
            command:["/opt/bitnami/keycloak/bin/kc.sh"],args:["update-compatibility",$sub],
            env:(.spec.template.spec.containers[0].env // []),
            envFrom:(.spec.template.spec.containers[0].envFrom // [])}]}}' \
    | kubectl -n "$NS" apply -f - >/dev/null
  # Wait for completion OR failure: a Failed pod never satisfies a Succeeded condition, so poll the phase.
  for _ in $(seq 60); do
    phase=$(kubectl -n "$NS" get pod "$p" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    [[ $phase == Succeeded || $phase == Failed ]] && break
    sleep 5
  done
  if [[ $phase != Succeeded ]]; then
    kubectl -n "$NS" logs "$p" --tail=40 >&2 || true
    kubectl -n "$NS" delete pod "$p" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    die "update-compatibility $sub on kc-$color failed (phase ${phase:-none})"
  fi
  kubectl -n "$NS" delete pod "$p" --ignore-not-found --wait=false >/dev/null 2>&1 || true
}

run_check "$active" metadata # the OLD color records the DB's current metadata
run_check "$target" check    # the NEW color compares its config against it
log "OK compat-check $active -> $target: shared-DB-safe"

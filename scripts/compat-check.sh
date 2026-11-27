#!/usr/bin/env bash
# compat-check.sh <color>: the shared-DB safety pre-flight (patch path). `kc.sh update-compatibility metadata` then
# `check` run in a THROWAWAY pod with <color>'s own image and DB env — never inside a live pod, where the command
# re-augmented the build into the writable dir and the next restart booted it (wl:slice5-6). A throwaway pod's
# filesystem is discarded, so the same command is safe there. Exits 0 when the change is shared-DB-safe, else fails.
# NOTE: the demo dropped this pre-flight, so the exact subcommand/flag spelling has not been run live — verify once.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib/kc.sh
TAG="verification"
color=${1:?color}

# run_check <subcommand>: one throwaway pod, one kc.sh invocation, the color's exact env (DB URL/creds, schema, proxy
# headers) copied from its StatefulSet — the check must connect exactly as the color does.
run_check() {
  local sub=$1 p="compat-$RANDOM"
  kubectl -n "$NS" get sts "kc-$color-keycloak" -o json \
    | jq --arg p "$p" --arg sub "$sub" '{apiVersion:"v1",kind:"Pod",
        metadata:{name:$p,namespace:"'$NS'"},
        spec:{restartPolicy:"Never",
          containers:[{name:"compat",image:(.spec.template.spec.containers[0].image),
            command:["/opt/bitnami/keycloak/bin/kc.sh"],args:["update-compatibility",$sub],
            env:(.spec.template.spec.containers[0].env // [])}]}}' \
    | kubectl -n "$NS" apply -f - >/dev/null
  if kubectl -n "$NS" wait "pod/$p" --for=jsonpath='{.status.phase}'=Succeeded --timeout=300s >/dev/null; then
    kubectl -n "$NS" delete pod "$p" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  else
    kubectl -n "$NS" logs "$p" --tail=40 >&2 || true
    kubectl -n "$NS" delete pod "$p" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    die "update-compatibility $sub on kc-$color failed"
  fi
}

run_check metadata # record the target image's config metadata into the shared DB
run_check check    # compare it against the DB; non-zero = the change is not shared-DB-safe
log "OK compat-check kc-$color: shared-DB-safe"

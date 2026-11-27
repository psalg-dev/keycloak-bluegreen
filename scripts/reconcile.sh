#!/usr/bin/env bash
# reconcile.sh [--heal]: drift detection + self-heal — the reconciliation loop Jenkins provides because there is no
# GitOps platform (docs/prod-pipeline.md). Compares the recorded state (kc-state, kc-engine, the profile) against the
# live cluster. Default reports drift and exits 1 on any; --heal also repairs the one unambiguously safe item (restore
# kc-active's selector to the declared active color). Everything else — a frozen kc-gate, a substituted cluster, an
# unhealthy color, an incomplete kc-state — is alert-only, because auto-repairing it could flip traffic under load.
# Runs from the scheduled kc-reconcile job (jenkins/jobs.groovy). Exit 0 = nothing needs a human.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib/kc.sh
TAG="reconcile"
heal=0; [[ ${1:-} != --heal ]] || heal=1
alerts=0
alert() { alerts=$((alerts + 1)); log "DRIFT: $*"; }
healed() { log "HEALED: $*"; }

# Declared state. Incomplete or missing = cannot reconcile (never guess the active color).
active=$(state activeColor 2>/dev/null || true) db=$(state activeDb 2>/dev/null || true) ver=$(state version 2>/dev/null || true)

# Engine + profile: a mismatch means the wrong cluster was substituted. Alert only, never heal.
eng=$(kubectl -n "$NS" get configmap kc-engine -o 'jsonpath={.data.engine}' 2>/dev/null || true)
[[ -z $eng || $eng == "$DB_ENGINE" ]] || alert "cluster engine '$eng' != DB_ENGINE '$DB_ENGINE'"
prof=$(kubectl get node "$CLUSTER-control-plane" -o json 2>/dev/null | jq -r '.metadata.labels["kc-bluegreen/profile"] // "default"' 2>/dev/null || true)
[[ -z $prof || $prof == "$PROFILE" ]] || alert "cluster profile '$prof' != PROFILE '$PROFILE'"

if [[ -n $active && -n $db && -n $ver ]]; then
  # kc-active must route to the declared active color. Safe to heal: kc-state is the declared truth. (The switch
  # patches kc-active and kc-state together in one synchronous call, so a mid-switch false positive is seconds-wide.)
  live=$(kubectl -n "$NS" get svc kc-active -o jsonpath='{.spec.selector.app\.kubernetes\.io/instance}' 2>/dev/null || true)
  if [[ -n $live && $live != "kc-$active" ]]; then
    if ((heal)); then set_active "$active" "$db" "$ver"; healed "kc-active restored to kc-$active"; else alert "kc-active selector '$live' != declared 'kc-$active'"; fi
  fi
  # Active color health: alert only (healing it is a deploy, not a reconcile).
  ready=$(kubectl -n "$NS" get sts "kc-$active-keycloak" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo 0)
  [[ ${ready:-0} -ge $KC_REPLICAS ]] || alert "kc-$active has ${ready:-0}/$KC_REPLICAS ready pods"
else
  alert "kc-state incomplete (color='$active' db='$db' version='$ver'): restore it by hand"
fi

# A frozen kc-gate outside a switch: alert only — an active switch's freeze is indistinguishable from a stuck one here.
frozen 2>/dev/null && alert "kc-gate is frozen outside a switch"

((alerts == 0)) && { log "reconcile: clean"; exit 0; }
log "reconcile: $alerts item(s) need a human"
exit 1

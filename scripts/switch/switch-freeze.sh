#!/usr/bin/env bash
# switch-freeze.sh <target_version>: the prod minor/major path — a strict write-freeze cutover, no lossy overlap.
# Green gets its own DB copy taken while ALL writes are stopped (freeze_all), so nothing is lost and nothing needs
# replaying: the safe blue/green-with-freeze a maintenance window allows (docs/prod-pipeline.md). Login, token, admin
# and the account console all 503 during the window (maintenance page: k8s/edge/kc-maint.yaml). Every step writes an
# event to out/events.jsonl for the report.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib/kc.sh
TAG="deployment"
target=${1:?target_version}
active=$(state activeColor) src=$(state activeDb) from=$(state version)
idle=$([[ $active == blue ]] && echo green || echo blue)
new=$(db_next "$src")
check_profile

# 1. Green's DB (Postgres replica / Oracle empty schema) and the target image, before the freeze: the long part, and
#    blue loses nothing while it runs.
db_copy_prepare "$src" "$new"
build_image "$target" 1

# 2. Stop ALL writes, then cut the copy. The copy point is trivially consistent: no write can commit past it.
# Traps before freeze_all: a failure INSIDE freeze_all must not leave the paths 503. EXIT covers normal + error exits;
# INT/TERM cover a cancelled build (bash runs the EXIT trap only when a signal handler exits).
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'unfreeze_all || true' EXIT
freeze_all
event window_start
db_copy_cut "$src" "$new"

# 3. Green migrates its copy, gets config, and is verified — still under the freeze, so this costs no extra downtime.
before=$(db_changesets "$new")
deploy_color "$idle" "$target" "$new" 1
after=$(db_changesets "$new")
event migration db="$new" from="$from" to="$target" changesets_before="$before" changesets_after="$after"
event deployed color="$idle" version="$target"
scripts/verify/verify-color.sh "$idle" # isolation; config.sh runs check-config below
scripts/config/config.sh online "$idle"
[[ ${RUN_MAINTENANCE:-false} =~ ^(true|1)$ ]] && scripts/config/config.sh maintenance "$idle"

# 4. Flip (login/token move to green; admin/account stay frozen on kc-gate), then reopen everything.
event switch from="$active" to="$idle"
set_active "$idle" "$new" "$target"
event flipped to="$idle"
unfreeze
trap - EXIT
event window_end

# 5. Keep the old color for the rollback hold, or drain it (its DB stays as a last-resort copy).
if [[ ${KEEP_OLD:-false} == true ]]; then
  log "switched $active -> $idle ($src -> $new); kc-$active on $src kept running for rollback"; exit 0
fi
drain_color "$active"
log "switched $active -> $idle ($from -> $target, $src -> $new), changesets $before -> $after"

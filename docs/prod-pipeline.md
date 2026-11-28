# Production deployment pipeline (design)

Status: **ALIGNED with the user on 2026-11-27.** This is the target shape of a production deployment pipeline for the
blue/green Keycloak mechanism. It is a forward design, not yet built. It covers only the *pipeline*; the platform,
database, supply-chain and security gaps in `docs/production-readiness.md` still apply and are not repeated here.

The demo (`README.md`, `PLAN.md`) is a measurement harness on one KinD cluster. This document is the answer to "what
would we actually run in an enterprise, given Jenkins-only and the two upgrade paths." The demo's scripts survive as
the transition engine; what changes is the platform around them and, for minor/major, the mechanism itself.

## Decisions at a glance

| Decision | Choice |
|---|---|
| Orchestration ownership | **Jenkins-only.** No GitOps platform. Drift detection + self-healing are built as a scheduled Jenkins job (`kc-reconcile`). |
| Prod scope | **Both paths.** `patch` for ad-hoc, zero-downtime upgrades; `minor`/`major` for maintenance windows. |
| Minor/major mechanism | **Strict write-freeze** in the window (503 on login/token during migration). The demo's lossy-overlap + replay is **not** carried into prod. |
| Verification | **Canary + SLO watch + low-rate synthetic probe.** No k6 load against the real legacy IdP. |
| Flip decision | **Auto for patch** (after the staging gate passed for the same artifact); **manual approval for minor/major**. |
| Self-healing posture | **Heal the safe subset, alert on anything that could flip traffic.** |

## The two paths

```
PATCH (ad-hoc, zero downtime) — auto
  Build/sign → Deploy idle on the shared DB → Verify idle (check-cluster, smoke, check-config, kcwarden, compat-check, probes)
  → [auto] Flip → wait_routed → canary 1%→10%→100% → SLO watch N min (auto flip-back on burn-rate breach)
  → drain (edge log 0 5xx for the drain window) → report/archive/notify

MINOR/MAJOR (maintenance window) — manual approval
  Build/sign → Deploy idle on its own DB copy → Verify idle (check-cluster, smoke, check-config, kcwarden, probes)
  → [manual] Freeze login/token + admin/account (503) → copy (no LSN/SCN catch-up: writes are stopped)
  → migrate → Flip → unfreeze → SLO watch → drain → report/archive/notify
```

**The SLO difference, stated out loud:** `patch` keeps the demo's claim — zero login/token downtime, gated by the
same rules (no 5xx, issuer stable, in-flight logins survive, pre-switch refresh tokens refresh after, logged-out stays
logged out). `minor`/`major` becomes a **bounded login outage during the maintenance window**, not a zero-downtime
cutover. The demo's "zero-downtime minor/major" headline applies to the *demo mechanism* only; nobody should quote
those numbers for the prod minor/major path. This is a deliberate, safer trade: in a maintenance window the whole
lossy-overlap + replay + resurrection-window subtlety (`PLAN.md` "Known limits") is dropped.

### Patch path

Maps nearly 1:1 onto `scripts/switch/switch-shared.sh`: deploy the idle color on the shared DB (`deploy_color`), apply
online config through the idle color, flip `kc-active` (`set_active` → `wait_routed`, `scripts/lib/kc.sh:142-174`),
drain, scale the old color down. New in prod: the canary weighting and SLO watch in front of the same flip, and a
registry-pushed, digest-pinned, signed image instead of `build_image` + `kind load`.

The demo's graceful pod-kill stress step (`switch-shared.sh:35-47`) is a measurement exercise; keep it in staging,
drop it from the prod path.

### Minor/major path (strict freeze)

This is the "strict write-freeze variant" the repo designed but never built (`PLAN.md:30`). It replaces
`scripts/switch/switch-lossy.sh`'s lossy overlap and `scripts/switch/replay.sh` entirely:

1. Deploy the idle color on its own DB copy, verify it (before the freeze; nothing is lost while this runs).
2. **Freeze login/token + admin/account** — the existing freeze mechanism (`freeze()` in `scripts/lib/kc.sh:256-266`,
   `k8s/edge/kc-gate.yaml` → `k8s/edge/kc-maint.yaml`) already returns 503 + `Retry-After` via a Service selector
   flip; extend the frozen paths from "admin + account" to also cover `/realms/<r>/protocol/openid-connect/*` and the
   account login actions.
3. **Copy** the DB while writes are stopped: Postgres clone/snapshot (Aurora fast clone, or RDS snapshot/restore — no
   replica catch-up needed, since there is no write traffic); Oracle Data Pump (no `FLASHBACK_SCN` requirement, again
   because writes are frozen). No `db_copy_cut` LSN/SCN catch-up loop, no `promoted` proof — the copy is trivially
   consistent.
4. Green migrates its copy (the Liquibase migration, `deploy_color`'s first start).
5. **Flip** (`set_active` → `wait_routed`), **unfreeze**, SLO watch, drain, report.

Nothing is lost, nothing is replayed, and there is no resurrection window — the mechanism is the boring, safe
blue/green-with-freeze that a maintenance window allows.

## Verification

### Pre-flip (the "Verify idle" phase)

Between "deploy idle" and the flip, a **Verify idle** phase runs the checks that decide whether the new color is safe
to cut over. These are currently scattered across the nightly Jenkins jobs (`kc-kcwarden`, `kc-security` in
`jenkins/jobs.groovy:32-68`) and the switch scripts; in prod they become explicit phases, and the nightly jobs stay
for drift outside a switch.

| Check | What it proves | Where it runs | Blocks |
|---|---|---|---|
| `check-cluster` | color isolation, zone spread, JGroups view | idle color | flip |
| `smoke` | issuer, X-Forwarded-Host spoof, config-cli token | idle color | flip |
| `check-config` | no field config-cli silently dropped (already run by `config.sh:65`) | idle color, post-config | flip |
| `kcwarden` | realm config audit | idle color, post-config | flip |
| **compat check** | the change is shared-DB-safe (`kc.sh update-compatibility metadata` + `check`) | **throwaway pod** with the target image | flip (patch only) |
| live probes | issuer/tls/netpol/redirect/bruteforce/dcr/tokens | idle color | flip |
| trivy + SBOM | image CVE scan + SBOM | build, before push | image promotion |

**The compat check has a history that changes how it must run.** The demo dropped the `update-compatibility`
pre-flight (`scripts/switch/switch-shared.sh:13-17`): running it inside a live pod re-augmented that pod's build
(wl:slice5-6 INCIDENT), so the guard degraded to a same-major.minor string comparison. As a prod phase it returns in
its safe form: run on a **disposable pod** built from the target image, never against a live color. It proves the
shared-DB path is actually shared-DB-safe, not just that the versions happen to share a major.minor. It is
patch-path-only; the minor/major path has no shared-DB safety question (each color owns its DB), and its equivalent
proof is the recorded migration changelog count.

**Honesty note on the probes:** several `kc-security` probes are currently thin (nuclei passes on zero matches, trivy
warns-and-exits-0 on a missing image, netpol has a positive control only on `kc-active` — see the 2026-11-10 repo
review). `kcwarden`, the compat check, `check-config` and trivy are the trustworthy ones; the rest need hardening
before they earn a place as a *blocking* gate rather than a report-only row.

### Post-flip (canary, SLO, probe)

- **Canary:** weighted routing blue→green in steps, each held for an SLO observation window.
- **SLO watch:** login success, refresh success, and error-rate burn on the *new* color vs the old; **auto flip-back on
  breach** (patch path only).
- **Low-rate probe:** a resident or Jenkins-driven probe with dedicated test users in a dedicated client —
  login/refresh/logout/logout-probe — so the "logged out stays logged out" signal survives in prod without touching
  real users or the real IdP.
- **Staging is where the full gate runs** (the demo's k6 + test apps + `gate.sh`), at prod-like rate on prod-like
  infra, for every artifact. The patch auto-flip is gated on *that* staging run having passed for the same digest.

## Maintenance page

During any freeze — the patch path's `RUN_MAINTENANCE`, the minor/major strict-freeze window, and any full outage —
browsers should see a human-readable maintenance page, not a bare 503. It is served by the existing `kc-maint` backend
(`k8s/edge/kc-maint.yaml`), so it rides the same `kc-gate` selector flip as the freeze and is edge-agnostic
(ingress-nginx today, Gateway API later). The flip logic (`freeze()`/`unfreeze()`/`gate_select`,
`scripts/lib/kc.sh:256-271`) is unchanged; only what `kc-maint` serves changes.

- **Status stays 503, never 200.** A 200 HTML page would break the freeze check `gate_wait 503`
  (`scripts/lib/kc.sh:243-254`), make API/token clients treat an outage as success, and look healthy to load
  balancers. Serve the page as the body of a 503 via nginx `error_page 503 /maintenance.html`, not as a normal page.
- **Content-negotiated.** Browsers (`Accept: text/html`) get the page; token/authorize/API clients get a clean
  structured 503 (JSON) with the same status and `Retry-After`. nginx `map $http_accept` selects the branch. This
  matters once the strict-freeze window covers `/token`/`/auth`: a machine client must get a plain 503, not HTML.
- **`Retry-After` kept** (`add_header ... always`), ideally reflecting the expected window end, not the demo's fixed 5 s.
- **Branded and versioned**, with a short "Keycloak is under planned maintenance, expected back by <time>" message.

Concrete change: `kc-maint` mounts the page from a ConfigMap (`maintenance.html`) and its nginx config serves it via
`error_page`; no change to the freeze flip, the ingress paths, or the gate.

## State drift + self-healing: `kc-reconcile`

The repo already records state and is idempotent; the missing piece is a loop that runs the checks on a timer and
repairs a defined subset. `kc-state` (`activeColor`/`activeDb`/`version`/`previous*`, `scripts/lib/kc.sh:152-154`),
`kc-engine` and the profile node-label are the declared state (`check_profile`, `scripts/lib/kc.sh:42-48`).

```
cron (hourly, or on a repo/registry webhook) → kc-reconcile
  1. platform audit   idempotent up.sh-style check: namespaces, certs, engine, DB present
  2. drift detect     check_profile + check-cluster + check-config against kc-state + committed manifests
  3. classify         safe-to-heal | alert-only
  4. heal-safe        re-apply the idempotent script (missing Secret, scaled-down-but-declared color, diverged selector)
  5. alert-risky      page a human
  6. report           drift/repair delta as the audit artifact
```

**Safe to heal (auto):** a missing/recreated Secret; a declared color scaled to 0; a `kc-gate`/`kc-active` selector
that diverged from the recorded active color (restore the *declared* state); a stale NetworkPolicy; a CNPG cluster
removed and recreated under its recorded name.

**Alert-only (never auto-repair):** `kc-state` itself edited or deleted (don't guess which color is active); two
colors both claiming to be active; an `kc-engine`/profile mismatch (a substituted cluster); an unsettled rollout.
Auto-repairing any of these could flip traffic under load.

## Reuse map (demo repo → prod pipeline)

**Survives near-verbatim:**

- `scripts/lib/kc.sh`: `deploy_color`, `set_active`, `wait_routed`, `freeze`/`unfreeze` (extended), `check_profile`,
  `event`, `save_logs`, `log`/`die`.
- `scripts/verify/check-cluster.sh`, `scripts/verify/check-config.sh` — the isolation and dropped-field gates.
- `scripts/switch/switch-shared.sh` — the patch transition.
- `scripts/gate/gate.sh` + `scripts/gate/*.jq` — the rules become the SLO/probe assertions; `scripts/report/report.sh` +
  `docs/failure-modes.md` become the audit artifact.
- `config/{bootstrap,online,maintenance}` (config-cli stages) and `providers/` (the Keycloak SPI JAR) — the actual
  realm config and custom code are engine-agnostic and carry over.

**Dropped for prod (kept in the demo tree):**

- `scripts/switch/switch-lossy.sh`, `scripts/switch/replay.sh`, `scripts/switch/purge-sessions.sh`, the lossy half of `scripts/switch/rollback.sh`.
- `ReplayEventListener` (`providers/.../ReplayEventListener.java`) — demo-only; the replay source is gone. Keep it as
  an audit-trail listener if desired, but nothing reads it in prod.
- k6 (`load/`), the fake legacy IdP (`legacy-idp/`), and the load-driving test apps — **staging only**. Never run
  synthetic brokered-login load against the real IdP in prod.

**New in prod:**

- Registry push **by digest** + signing (cosign) + SBOM; admission policy (Kyverno `verifyImages`).
- Canary weighting — a Gateway API weighted `backendRefs` on the edge. This is an edge feature, unaffected by the
  "Jenkins-only" constraint: Jenkins drives the weight, the edge enforces it.
- SLO watch (Prometheus burn-rate) with **auto flip-back on breach** for the patch path only.
- The low-rate synthetic probe, the `kc-reconcile` job, approval gates, and notifications.
- Org Jenkins with Kubernetes agents and a scoped ServiceAccount — replacing the compose Jenkins that runs as root
  with `docker.sock` (`compose.yaml:36,44`).

## Open questions (not blocking the design)

- SLO thresholds and the observation-window length (calibrate from real traffic, not the demo's fixed 90 s soak).
- Where the probe runs (resident Deployment vs. per-build Jenkins job).
- Retention/forensic policy for the old DB after a switch — the old color's DB should be kept read-only for the hold
  period.
- Whether `kc-reconcile` should self-heal a drifted *inactive* color (safe) but only alert on the *active* one, or the
  other way around in some cases — to be settled against the org's change-control rules.

## Implementation status (2026-11-28)

Built in this repo, matching the design above:

| Design element | Code |
|---|---|
| Maintenance page (503 + content negotiation) | `k8s/edge/kc-maint.yaml` (`kc-maint-page` ConfigMap + nginx `error_page`) |
| Strict freeze (all paths 503) | `freeze_all`/`unfreeze_all` + `wait_backend` in `scripts/lib/kc.sh` |
| Strict-freeze minor/major switch | `scripts/switch/switch-freeze.sh` |
| Compat check (throwaway pod) | `scripts/verify/compat-check.sh`, called from `scripts/switch/switch-shared.sh` |
| Drift detection + self-heal | `scripts/reconcile.sh` + `jenkins/reconcile.Jenkinsfile` + the `kc-reconcile` job (`jenkins/jobs.groovy`) |

Not built (org infra, documented-only): registry push-by-digest/signing/SBOM, Gateway API canary, Prometheus SLO watch
+ auto-flip-back, org Jenkins with k8s agents. kcwarden-as-a-pre-flip-phase also needs `scripts/security/kcwarden.sh` to
target the idle color (it audits the active color via the public URL today); it stays a nightly job for now.

The demo harness (`scripts/demo.sh`, the `kc-bluegreen` job) keeps the lossy-overlap showcase for minor/major; the
strict-freeze path is the prod mechanism, invoked directly (`scripts/switch/switch-freeze.sh <version>` after reset/install),
with verification via canary/SLO/probe rather than the demo gate.

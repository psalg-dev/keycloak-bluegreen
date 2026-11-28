// Production deployment pipeline (docs/prod-pipeline.md). Orchestration only: the transition engine is
// scripts/switch/switch-shared.sh (patch) and scripts/switch/switch-freeze.sh (minor/major); every stage below is a shell call
// into scripts/ or a Jenkins control step. Params MODE, TARGET_VERSION, PROVIDER_VERSION come from jenkins/jobs.groovy
// as env vars (no parameters {} block here, it would override them).
//
// Org-infra steps this demo cluster cannot run — registry push-by-digest + cosign + SBOM, Gateway API canary weighting,
// Prometheus SLO watch + auto flip-back, notification — are explicit STUBs (skip with a loud WARN). An org deployment
// fills them in per docs/prod-pipeline.md "New in prod"; the surrounding stages already map 1:1 onto the real scripts.
pipeline {
  agent any
  options {
    timestamps()
    timeout(time: 60, unit: 'MINUTES')
    disableConcurrentBuilds()
  }
  stages {
    stage('Prepare') {
      steps {
        sh '''#!/usr/bin/env bash
set -euo pipefail
. scripts/lib/kc.sh
kube_connect
check_profile
'''
      }
    }
    stage('Build & sign') {
      steps {
        script {
          // Build the image the cut-over stage will use, so the build is its own phase (and the future sign/push home).
          // switch-freeze.sh hardcodes provider 1 for minor/major; switch-shared.sh takes PROVIDER_VERSION for patch.
          // build_image is idempotent, so the switch script's own build is a cache hit, not a rebuild.
          def prov = (env.MODE == 'patch') ? (env.PROVIDER_VERSION ?: '1') : '1'
          sh """#!/usr/bin/env bash
set -euo pipefail
. scripts/lib/kc.sh
build_image "\$TARGET_VERSION" "$prov"
"""
        }
        sh '''#!/usr/bin/env bash
# STUB (docs/prod-pipeline.md "New in prod"): registry push by digest + cosign + SBOM + admission policy (Kyverno).
echo "WARN: image signing/SBOM/registry push not implemented (needs an org registry + signing key)" >&2
'''
      }
    }
    stage('Approve (minor/major)') {
      when { expression { env.MODE != 'patch' } }
      steps {
        input message: "Maintenance window: cut over to ${env.TARGET_VERSION} via strict write-freeze (MODE=${env.MODE})?",
              ok: 'Proceed'
      }
    }
    stage('Cut over') {
      steps {
        script {
          if (env.MODE == 'patch') {
            sh 'scripts/switch/switch-shared.sh "$TARGET_VERSION" "${PROVIDER_VERSION:-1}"'
          } else {
            sh 'scripts/switch/switch-freeze.sh "$TARGET_VERSION"'
          }
        }
      }
    }
    stage('Canary ramp (stub)') {
      steps {
        sh '''#!/usr/bin/env bash
# STUB (docs/prod-pipeline.md "New in prod"): Gateway API weighted backendRefs 1% -> 10% -> 100%, held for an SLO
# observation window each step. The demo edge is ingress-nginx and switch-*.sh flips kc-active atomically, so there is
# no weighted ramp to drive.
echo "WARN: canary ramp not implemented (needs Gateway API weighted routing)" >&2
'''
      }
    }
    stage('SLO watch (stub)') {
      steps {
        sh '''#!/usr/bin/env bash
# STUB (docs/prod-pipeline.md): Prometheus burn-rate watch on the NEW color with auto flip-back on breach (patch only).
# No Prometheus in the demo cluster, so there is nothing to watch.
echo "WARN: SLO watch / auto flip-back not implemented (needs Prometheus burn-rate alerts)" >&2
'''
      }
    }
  }
  post {
    always {
      script {
        // The prod deploy runs no k6 load (staging-only), so the k6 report (scripts/report/report.sh) does not apply. Archive
        // the deploy's real evidence instead: switch events, Keycloak logs, and the edge's switch timeline + 5xx list.
        sh '''#!/usr/bin/env bash
set -euo pipefail
mkdir -p out/deploy
[[ -f out/events.jsonl ]] && cp out/events.jsonl out/deploy/ || true
cp out/kc-*.log out/deploy/ 2>/dev/null || true
scripts/report/edge-log.sh --summary > out/deploy/edge.txt 2>/dev/null || true
'''
        // STUB: notify (Slack/PagerDuty) on failure and on a completed flip.
        sh 'echo "STUB: notification not implemented (needs an org notifier)" >&2'
      }
      archiveArtifacts artifacts: 'out/deploy/**', allowEmptyArchive: true
    }
  }
}

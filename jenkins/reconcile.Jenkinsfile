// Scheduled reconciliation: drift detection + self-heal (scripts/reconcile.sh), the GitOps loop Jenkins provides
// because there is no Argo. Hourly; a non-zero exit (drift that needs a human) fails the build so it pages.
pipeline {
  agent any
  options { timestamps(); disableConcurrentBuilds() }
  stages {
    stage('Connect') {
      steps {
        sh '''#!/usr/bin/env bash
set -euo pipefail
. scripts/lib/kc.sh
kube_connect
'''
      }
    }
    stage('Reconcile') {
      steps {
        sh '''#!/usr/bin/env bash
set -euo pipefail
scripts/reconcile.sh --heal
'''
      }
    }
  }
}

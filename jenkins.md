# Jenkins pipelines (authoring guide)

How Jenkins is wired into this repo, and how to write or extend a pipeline here. Covers the demo harness
(`kc-bluegreen`) plus the nightly/repair jobs. The *forward* production-pipeline design is a separate document:
`docs/prod-pipeline.md`.

## Layout

| Path | Role |
|---|---|
| `jenkins/casc.yaml` | JCasC: admin user, 2 executors, pipeline-graph view, and the seed that loads `jobs.groovy`. UI changes are lost on restart. |
| `jenkins/jobs.groovy` | Job DSL: the job *definitions* — name, params, schedule, SCM, which Jenkinsfile to run. |
| `Jenkinsfile` | The `kc-bluegreen` declarative pipeline (orchestration only). |
| `jenkins/kcwarden.Jenkinsfile`, `jenkins/security.Jenkinsfile`, `jenkins/reconcile.Jenkinsfile` | The other three jobs' pipelines. |
| `scripts/**` | All actual logic. The pipeline never contains business logic. |

## The one rule

**The Jenkinsfile is orchestration only; every bit of logic lives in `scripts/`.** Each stage is a shell call,
so the stage view shows where a run is and where it failed (`Jenkinsfile:1`).

Two consequences that are easy to get wrong:

- **No `parameters {}` block in the Jenkinsfile.** Params are declared in `jenkins/jobs.groovy` and arrive as
  env vars (`$CASE`, `$RUN_MAINTENANCE`, `$DB_ENGINE`, `$PROFILE`). A `parameters {}` block would *override* the
  job-defined params, so the file deliberately omits it (`Jenkinsfile:2`).
- **Job params are env vars, not `params.`** inside the pipeline.

## The authoring model

Jenkins pipelines have three layers, and only the first two are the pipeline itself:

1. **Groovy = the shape.** Stages, `parallel`, `if`, `try/catch`, `post`. You cannot write this in bash, Node,
   or Python — the pipeline DSL is Groovy, full stop.
2. **`sh`/`bat` = the glue.** The only way to run work on the agent. `sh` runs in the agent workspace; pipeline
   Groovy runs on the controller, so file operations must happen in `sh`.
3. **`scripts/<lang>` = the logic.** Whatever the glue invokes. This repo keeps that layer bash; a repo doing
   heavy JSON shaping or running on mixed Windows/Linux agents might use Node or Python here instead — but those
   are *external scripts launched from `sh`*, never a replacement for the Groovy pipeline.

## Defining a job (`jenkins/jobs.groovy`)

Every job is a `pipelineJob { ... }` block with three parts: params, optional schedule, and a `cpsScm`
definition pointing at a Jenkinsfile in this checkout.

```groovy
pipelineJob('my-job') {
  description('What it runs.')
  parameters {
    stringParam('SOMETHING', '', 'Description')   // or choiceParam / booleanParam
  }
  properties {
    pipelineTriggers { triggers { cron { spec('H 2 * * *') } } }   // omit for manual-only jobs
  }
  definition {
    cpsScm {
      scm {
        git {
          remote { url('file:///repo') }
          branch("*/${repoBranch}")
        }
      }
      scriptPath('jenkins/my-job.Jenkinsfile')
    }
  }
}
```

`repoBranch` is computed at seed time from `/repo/.git/HEAD` (the branch the checkout has checked out), so a
feature-branch clone builds that branch, not `main` (`jobs.groovy:4`). `KC_BRANCH` (env of the Jenkins
container) overrides it. After `git switch` on the host: `docker compose restart jenkins` to re-seed.

## Pipeline structure conventions

- **Options** on every pipeline: `timestamps()`, a `timeout`, and `disableConcurrentBuilds()` (the cluster is a
  single shared resource) — see `Jenkinsfile:14`.
- **One stage per phase**, each a single `sh` call into `scripts/`. The `kc-bluegreen` pipeline wraps this in a
  `phase(p)` helper (`Jenkinsfile:4`).
- **`parallel` for the long-running load** — `Load` and `Cutover` are sibling stages synchronized by sentinel
  files (`out/.warm-done`, `out/.cutover-done`), not by pipeline wait steps (`Jenkinsfile:42`).
- **`post { always }` does cleanup and reporting**, so it also runs when a stage failed:
  - kill k6 if a failure left it running (`Jenkinsfile:88`),
  - build the report with `returnStatus: true` and mark the build `UNSTABLE` on a report failure rather than
    hiding the gate result (`Jenkinsfile:101`),
  - `archiveArtifacts 'out/**'`.
- **Shell steps are fail-fast** with `#!/usr/bin/env bash` + `set -euo pipefail` at the top of each step.

## Adding a job

1. Write the logic in `scripts/` (bash here), testable outside Jenkins.
2. Write the Jenkinsfile: `agent any`, options, one stage per phase, `post { always }` for report/archive.
3. Add a `pipelineJob { ... }` block to `jenkins/jobs.groovy` (params + `cpsScm`).
4. `docker compose restart jenkins` to re-seed; the job then builds the branch `/repo` has checked out.

## References

- [Jenkins Pipeline Best Practices](https://www.jenkins.io/doc/book/pipeline/pipeline-best-practices/) — the
  "Groovy as glue, work in `sh` steps" guidance that this repo follows to the letter.
- [CloudBees Pipeline Best Practices](https://docs.cloudbees.com/docs/cloudbees-ci/2.568.1.37445/pipelines/pipeline-best-practices) —
  the same pattern stated as *"`sh 'bunch of work'` or `bat 'bunch of work'`"*.
- [Use of Python in Pipeline to get away from groovy and bash (community.jenkins.io)](https://community.jenkins.io/t/use-of-python-in-pipeline-to-get-away-from-groovy-and-bash/10841) —
  the maintainer answer on why there is no native Node/Python pipeline, only `sh 'python ...'`.

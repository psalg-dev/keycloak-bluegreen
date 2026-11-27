#!/usr/bin/env bats
# Unit tests for the pure, cluster-independent helpers in scripts/lib/kc.sh:
# image_tag, build_opts, cli_tag, kc_selector, event. No cluster, no kubectl/docker.
# Run: bats /repo/scripts/test/helpers.bats  (or `bats scripts/test/*.bats` from the repo root).

setup() {
  cd "$BATS_TEST_TMPDIR"
  LIB="$(cd "$BATS_TEST_DIRNAME/../lib" && pwd)/kc.sh"
  # kc.sh installs an ERR trap + errtrace on source; neutralize them so bats assertions report cleanly.
  . "$LIB"
  trap - ERR 2>/dev/null || true
  set +o errtrace 2>/dev/null || true
}

@test "image_tag: appends provider (p1 default, pN explicit)" {
  [[ $(image_tag 26.8.1) == "26.8.1-p1" ]]
  [[ $(image_tag 25.0.6 2) == "25.0.6-p2" ]]
}

@test "build_opts: 25 vs 26 flags (postgres)" {
  run build_opts 25
  [[ $status -eq 0 ]]
  [[ $output == *"--db=postgres"* ]]
  [[ $output == *"--features=persistent-user-sessions"* ]]
  [[ $output != *"--cache=ispn"* ]]

  run build_opts 26
  [[ $status -eq 0 ]]
  [[ $output == *"--db=postgres"* ]]
  [[ $output == *"--cache=ispn"* ]]
  [[ $output == *"--cache-stack=jdbc-ping"* ]]
  [[ $output == *"--features=stateless"* ]]
}

@test "build_opts: unknown major fails" {
  run build_opts 99
  [[ $status -ne 0 ]]
}

@test "cli_tag: maps major to config-cli image" {
  [[ $(cli_tag 25.8.0) == "6.5.1-25" ]]
  [[ $(cli_tag 26.5.5) == "6.5.1-26.5.5" ]]
}

@test "cli_tag: unknown major fails" {
  run cli_tag 24.0.0
  [[ $status -ne 0 ]]
}

@test "kc_selector: renders the JSON selector for a color" {
  [[ $(kc_selector blue) == '{"app.kubernetes.io/name":"keycloak","app.kubernetes.io/instance":"kc-blue"}' ]]
  [[ $(kc_selector green) == '{"app.kubernetes.io/name":"keycloak","app.kubernetes.io/instance":"kc-green"}' ]]
}

@test "event: one JSON line per call, right fields and shape" {
  event switch from=blue to=green
  event copy_point scn=2290580
  run jq -s -e '
    length == 2
    and (.[0] | keys) == ["event","from","t","to"]
    and .[0].event == "switch" and .[0].from == "blue" and .[0].to == "green"
    and (.[1] | keys) == ["event","scn","t"]
    and .[1].event == "copy_point" and .[1].scn == "2290580"
    and (.[0].t | type) == "string"
    and (.[0].t | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}"))' out/events.jsonl
  [[ $status -eq 0 ]] || { cat out/events.jsonl >&2; false; }
}

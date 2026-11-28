#!/usr/bin/env bats
# Unit tests for PROFILE and DB_ENGINE selection (scripts/lib/kc.sh + the engine files
# scripts/lib/db-postgres.sh and oracle/db.sh). Each test sources kc.sh in a clean subshell with the
# chosen PROFILE/DB_ENGINE, mirroring scripts/test/test-lib.sh. No cluster, no kubectl/docker.

setup() {
  cd "$BATS_TEST_TMPDIR"
  LIB="$(cd "$BATS_TEST_DIRNAME/../lib" && pwd)/kc.sh"
}

# source_kc <profile> <engine> <expr>: source kc.sh with those settings in a fresh subshell, then eval <expr>.
source_kc() {
  bash -c 'PROFILE=$1; DB_ENGINE=$2; . "$3"; eval "$4"' _ "$1" "$2" "$LIB" "$3"
}

@test "default profile: 3 replicas, 3 pg instances, kind/cluster.yaml" {
  run source_kc "" postgres 'echo "$KC_REPLICAS $PG_INSTANCES $KIND_CONFIG $LOGIN_RATE_DEFAULT"'
  [[ $status -eq 0 ]]
  [[ $output == "3 3 kind/cluster.yaml 2" ]]
}

@test "laptop profile: 2 replicas, 2 pg instances, kind/cluster-laptop.yaml" {
  run source_kc laptop postgres 'echo "$KC_REPLICAS $PG_INSTANCES $KIND_CONFIG $LOGIN_RATE_DEFAULT"'
  [[ $status -eq 0 ]]
  [[ $output == "2 2 kind/cluster-laptop.yaml 2" ]]
}

@test "unknown PROFILE fails at source" {
  run source_kc bogus postgres 'echo ok'
  [[ $status -ne 0 ]]
}

@test "postgres engine: db_first/db_next naming and --db=postgres" {
  run source_kc "" postgres 'echo "$(db_first) $(db_next pg-1)"; build_opts 26'
  [[ $status -eq 0 ]]
  [[ ${lines[0]} == "pg-1 pg-2" ]]
  [[ ${lines[1]} == *"--db=postgres"* ]]
}

@test "oracle engine: kc1/kc2 naming, -ora suffix, schema upper-case, SID/memory defaults" {
  run source_kc "" oracle 'echo "$(db_first) $(db_next kc1) $(image_tag 26.8.1) $(db_schema kc12) $ORACLE_SID $ORACLE_MEMORY"'
  [[ $status -eq 0 ]]
  [[ $output == "kc1 kc2 26.8.1-p1-ora KC12 ORCLCDB 6Gi" ]]
}

@test "oracle-free: ORACLE_SID=FREE, ORACLE_MEMORY=4Gi (empty env must not win)" {
  run env ORACLE_IMAGE=gvenzl/oracle-free:23.26.3-slim ORACLE_SID= ORACLE_MEMORY= \
    bash -c 'PROFILE=; DB_ENGINE=oracle; . "$1"; echo "$ORACLE_SID $ORACLE_MEMORY"' _ "$LIB"
  [[ $status -eq 0 ]]
  [[ $output == "FREE 4Gi" ]]
}

@test "oracle build_opts uses --db=oracle" {
  run source_kc "" oracle 'build_opts 25'
  [[ $status -eq 0 ]]
  [[ $output == *"--db=oracle"* ]]
}

@test "db_schema rejects injection (kc1;drop)" {
  run source_kc "" oracle 'db_schema "kc1;drop"'
  [[ $status -ne 0 ]]
}

@test "unknown DB_ENGINE fails at source" {
  run source_kc "" bogus 'echo ok'
  [[ $status -ne 0 ]]
}

@test "oracle laptop preflight: warns on 19.3, silent on gvenzl Free" {
  run source_kc laptop oracle 'db_preflight'
  [[ $status -eq 0 ]]
  [[ -n $output ]]

  run env ORACLE_IMAGE=gvenzl/oracle-free:23.26.3-slim \
    bash -c 'PROFILE=laptop; DB_ENGINE=oracle; . "$1"; db_preflight' _ "$LIB"
  [[ $status -eq 0 ]]
  [[ -z $output ]]
}

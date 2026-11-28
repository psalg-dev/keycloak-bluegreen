#!/usr/bin/env bats
# Unit tests for replay_session_diff (scripts/lib/kc.sh): the session-id diff that decides which copied
# sessions a switch/rollback must delete. Pure awk over fixture files, no cluster. Fixtures mirror
# scripts/test/test-lib.sh exactly.

setup() {
  cd "$BATS_TEST_TMPDIR"
  LIB="$(cd "$BATS_TEST_DIRNAME/../lib" && pwd)/kc.sh"
  . "$LIB"
  trap - ERR 2>/dev/null || true
  set +o errtrace 2>/dev/null || true

  # limit 100: gone = logged out on the source; rev = its client session c2 revoked there; born = made by
  # the target after the limit (never touched); newcs = target-made client session on a copied session
  # (forward: ignored, reverse: counts); keep = same on both sides.
  printf '%s\n' 'gone|50' 'rev|60' 'born|150' 'newcs|70' 'keep|80' > to_us
  printf '%s\n' 'rev|60' 'newcs|70' 'keep|80' > from_us
  printf '%s\n' 'gone|c1|50' 'rev|c1|60' 'rev|c2|60' 'born|c1|150' 'newcs|c1|70' 'newcs|c2|120' 'keep|c1|90' > to_cs
  printf '%s\n' 'rev|c1|60' 'newcs|c1|70' 'keep|c1|200' > from_cs
}

@test "forward: deletes the session logged out on the source and the one with a revoked client session" {
  run replay_session_diff to_us from_us to_cs from_cs 100 0
  [[ $status -eq 0 ]]
  [[ $output == $'gone\nrev' ]]
}

@test "reverse: also deletes the target-made client session on a copied session" {
  run replay_session_diff to_us from_us to_cs from_cs 100 1
  [[ $status -eq 0 ]]
  [[ $output == $'gone\nnewcs\nrev' ]]
}

@test "empty source is refused (fails closed), not a mass logout" {
  : > empty
  run replay_session_diff to_us empty to_cs empty 100 0
  [[ $status -ne 0 ]]
}

@test "nothing on either side -> no deletions" {
  : > empty
  run replay_session_diff empty empty empty empty 100 0
  [[ $status -eq 0 ]]
  [[ -z $output ]]
}

@test "refuses when > 50% of copied sessions would be deleted" {
  seq 100 | sed 's/$/|50/' > many_us
  head -30 many_us > part_us
  : > empty
  run replay_session_diff many_us part_us empty empty 100 0
  [[ $status -ne 0 ]]
}

@test "REPLAY_MAX_DELETE_PCT overrides the delete-percentage guard" {
  seq 100 | sed 's/$/|50/' > many_us
  head -30 many_us > part_us
  : > empty
  export REPLAY_MAX_DELETE_PCT=80
  run replay_session_diff many_us part_us empty empty 100 0
  [[ $status -eq 0 ]]
  [[ $(printf '%s\n' "$output" | wc -l) -eq 70 ]]
}

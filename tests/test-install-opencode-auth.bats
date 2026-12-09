#!/usr/bin/env bats

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/install-opencode-auth.sh"
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}"
  unset XDG_DATA_HOME OPENCODE_AUTH_JSON
}

@test "no-op when OPENCODE_AUTH_JSON is unset" {
  run "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [ ! -e "${HOME}/.local/share/opencode/auth.json" ]
}

@test "no-op when OPENCODE_AUTH_JSON is empty" {
  OPENCODE_AUTH_JSON="" run "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [ ! -e "${HOME}/.local/share/opencode/auth.json" ]
}

@test "writes auth.json with 0600 and does not print the value" {
  OPENCODE_AUTH_JSON='{"opencode":{"type":"api","key":"sentinel-secret-123"}}' run "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *sentinel-secret-123* ]]
  f="${HOME}/.local/share/opencode/auth.json"
  [ "$(jq -r '.opencode.key' "${f}")" = "sentinel-secret-123" ]
  [ "$(stat -c '%a' "${f}" 2> /dev/null || stat -f '%Lp' "${f}")" = "600" ]
}

@test "honors XDG_DATA_HOME" {
  XDG_DATA_HOME="${BATS_TEST_TMPDIR}/xdg" OPENCODE_AUTH_JSON='{"a":{}}' run "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [ -f "${BATS_TEST_TMPDIR}/xdg/opencode/auth.json" ]
}

@test "rejects non-object JSON without echoing it" {
  OPENCODE_AUTH_JSON='["sentinel-secret-456"]' run "${SCRIPT}"
  [ "${status}" -ne 0 ]
  [[ "${output}" != *sentinel-secret-456* ]]
  [ ! -e "${HOME}/.local/share/opencode/auth.json" ]
}

@test "rejects invalid JSON without echoing it" {
  OPENCODE_AUTH_JSON='not-json-sentinel-789' run "${SCRIPT}"
  [ "${status}" -ne 0 ]
  [[ "${output}" != *sentinel-789* ]]
}

@test "rejects multi-document JSON" {
  OPENCODE_AUTH_JSON='{} {}' run "${SCRIPT}"
  [ "${status}" -ne 0 ]
  [ ! -e "${HOME}/.local/share/opencode/auth.json" ]
}

@test "refuses a symlinked data directory without writing through it" {
  target="${BATS_TEST_TMPDIR}/elsewhere"
  mkdir -p "${target}" "${HOME}/.local/share"
  ln -s "${target}" "${HOME}/.local/share/opencode"
  OPENCODE_AUTH_JSON='{"a":{}}' run "${SCRIPT}"
  [ "${status}" -ne 0 ]
  [ -z "$(ls -A "${target}")" ]
}

@test "refuses a symlinked auth.json destination and leaves its target untouched" {
  mkdir -p "${HOME}/.local/share/opencode"
  printf 'keep\n' > "${BATS_TEST_TMPDIR}/victim"
  ln -s "${BATS_TEST_TMPDIR}/victim" "${HOME}/.local/share/opencode/auth.json"
  OPENCODE_AUTH_JSON='{"a":{}}' run "${SCRIPT}"
  [ "${status}" -ne 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/victim")" = "keep" ]
}

@test "leaves no temp files behind after a successful write" {
  OPENCODE_AUTH_JSON='{"a":{}}' run "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [ "$(ls -A "${HOME}/.local/share/opencode")" = "auth.json" ]
}

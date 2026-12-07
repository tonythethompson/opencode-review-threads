#!/usr/bin/env bats

setup() {
  repo_root="$(git -C "${BATS_TEST_DIRNAME}" rev-parse --show-toplevel)"
  checkpoint="${repo_root}/scripts/review-checkpoint.py"
  helper="${repo_root}/.opencode/scripts/review-pr-gh.sh"
  export HOME="${BATS_TEST_TMPDIR}/home" RUNNER_TEMP="${BATS_TEST_TMPDIR}"
  export GITHUB_OUTPUT="${RUNNER_TEMP}/outputs" GITHUB_EVENT_PATH="${RUNNER_TEMP}/event.json"
  export GITHUB_REPOSITORY=octo/repo GITHUB_WORKFLOW_REF=octo/repo/.github/workflows/review.yml@refs/pull/42/merge
  export OPENCODE_API_KEY=fixture-key OPENCODE_VERSION=1.19.6 OPENCODE_CHECKPOINT_MODE=true
  export BASE=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  export HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  export NEXT=cccccccccccccccccccccccccccccccccccccccc
  export PATH="${HOME}/bin:${PATH}"
  state="${HOME}/.config/opencode/review-state"
  mkdir -p "${HOME}/bin" "${state}"
  : > "${GITHUB_OUTPUT}"
  write_event "${BASE}" "${HEAD}"
  jq -n --arg base "${BASE}" --arg head "${HEAD}" \
    '{repository:"octo/repo",pr_number:42,base_sha:$base,head_sha:$head,review_base:$base}' \
    > "${state}/context.json"
  cat > "${HOME}/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "api --method GET repos/octo/repo/actions/artifacts "*)
    printf '{"artifacts":[{"id":1,"size_in_bytes":1000}]}\n';;
  "api repos/octo/repo/actions/artifacts/1/zip")
    cat "${RUNNER_TEMP}/checkpoint.zip";;
  "api repos/octo/repo/compare/${HEAD}...${NEXT}")
    printf '{"status":"%s","merge_base_commit":{"sha":"%s"}}\n' "${COMPARE_STATUS:-ahead}" "${HEAD}";;
  "api repos/octo/repo/commits/${HEAD} --jq .sha")
    printf '%s\n' "${HEAD}";;
  "api -H Accept: application/vnd.github.diff repos/octo/repo/compare/${BASE}...${HEAD}")
    printf '%s\n' 'the pinned diff';;
  *)
    exit 1;;
esac
SH
  chmod +x "${HOME}/bin/gh"
}

write_event() {
  jq -n --arg base "$1" --arg head "$2" \
    '{pull_request:{number:42,base:{sha:$base},head:{sha:$head}}}' > "${GITHUB_EVENT_PATH}"
}

save_fixture() {
  cp "${state}/context.json" "${state}/completed.json"
  python3 "${checkpoint}" save
  artifact="$(sed -n 's/^path=//p' "${GITHUB_OUTPUT}")"
  [ -s "${artifact}" ]
  : > "${GITHUB_OUTPUT}"
}

zip_fixture() {
  python3 -m zipfile -c "${RUNNER_TEMP}/checkpoint.zip" "${artifact}"
}

@test "checkpoint requires a pinned diff read and full-coverage completion" {
  run bash "${helper}" complete
  [ "${status}" -ne 0 ]
  run bash "${helper}" diff
  [ "${status}" -eq 0 ]
  [ "${output}" = "the pinned diff" ]
  run bash "${helper}" validate
  [ "${status}" -eq 0 ]
  run python3 "${checkpoint}" save
  [ "${status}" -eq 0 ]
  [ ! -s "${GITHUB_OUTPUT}" ]
  run bash "${helper}" complete
  [ "${status}" -eq 0 ]
  run python3 "${checkpoint}" save
  [ "${status}" -eq 0 ]
  grep -qx 'name=opencode-review-checkpoint-42' "${GITHUB_OUTPUT}"
}

@test "exact authenticated checkpoint skips inference" {
  save_fixture
  zip_fixture
  run python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  grep -qx 'skip=true' "${GITHUB_OUTPUT}"
}

@test "checkpoint provides a prior head only when it is an ancestor" {
  save_fixture
  zip_fixture
  write_event "${BASE}" "${NEXT}"
  run python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  grep -qx "head=${HEAD}" "${GITHUB_OUTPUT}"
  : > "${GITHUB_OUTPUT}"
  run env COMPARE_STATUS=diverged python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  [ ! -s "${GITHUB_OUTPUT}" ]
}

@test "checkpoint cannot cross base, policy, or credential changes" {
  save_fixture
  zip_fixture
  write_event "${NEXT}" "${HEAD}"
  run python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  [ ! -s "${GITHUB_OUTPUT}" ]
  write_event "${BASE}" "${HEAD}"
  run env OPENCODE_VERSION=1.20.0 python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  [ ! -s "${GITHUB_OUTPUT}" ]
  run env OPENCODE_API_KEY=another-key python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  [ ! -s "${GITHUB_OUTPUT}" ]
}

@test "checkpoint is invalidated when the Console connection changes" {
  MODEL_POLICY=console-fireworks-ai/auto CONSOLE_CONNECTION_ID=conn_First save_fixture
  zip_fixture
  run env MODEL_POLICY=console-fireworks-ai/auto CONSOLE_CONNECTION_ID=conn_Second python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  [ ! -s "${GITHUB_OUTPUT}" ]
  run env MODEL_POLICY=console-fireworks-ai/auto CONSOLE_CONNECTION_ID=conn_First python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  grep -qx 'skip=true' "${GITHUB_OUTPUT}"
}

@test "checkpoint ignores the Console connection for other model policies" {
  MODEL_POLICY=opencode-go/kimi-k3 CONSOLE_CONNECTION_ID=conn_First save_fixture
  zip_fixture
  run env MODEL_POLICY=opencode-go/kimi-k3 CONSOLE_CONNECTION_ID=conn_Second python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  grep -qx 'skip=true' "${GITHUB_OUTPUT}"
}

@test "checkpoint is invalidated when only the inline Console provider settings change" {
  first='{"provider":{"console-fireworks-ai":{"options":{"baseURL":"https://opencode.ai/inference/custom/conn_First"}}}}'
  second='{"provider":{"console-fireworks-ai":{"options":{"baseURL":"https://opencode.ai/inference/custom/conn_Second"}}}}'
  # The save step runs after the probe: the config is merged and the probe
  # recorded the caller's own Console provider settings.
  MODEL_POLICY=console-fireworks-ai/auto \
    OPENCODE_CONFIG_CONTENT='{"provider":{"console-fireworks-ai":{"npm":"merged"}}}' \
    OPENCODE_CALLER_CONSOLE_PROVIDER='{ "options" : {"baseURL":"https://opencode.ai/inference/custom/conn_First"} }' \
    save_fixture
  zip_fixture
  run env MODEL_POLICY=console-fireworks-ai/auto OPENCODE_CONFIG_CONTENT="${second}" \
    python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  [ ! -s "${GITHUB_OUTPUT}" ]
  run env MODEL_POLICY=console-fireworks-ai/auto OPENCODE_CONFIG_CONTENT="${first}" \
    python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  grep -qx 'skip=true' "${GITHUB_OUTPUT}"
}

@test "checkpoint policy treats jq and Python renderings of the same Console settings as equal" {
  MODEL_POLICY=console-fireworks-ai/auto     OPENCODE_CONFIG_CONTENT='{"model":"merged"}'     OPENCODE_CALLER_CONSOLE_PROVIDER='{"options":{"timeout":1}}'     save_fixture
  zip_fixture
  run env MODEL_POLICY=console-fireworks-ai/auto     OPENCODE_CONFIG_CONTENT='{"provider":{"console-fireworks-ai":{"options":{"timeout":1.0}}}}'     python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  grep -qx 'skip=true' "${GITHUB_OUTPUT}"
}

@test "checkpoint policy treats an explicit null Console provider as no override" {
  MODEL_POLICY=console-fireworks-ai/auto     OPENCODE_CONFIG_CONTENT='{"model":"merged"}'     OPENCODE_CALLER_CONSOLE_PROVIDER=''     save_fixture
  zip_fixture
  run env MODEL_POLICY=console-fireworks-ai/auto     OPENCODE_CONFIG_CONTENT='{"provider":{"console-fireworks-ai":null}}'     python3 "${checkpoint}" restore
  [ "${status}" -eq 0 ]
  grep -qx 'skip=true' "${GITHUB_OUTPUT}"
}

@test "usage aggregates multiple models and child sessions and emits only counters" {
  db="${RUNNER_TEMP}/opencode.db"
  printf '..' > "${RUNNER_TEMP}/attempts"
  python3 - "${db}" <<'PY'
import json
import sqlite3
import sys

with sqlite3.connect(sys.argv[1]) as conn:
    conn.executescript("CREATE TABLE session(parent_id TEXT); CREATE TABLE message(data TEXT);")
    conn.execute("INSERT INTO session VALUES (NULL), ('parent'), (NULL)")
    for role, model, multiplier in [("assistant", "main", 1), ("assistant", "worker", 2), ("user", "main", 100)]:
        data = {
            "role": role, "providerID": "example", "modelID": model, "text": "private transcript",
            "tokens": {"input": 100 * multiplier, "output": 10, "reasoning": 4, "cache": {"read": 5, "write": 2}},
        }
        conn.execute("INSERT INTO message VALUES (?)", (json.dumps(data),))
PY
  run env GITHUB_STEP_SUMMARY="${RUNNER_TEMP}/summary" \
    python3 "${repo_root}/scripts/report-usage.py" "${db}" "${RUNNER_TEMP}/attempts"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"private transcript"* ]]
  jq -e '.attempts == 2 and .retries == 1 and .subagent_sessions == 1 and .usage_available
    and .tokens == {input:300, output:20, reasoning:8, cache_read:10, cache_write:4}
    and .models["example/worker"].input == 200' <<< "${output#OpenCode usage: }"
  grep -q 'OpenCode usage' "${RUNNER_TEMP}/summary"
}

@test "usage keeps attempts visible when the provider records no database" {
  printf '.' > "${RUNNER_TEMP}/attempts"
  run python3 "${repo_root}/scripts/report-usage.py" "${RUNNER_TEMP}/missing.db" "${RUNNER_TEMP}/attempts"
  [ "${status}" -eq 0 ]
  jq -e '.attempts == 1 and .retries == 0 and .usage_available == false' <<< "${output#OpenCode usage: }"
}

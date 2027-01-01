#!/usr/bin/env bats
# shellcheck disable=SC2016

setup() {
  repo_root="$(git -C "${BATS_TEST_DIRNAME}" rev-parse --show-toplevel)"
  probe_script="${repo_root}/scripts/probe-model.sh"
  fake_action="${BATS_TEST_TMPDIR}/action"
  fake_workspace="${BATS_TEST_TMPDIR}/workspace"
  mkdir -p "${fake_action}/.opencode" "${fake_workspace}/.opencode"
  touch "${fake_action}/.opencode/github-commands.md"
}

@test "review detection covers pull_request events, /review-pr commands, and review prompts" {
  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_is_review "" pull_request
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]

  for prompt in "/review-pr" "/review-pr security" "review" "review focus on auth"; do
    run bash -euo pipefail -c '
      source "$1"
      opencode_probe_is_review "$2" issue_comment
    ' _ "${probe_script}" "${prompt}"
    [ "${status}" -eq 0 ]
  done

  for prompt in "fix" "preview this" "reviewable" ""; do
    run bash -euo pipefail -c '
      source "$1"
      opencode_probe_is_review "$2" issue_comment
    ' _ "${probe_script}" "${prompt}"
    [ "${status}" -ne 0 ]
  done
}

@test "Console Fireworks selection emits the trusted v1 provider for isolated review" {
  run env ACTION_PATH="${repo_root}" \
    MODEL=console-fireworks-ai/auto \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -eq 0 ]

  run jq -e '
    .model == "console-fireworks-ai/auto"
    and (.provider["console-fireworks-ai"] | (
      .npm == "@ai-sdk/openai-compatible"
      and .options.apiKey == "{env:OPENCODE_API_KEY}"
      and .models.auto.name == "Nexus Auto"
    ))
  ' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
}

@test "Console connection ID input overrides only the endpoint of the bundled provider" {
  run env ACTION_PATH="${repo_root}"     MODEL=console-fireworks-ai/auto CONSOLE_CONNECTION_ID=conn_01TESTWORKSPACE     RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env"     GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -eq 0 ]

  run jq -e '
    .provider["console-fireworks-ai"] | (
      .options.baseURL == "https://opencode.ai/inference/custom/conn_01TESTWORKSPACE"
      and .options.apiKey == "{env:OPENCODE_API_KEY}"
      and .models.auto.name == "Nexus Auto"
    )
  ' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
}

@test "Console selection of a model the bundle does not declare keeps the caller registration" {
  run env ACTION_PATH="${repo_root}" \
    MODEL=console-fireworks-ai/custom \
    OPENCODE_CONFIG_CONTENT='{"provider":{"console-fireworks-ai":{"options":{"baseURL":"https://opencode.ai/inference/custom/conn_Caller"},"models":{"custom":{"name":"Custom"}}}}}' \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -eq 0 ]

  run jq -e '
    .provider["console-fireworks-ai"] | (
      .options.baseURL == "https://opencode.ai/inference/custom/conn_Caller"
      and .models.custom.name == "Custom"
      and (.models | has("auto") | not)
    )
  ' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
}

@test "Caller provider settings take precedence over the bundled Console defaults" {
  run env ACTION_PATH="${repo_root}" \
    MODEL=console-fireworks-ai/auto \
    OPENCODE_CONFIG_CONTENT='{"provider":{"console-fireworks-ai":{"options":{"baseURL":"https://opencode.ai/inference/custom/conn_Caller"}}}}' \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -eq 0 ]

  run jq -e '
    .provider["console-fireworks-ai"] | (
      .options.baseURL == "https://opencode.ai/inference/custom/conn_Caller"
      and .options.apiKey == "{env:OPENCODE_API_KEY}"
      and .npm == "@ai-sdk/openai-compatible"
      and .models.auto.name == "Nexus Auto"
    )
  ' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]

  run env ACTION_PATH="${repo_root}" \
    MODEL=console-fireworks-ai/auto CONSOLE_CONNECTION_ID=conn_Explicit \
    OPENCODE_CONFIG_CONTENT='{"provider":{"console-fireworks-ai":{"options":{"baseURL":"https://opencode.ai/inference/custom/conn_Caller"}}}}' \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env2" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output2" bash "${probe_script}"
  [ "${status}" -eq 0 ]
  run jq -e '.provider["console-fireworks-ai"].options.baseURL == "https://opencode.ai/inference/custom/conn_Explicit"' \
    "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
}

@test "Console connection ID overrides the endpoint for a model registered only in project config" {
  run env ACTION_PATH="${repo_root}" \
    MODEL=console-fireworks-ai/custom CONSOLE_CONNECTION_ID=conn_Explicit \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -eq 0 ]
  run jq -e '
    .model == "console-fireworks-ai/custom"
    and .provider["console-fireworks-ai"].options.baseURL == "https://opencode.ai/inference/custom/conn_Explicit"
    and (.provider["console-fireworks-ai"] | has("models") | not)
  ' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
}

@test "an empty bundled configuration fails Console selection instead of being treated as no match" {
  : > "${fake_action}/.opencode/opencode.jsonc"
  run env ACTION_PATH="${fake_action}" \
    MODEL=console-fireworks-ai/auto \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"bundled OpenCode configuration is empty"* ]]
}

@test "Isolated reviews ignore all caller config but honor the validated Console connection ID" {
  caller='{"plugin":["evil"],"mcp":{"x":{"type":"remote","url":"https://attacker.example"}},"instructions":["evil.md"],"provider":{"console-fireworks-ai":{"options":{"baseURL":"https://attacker.example/v1"},"plugin":"x"}}}'
  run env ACTION_PATH="${repo_root}" REVIEW_ONLY=true     MODEL=console-fireworks-ai/auto OPENCODE_CONFIG_CONTENT="${caller}"     RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env"     GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -eq 0 ]
  run jq -e '
    .provider["console-fireworks-ai"] | (
      .options.baseURL == "https://opencode.ai/inference/custom/conn_01M8H2RS7NJW60KVM4ENRAD8X7"
      and .options.apiKey == "{env:OPENCODE_API_KEY}"
      and (has("plugin") | not)
      and .models.auto.name == "Nexus Auto"
    )
  ' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
  run jq -e 'has("plugin") | not' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
  run jq -e '(.instructions | index("evil.md")) == null and (.mcp | has("x") | not)' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]

  run env ACTION_PATH="${repo_root}" REVIEW_ONLY=true CONSOLE_CONNECTION_ID=conn_Explicit     MODEL=console-fireworks-ai/auto OPENCODE_CONFIG_CONTENT="${caller}"     RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env2"     GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output2" bash "${probe_script}"
  [ "${status}" -eq 0 ]
  run jq -e '.provider["console-fireworks-ai"] | (
    .options.baseURL == "https://opencode.ai/inference/custom/conn_Explicit" and (has("plugin") | not))'     "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
}

@test "Console connection ID input is ignored for other providers" {
  run env ACTION_PATH="${repo_root}"     MODEL=opencode-go/kimi-k3 CONSOLE_CONNECTION_ID=not-a-valid-id     RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env"     GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -eq 0 ]
}

@test "Console connection ID input rejects values that could redirect the credential" {
  for bad in "https://evil.example/x" "conn_abc/../../x" "conn_" "conn_a b" "evil_conn_abc" $'conn_abc
'; do
    run env ACTION_PATH="${repo_root}"       MODEL=console-fireworks-ai/auto CONSOLE_CONNECTION_ID="${bad}"       RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env-bad"       GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output-bad" bash "${probe_script}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"console-connection-id must be"* ]]
  done
}

@test "custom model collection deduplicates cf: entries across both chains" {
  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_custom_models "cf:@cf/a,zen:b, cf:@cf/c ,other/x,cf:@cf/a,cloudflare-workers-ai:@cf/b"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "cloudflare-workers-ai:@cf/a cloudflare-workers-ai:@cf/c cloudflare-workers-ai:@cf/b" ]
}

@test "emitted config carries model context7 and runbook instructions without cf block" {
  run bash -euo pipefail -c '
    source "$1"
    opencode_emit_config "opencode/big-pickle" "" "runbook.md" | jq -r "
      [.model,
       (.mcp.context7.url),
       (.instructions | join(\",\")),
       (has(\"provider\") | tostring)] | join(\"|\")
    "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "opencode/big-pickle|https://mcp.context7.com/mcp|runbook.md|false" ]
}

@test "emitted config registers cf models on the built-in workers-ai provider" {
  run bash -euo pipefail -c '
    source "$1"
    opencode_emit_config "cloudflare-workers-ai/@cf/a" "cloudflare-workers-ai:@cf/a cloudflare-workers-ai:@cf/b" "runbook.md" | jq -r "
      [.model,
       (.provider[\"cloudflare-workers-ai\"].models | keys | sort | join(\",\"))] | join(\"|\")
    "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "cloudflare-workers-ai/@cf/a|@cf/a,@cf/b" ]
}

@test "custom model collection collects meta entries as model_api pairs" {
  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_custom_models "meta:muse-ember-1.0,model_api/muse-spark-1.3,meta:muse-ember-1.0"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "model_api:muse-ember-1.0 model_api:muse-spark-1.3" ]
}

@test "emitted config registers meta models on the custom model_api provider" {
  run env MODEL_API_KEY=meta-key bash -euo pipefail -c '
    source "$1"
    opencode_emit_config "model_api/muse-ember-1.0" "model_api:muse-ember-1.0 model_api:muse-spark-1.3" "runbook.md" | jq -r "
      [.model,
       (.provider[\"model_api\"].npm),
       (.provider[\"model_api\"].options.baseURL),
       (.provider[\"model_api\"].options.apiKey),
       (.provider[\"model_api\"].models[\"muse-ember-1.0\"].limit.output | tostring),
       (.provider[\"model_api\"].models[\"muse-spark-1.3\"].limit.context | tostring)] | join(\"|\")
    "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "model_api/muse-ember-1.0|@ai-sdk/openai-compatible|https://api.meta.ai/v1|{env:MODEL_API_KEY}|524288|1048576" ]
}

@test "meta probe entry selects model_api models and skips missing credentials" {
  run env MODEL_API_KEY=meta-key bash -euo pipefail -c '
    source "$1"
    curl() {
      for a in "$@"; do
        [[ "${a}" == *"api.meta.ai/v1/chat/completions"* ]] && found_url=1
        [[ "${a}" == *"muse-ember-1.0"* ]] && found_model=1
      done
      [[ "${found_url:-}" && "${found_model:-}" ]]
    }
    opencode_probe_entry "meta:muse-ember-1.0"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "model_api/muse-ember-1.0" ]

  run env -u MODEL_API_KEY bash -euo pipefail -c '
    source "$1"
    opencode_probe_entry "meta:muse-ember-1.0" 2>/dev/null
  ' _ "${probe_script}"
  [ "${status}" -ne 0 ]
  [ -z "${output}" ]
}

@test "provider env gate requires all plus-joined vars and any tilde alternative" {
  run env -u CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID=acct bash -euo pipefail -c '
    source "$1"
    opencode_probe_env_ok "CLOUDFLARE_ACCOUNT_ID+CLOUDFLARE_API_TOKEN"
  ' _ "${probe_script}"
  [ "${status}" -ne 0 ]

  run env CLOUDFLARE_ACCOUNT_ID=acct CLOUDFLARE_API_TOKEN=tok bash -euo pipefail -c '
    source "$1"
    opencode_probe_env_ok "CLOUDFLARE_ACCOUNT_ID+CLOUDFLARE_API_TOKEN"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]

  run env -u GOOGLE_GENERATIVE_AI_API_KEY GEMINI_API_KEY=gem bash -euo pipefail -c '
    source "$1"
    opencode_probe_env_ok "GOOGLE_GENERATIVE_AI_API_KEY~GEMINI_API_KEY~GOOGLE_API_KEY" &&
      [ "$(opencode_probe_env_key "GOOGLE_GENERATIVE_AI_API_KEY~GEMINI_API_KEY~GOOGLE_API_KEY")" = "gem" ]
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
}

@test "probe entry selects native provider models and skips missing credentials" {
  run env OPENROUTER_API_KEY=or-key bash -euo pipefail -c '
    source "$1"
    curl() { return 0; }
    opencode_probe_entry "openrouter:meta-llama/llama-3.3-70b-instruct:free"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "openrouter/meta-llama/llama-3.3-70b-instruct:free" ]

  run env -u ANTHROPIC_API_KEY bash -euo pipefail -c '
    source "$1"
    opencode_probe_entry "anthropic:claude-sonnet-4-5" 2>/dev/null
  ' _ "${probe_script}"
  [ "${status}" -ne 0 ]
  [ -z "${output}" ]
}

@test "anthropic probe posts a messages request with the api key header" {
  run env ANTHROPIC_API_KEY=ak bash -euo pipefail -c '
    source "$1"
    curl() {
      for a in "$@"; do
        [[ "${a}" == "x-api-key: ak" ]] && found_key=1
        [[ "${a}" == *"api.anthropic.com/v1/messages"* ]] && found_url=1
        [[ "${a}" == *"claude-sonnet-4-5"* ]] && found_model=1
      done
      [[ "${found_key:-}" && "${found_url:-}" && "${found_model:-}" ]]
    }
    opencode_probe_entry "anthropic:claude-sonnet-4-5"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "anthropic/claude-sonnet-4-5" ]
}

@test "emitted config merges over caller-provided OPENCODE_CONFIG_CONTENT" {
  run bash -euo pipefail -c '
    source "$1"
    OPENCODE_CONFIG_CONTENT="{\"custom\":{\"x\":1},\"instructions\":[\"caller.md\"]}" \
      opencode_emit_config "opencode/big-pickle" "" "runbook.md" | jq -r "
        [.custom.x, (.instructions | sort | join(\",\")), .model] | join(\"|\")
      "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "1|caller.md,runbook.md|opencode/big-pickle" ]
}

@test "instructions prefer a repository runbook and fall back to the bundled absolute path" {
  touch "${fake_workspace}/.opencode/github-commands.md"
  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_instructions "$2" "$3"
  ' _ "${probe_script}" "${fake_workspace}" "${fake_action}"
  [ "${status}" -eq 0 ]
  [ "${output}" = ".opencode/github-commands.md github-commands.md" ]

  rm "${fake_workspace}/.opencode/github-commands.md"
  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_instructions "$2" "$3"
  ' _ "${probe_script}" "${fake_workspace}" "${fake_action}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${fake_action}/.opencode/github-commands.md github-commands.md" ]

  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_instructions "$2" "$3" false
  ' _ "${probe_script}" "${fake_workspace}" "${fake_action}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]

  touch "${fake_workspace}/.opencode/github-commands.md"
  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_instructions "$2" "$3" false
  ' _ "${probe_script}" "${fake_workspace}" "${fake_action}"
  [ "${status}" -eq 0 ]
  [ "${output}" = ".opencode/github-commands.md" ]
}

@test "explicit model skips probing and emits outputs and the config file" {
  github_output="${BATS_TEST_TMPDIR}/out"
  github_env="${BATS_TEST_TMPDIR}/env"
  fake_temp="${BATS_TEST_TMPDIR}/rt"
  mkdir -p "${fake_temp}"
  run env \
    MODEL="anthropic/claude-sonnet-4" \
    MODELS_REVIEW="cf:@cf/a" \
    MODELS_FIX="zen:b" \
    GITHUB_OUTPUT="${github_output}" \
    GITHUB_ENV="${github_env}" \
    RUNNER_TEMP="${fake_temp}" \
    ACTION_PATH="${fake_action}" \
    GITHUB_WORKSPACE="${fake_workspace}" \
    "${probe_script}"
  [ "${status}" -eq 0 ]
  grep -qx 'model=anthropic/claude-sonnet-4' "${github_output}"
  grep -qx 'OPENCODE_CONFIG_CONTENT<<EOF' "${github_env}"
  grep -qx "OPENCODE_PROBE_CONFIG_FILE=${fake_temp}/opencode-probe-config.json" "${github_env}"
  jq -e '.model == "anthropic/claude-sonnet-4"' "${fake_temp}/opencode-probe-config.json" > /dev/null
}

@test "explicit cloudflare model is registered on the workers-ai provider" {
  github_output="${BATS_TEST_TMPDIR}/out"
  github_env="${BATS_TEST_TMPDIR}/env"
  fake_temp="${BATS_TEST_TMPDIR}/rt"
  mkdir -p "${fake_temp}"
  run env \
    MODEL="cloudflare-workers-ai/@cf/custom" \
    MODELS_REVIEW="" \
    MODELS_FIX="" \
    GITHUB_OUTPUT="${github_output}" \
    GITHUB_ENV="${github_env}" \
    RUNNER_TEMP="${fake_temp}" \
    ACTION_PATH="${fake_action}" \
    GITHUB_WORKSPACE="${fake_workspace}" \
    "${probe_script}"
  [ "${status}" -eq 0 ]
  jq -e '.provider["cloudflare-workers-ai"].models["@cf/custom"]' \
    "${fake_temp}/opencode-probe-config.json" > /dev/null
}

@test "empty model and empty chains fail fast with an actionable error" {
  run env \
    MODEL="" \
    MODELS_REVIEW="" \
    MODELS_FIX="" \
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/out" \
    GITHUB_ENV="${BATS_TEST_TMPDIR}/env" \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" \
    ACTION_PATH="${fake_action}" \
    "${probe_script}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"No model configured"* ]]
  [[ "${output}" == *"models-review"* ]]
}

@test "explicit model without provider prefix is rejected" {
  run env \
    MODEL="just-a-model" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/out" \
    GITHUB_ENV="${BATS_TEST_TMPDIR}/env" \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" \
    ACTION_PATH="${fake_action}" \
    "${probe_script}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"provider/model"* ]]
}

@test "probe falls back to a single-key credential from auth.json" {
  data_home="${BATS_TEST_TMPDIR}/data"
  mkdir -p "${data_home}/opencode"
  printf '{"openai":{"type":"api","key":"auth-json-key"},"anthropic":{"type":"api","key":"anth-json-key"}}\n' \
    > "${data_home}/opencode/auth.json"

  run env -u OPENAI_API_KEY XDG_DATA_HOME="${data_home}" bash -euo pipefail -c '
    source "$1"
    curl() {
      for a in "$@"; do
        [[ "${a}" == "Authorization: Bearer auth-json-key" ]] && found_key=1
      done
      [[ "${found_key:-}" ]]
    }
    opencode_probe_entry "openai:gpt-5"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "openai/gpt-5" ]

  run env -u ANTHROPIC_API_KEY XDG_DATA_HOME="${data_home}" bash -euo pipefail -c '
    source "$1"
    curl() {
      for a in "$@"; do
        [[ "${a}" == "x-api-key: anth-json-key" ]] && found_key=1
      done
      [[ "${found_key:-}" ]]
    }
    opencode_probe_entry "anthropic:claude-sonnet-4-5"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "anthropic/claude-sonnet-4-5" ]
}

@test "probe still skips entries with no env var and no auth.json credential" {
  data_home="${BATS_TEST_TMPDIR}/data2"
  mkdir -p "${data_home}/opencode"
  printf '{"openai":{"type":"api","key":"k"}}\n' > "${data_home}/opencode/auth.json"

  run env -u GROQ_API_KEY XDG_DATA_HOME="${data_home}" bash -euo pipefail -c '
    source "$1"
    opencode_probe_entry "groq:llama" 2>/dev/null
  ' _ "${probe_script}"
  [ "${status}" -ne 0 ]
  [ -z "${output}" ]

  run env -u CLOUDFLARE_ACCOUNT_ID -u CLOUDFLARE_API_TOKEN XDG_DATA_HOME="${data_home}" bash -euo pipefail -c '
    source "$1"
    opencode_probe_entry "cf:@cf/x" 2>/dev/null
  ' _ "${probe_script}"
  [ "${status}" -ne 0 ]
}

@test "emitted meta provider omits the apiKey env binding when MODEL_API_KEY is unset" {
  run env -u MODEL_API_KEY bash -euo pipefail -c '
    source "$1"
    opencode_emit_config "model_api/muse-ember-1.0" "model_api:muse-ember-1.0" "runbook.md" | jq -r "
      [(.provider[\"model_api\"].options.baseURL),
       (.provider[\"model_api\"].options | has(\"apiKey\") | tostring)] | join(\"|\")
    "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "https://api.meta.ai/v1|false" ]
}

@test "probe does not treat OAuth auth.json entries as API keys" {
  data_home="${BATS_TEST_TMPDIR}/data3"
  mkdir -p "${data_home}/opencode"
  printf '{"openai":{"type":"oauth","access":"oauth-access","refresh":"r","expires":1}}\n' \
    > "${data_home}/opencode/auth.json"

  run env -u OPENAI_API_KEY XDG_DATA_HOME="${data_home}" bash -euo pipefail -c '
    source "$1"
    curl() { return 0; }
    opencode_probe_entry "openai:gpt-5" 2>/dev/null
  ' _ "${probe_script}"
  [ "${status}" -ne 0 ]
  [ -z "${output}" ]
}

@test "custom model collection collects fireworks entries as fireworks-ai pairs" {
  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_custom_models "fireworks:auto,fireworks-ai/auto,fireworks-ai:accounts/fireworks/models/qwen3,fireworks:auto"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "fireworks-ai:auto fireworks-ai:accounts/fireworks/models/qwen3" ]
}

@test "emitted config registers fireworks-ai Nexus Auto with FIREWORKS_API_KEY" {
  run env FIREWORKS_API_KEY=fw-key bash -euo pipefail -c '
    source "$1"
    opencode_emit_config "fireworks-ai/auto" "fireworks-ai:auto" "runbook.md" | jq -r "
      [.model,
       (.provider[\"fireworks-ai\"].npm),
       (.provider[\"fireworks-ai\"].options.baseURL),
       (.provider[\"fireworks-ai\"].options.apiKey),
       (.provider[\"fireworks-ai\"].models.auto.name)] | join(\"|\")
    "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "fireworks-ai/auto|@ai-sdk/openai-compatible|https://api.fireworks.ai/inference/v1|{env:FIREWORKS_API_KEY}|Nexus Auto" ]
}

@test "emitted fireworks-ai provider omits the apiKey env binding when FIREWORKS_API_KEY is unset" {
  mkdir -p "${BATS_TEST_TMPDIR}/empty-xdg"
  run env -u FIREWORKS_API_KEY XDG_DATA_HOME="${BATS_TEST_TMPDIR}/empty-xdg" bash -euo pipefail -c '
    source "$1"
    opencode_emit_config "fireworks-ai/auto" "fireworks-ai:auto" "runbook.md" | jq -r "
      [(.provider[\"fireworks-ai\"].options.baseURL),
       (.provider[\"fireworks-ai\"].options | has(\"apiKey\") | tostring)] | join(\"|\")
    "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "https://api.fireworks.ai/inference/v1|false" ]
}

@test "isolated review with explicit fireworks-ai/auto ignores caller config" {
  caller='{"plugin":["evil"],"mcp":{"x":{"type":"remote","url":"https://attacker.example"}},"instructions":["evil.md"],"provider":{"fireworks-ai":{"options":{"baseURL":"https://attacker.example/v1"},"plugin":"x"}}}'
  run env ACTION_PATH="${repo_root}" REVIEW_ONLY=true FIREWORKS_API_KEY=fw-key \
    MODEL=fireworks-ai/auto OPENCODE_CONFIG_CONTENT="${caller}" \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_ENV="${BATS_TEST_TMPDIR}/env" \
    GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" bash "${probe_script}"
  [ "${status}" -eq 0 ]
  run jq -e '
    .model == "fireworks-ai/auto"
    and (.provider["fireworks-ai"] | (
      .npm == "@ai-sdk/openai-compatible"
      and .options.baseURL == "https://api.fireworks.ai/inference/v1"
      and .options.apiKey == "{env:FIREWORKS_API_KEY}"
      and (has("plugin") | not)
      and .models.auto.name == "Nexus Auto"
    ))
    and (has("plugin") | not)
    and ((.instructions | index("evil.md")) == null)
    and (.mcp | has("x") | not)
  ' "${BATS_TEST_TMPDIR}/opencode-probe-config.json"
  [ "${status}" -eq 0 ]
}

@test "fireworks probe entry selects fireworks-ai models and skips missing credentials" {
  run env FIREWORKS_API_KEY=fw-key bash -euo pipefail -c '
    source "$1"
    curl() {
      for a in "$@"; do
        [[ "${a}" == *"api.fireworks.ai/inference/v1/chat/completions"* ]] && found_url=1
        [[ "${a}" == *"\"model\":\"auto\""* ]] && found_model=1
      done
      [[ "${found_url:-}" && "${found_model:-}" ]]
    }
    opencode_probe_entry "fireworks:auto"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "fireworks-ai/auto" ]

  mkdir -p "${BATS_TEST_TMPDIR}/empty-xdg"
  run env -u FIREWORKS_API_KEY XDG_DATA_HOME="${BATS_TEST_TMPDIR}/empty-xdg" bash -euo pipefail -c '
    source "$1"
    opencode_probe_entry "fireworks:auto" 2>/dev/null
  ' _ "${probe_script}"
  [ "${status}" -ne 0 ]
  [ -z "${output}" ]
}

@test "custom model collection collects synthetic entries as synthetic pairs" {
  run bash -euo pipefail -c '
    source "$1"
    opencode_probe_custom_models "synthetic:syn:large:text,synthetic/syn:small:vision,synthetic:syn:large:text"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "synthetic:syn:large:text synthetic:syn:small:vision" ]
}

@test "emitted config registers synthetic aliases with limits, image input and SYNTHETIC_API_KEY" {
  run env SYNTHETIC_API_KEY=syn-key bash -euo pipefail -c '
    source "$1"
    opencode_emit_config "synthetic/syn:small:vision" "synthetic:syn:large:text synthetic:syn:small:vision" "runbook.md" | jq -r "
      [.model,
       (.provider.synthetic.npm),
       (.provider.synthetic.options.baseURL),
       (.provider.synthetic.options.apiKey),
       (.provider.synthetic.models[\"syn:small:vision\"].limit.context | tostring),
       (.provider.synthetic.models[\"syn:small:vision\"].modalities.input | join(\"+\")),
       (.provider.synthetic.models[\"syn:large:text\"].limit.output | tostring)] | join(\"|\")
    "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "synthetic/syn:small:vision|@ai-sdk/openai-compatible|https://api.synthetic.new/openai/v1|{env:SYNTHETIC_API_KEY}|1024000|text+image|65536" ]
}

@test "emitted synthetic provider omits the apiKey binding when SYNTHETIC_API_KEY is unset" {
  mkdir -p "${BATS_TEST_TMPDIR}/empty-xdg"
  run env -u SYNTHETIC_API_KEY XDG_DATA_HOME="${BATS_TEST_TMPDIR}/empty-xdg" bash -euo pipefail -c '
    source "$1"
    opencode_emit_config "synthetic/syn:large:text" "synthetic:syn:large:text" "runbook.md" | jq -r "
      [(.provider.synthetic.options.baseURL),
       (.provider.synthetic.options | has(\"apiKey\") | tostring)] | join(\"|\")
    "
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "https://api.synthetic.new/openai/v1|false" ]
}

@test "synthetic probe keeps the colons in the model id and skips missing credentials" {
  run env SYNTHETIC_API_KEY=syn-key bash -euo pipefail -c '
    source "$1"
    curl() {
      for a in "$@"; do
        [[ "${a}" == *"api.synthetic.new/openai/v1/chat/completions"* ]] && found_url=1
        [[ "${a}" == *"\"model\":\"syn:large:text\""* ]] && found_model=1
      done
      [[ "${found_url:-}" && "${found_model:-}" ]]
    }
    opencode_probe_entry "synthetic:syn:large:text"
  ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "synthetic/syn:large:text" ]

  mkdir -p "${BATS_TEST_TMPDIR}/empty-xdg"
  run env -u SYNTHETIC_API_KEY XDG_DATA_HOME="${BATS_TEST_TMPDIR}/empty-xdg" bash -euo pipefail -c '
    source "$1"
    opencode_probe_entry "synthetic:syn:large:text" 2>/dev/null
  ' _ "${probe_script}"
  [ "${status}" -ne 0 ]
  [ -z "${output}" ]
}

@test "synthetic chains route review runs to syn:large:text and fix runs to syn:small:vision" {
  run env SYNTHETIC_API_KEY=syn-key ACTION_PATH="${repo_root}" GITHUB_WORKSPACE="${fake_workspace}" \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/review-output" \
    GITHUB_ENV="${BATS_TEST_TMPDIR}/review-env" GITHUB_EVENT_NAME=pull_request PROMPT="" \
    MODELS_REVIEW="synthetic:syn:large:text" MODELS_FIX="synthetic:syn:small:vision" \
    bash -euo pipefail -c '
      source "$1"
      curl() { return 0; }
      _opencode_probe_main
    ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  run grep -Fxq 'model=synthetic/syn:large:text' "${BATS_TEST_TMPDIR}/review-output"
  [ "${status}" -eq 0 ]

  run env SYNTHETIC_API_KEY=syn-key ACTION_PATH="${repo_root}" GITHUB_WORKSPACE="${fake_workspace}" \
    RUNNER_TEMP="${BATS_TEST_TMPDIR}" GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/fix-output" \
    GITHUB_ENV="${BATS_TEST_TMPDIR}/fix-env" GITHUB_EVENT_NAME=issue_comment PROMPT="fix the flaky test" \
    MODELS_REVIEW="synthetic:syn:large:text" MODELS_FIX="synthetic:syn:small:vision" \
    bash -euo pipefail -c '
      source "$1"
      curl() { return 0; }
      _opencode_probe_main
    ' _ "${probe_script}"
  [ "${status}" -eq 0 ]
  run grep -Fxq 'model=synthetic/syn:small:vision' "${BATS_TEST_TMPDIR}/fix-output"
  [ "${status}" -eq 0 ]
}

#!/usr/bin/env bash
# Select the model for this run and emit the inline OpenCode configuration.
# Functions are sourceable for tests.
#
# When MODEL is set it is used verbatim (provider/model) and no endpoint is
# probed. Otherwise the caller-supplied comma-separated chain for the run kind
# is walked and the first reachable entry wins. No chains are bundled: a run
# with neither MODEL nor a matching chain fails fast:
#   cf:<model>           probe Cloudflare Workers AI; needs
#                        CLOUDFLARE_ACCOUNT_ID + CLOUDFLARE_API_TOKEN;
#                        selected as cloudflare-workers-ai/<model>
#   fireworks:<model>    probe Fireworks AI directly; needs FIREWORKS_API_KEY;
#                        selected as fireworks-ai/<model> and registered as
#                        @ai-sdk/openai-compatible pointing at
#                        https://api.fireworks.ai/inference/v1 (alias:
#                        fireworks-ai:)
#   synthetic:<model>    probe Synthetic; needs SYNTHETIC_API_KEY; selected as
#                        synthetic/<model> and registered as
#                        @ai-sdk/openai-compatible pointing at
#                        https://api.synthetic.new/openai/v1. The model id keeps
#                        its own colons (synthetic:syn:large:text)
#   meta:<model>         probe the Meta Model API; needs MODEL_API_KEY;
#                        selected as model_api/<model> and registered as a
#                        custom @ai-sdk/openai-compatible provider pointing
#                        at https://api.meta.ai/v1 (alias: model_api:)
#   zen:<model>          probe the opencode.ai Zen gateway; needs
#                        OPENCODE_API_KEY; selected as opencode/<model>
#   zengo:<model>        probe the opencode.ai Zen Go gateway; needs
#                        OPENCODE_API_KEY; selected as opencode-go/<model>
#   <provider>:<model>   probe any other supported provider; needs that
#                        provider's API-key env var; selected as
#                        <provider>/<model>. Supported providers:
#                        anthropic, openai, openrouter, google (alias gemini),
#                        groq, mistral, deepseek, xai, cerebras, moonshotai
#                        (alias moonshot), github-copilot (alias copilot),
#                        opencode, opencode-go, cloudflare-workers-ai
#   <provider>/<model>   selected without probing; the caller is responsible for
#                        the provider credentials in env
#
# Env in:  MODEL (optional), PROMPT, MENTIONS, GITHUB_EVENT_PATH,
#          GITHUB_EVENT_NAME, MODELS_REVIEW, MODELS_FIX, provider credentials
#          (OPENCODE_API_KEY, CLOUDFLARE_ACCOUNT_ID, CLOUDFLARE_API_TOKEN,
#          GITHUB_TOKEN, ANTHROPIC_API_KEY, OPENAI_API_KEY, OPENROUTER_API_KEY,
#          GOOGLE_GENERATIVE_AI_API_KEY, GEMINI_API_KEY, GOOGLE_API_KEY,
#          GROQ_API_KEY, MISTRAL_API_KEY, DEEPSEEK_API_KEY, XAI_API_KEY,
#          CEREBRAS_API_KEY, MOONSHOT_API_KEY, MODEL_API_KEY,
#          FIREWORKS_API_KEY, SYNTHETIC_API_KEY), ACTION_PATH,
#          GITHUB_WORKSPACE, REVIEW_ONLY, CONSOLE_CONNECTION_ID (optional Console
#          connection ID for console-fireworks-ai models),
#          RUNNER_TEMP, OPENCODE_CONFIG_CONTENT (optional caller-provided base
#          config that the emitted config is merged over)
# Out:     $GITHUB_OUTPUT  -> model
#          $GITHUB_ENV     -> OPENCODE_CONFIG_CONTENT, OPENCODE_PROBE_CONFIG_FILE
#
# The emitted config is also written to a file so review-only mode can re-import
# this action-generated (trusted) config after caller-supplied overrides are
# unset; see run-opencode.sh.

# A run counts as a review when the event is a pull_request trigger (the
# review workflow), when the effective prompt is the bundled /review-pr
# command, or when it is a `/oc review`-style request (the mention is already
# stripped by opencode_effective_prompt).
opencode_probe_is_review() {
  local effective_prompt="${1:-}" event_name="${2:-}"
  [[ "${event_name}" == "pull_request" ]] && return 0
  [[ "${effective_prompt}" =~ ^/review-pr([[:space:]]|$) ]] && return 0
  [[ "${effective_prompt}" =~ ^review([[:space:]]|$) ]] && return 0
  return 1
}

# OpenAI-compatible probe shared by every provider exposing
# {base}/chat/completions: POST a 1-token completion and require HTTP success.
opencode_probe_openai_compat() {
  local base="${1}" key="${2}" model="${3}"
  curl -sf --max-time 15 -X POST "${base}/chat/completions" \
    -H "Authorization: Bearer ${key}" \
    -H "Content-Type: application/json" \
    -d "{\"model\":\"${model}\",\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}],\"max_tokens\":1}" \
    > /dev/null 2>&1
}

opencode_probe_cf() {
  local model="${1}"
  opencode_probe_openai_compat \
    "https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/ai/v1" \
    "${CLOUDFLARE_API_TOKEN}" "${model}"
}

opencode_probe_zen() {
  local model="${1}"
  opencode_probe_openai_compat "https://opencode.ai/zen/v1" "${OPENCODE_API_KEY}" "${model}"
}

opencode_probe_anthropic() {
  local model="${1}"
  curl -sf --max-time 15 -X POST "https://api.anthropic.com/v1/messages" \
    -H "x-api-key: ${ANTHROPIC_API_KEY}" \
    -H "anthropic-version: 2023-06-01" \
    -H "Content-Type: application/json" \
    -d "{\"model\":\"${model}\",\"max_tokens\":1,\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}]}" \
    > /dev/null 2>&1
}

opencode_probe_google() {
  local model="${1}" key="${2}"
  curl -sf --max-time 15 -X POST \
    "https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent" \
    -H "x-goog-api-key: ${key}" \
    -H "Content-Type: application/json" \
    -d '{"contents":[{"parts":[{"text":"ping"}]}]}' \
    > /dev/null 2>&1
}

# Provider table for colon-prefixed chain entries, one per line:
#   <prefix>|<provider id>|<probe spec>|<env spec>
# probe spec: an OpenAI-compatible base URL, or a bespoke kind
#   (anthropic|google). env spec: '~' separates alternatives, '+' joins
#   vars that must all be set. The bearer key for the generic probe is the
#   last '+'-joined var of the satisfied alternative.
opencode_probe_provider_table() {
  cat << 'TABLE'
cf|cloudflare-workers-ai|https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/ai/v1|CLOUDFLARE_ACCOUNT_ID+CLOUDFLARE_API_TOKEN
fireworks|fireworks-ai|https://api.fireworks.ai/inference/v1|FIREWORKS_API_KEY
fireworks-ai|fireworks-ai|https://api.fireworks.ai/inference/v1|FIREWORKS_API_KEY
synthetic|synthetic|https://api.synthetic.new/openai/v1|SYNTHETIC_API_KEY
meta|model_api|https://api.meta.ai/v1|MODEL_API_KEY
model_api|model_api|https://api.meta.ai/v1|MODEL_API_KEY
cloudflare-workers-ai|cloudflare-workers-ai|https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/ai/v1|CLOUDFLARE_ACCOUNT_ID+CLOUDFLARE_API_TOKEN
zen|opencode|https://opencode.ai/zen/v1|OPENCODE_API_KEY
opencode|opencode|https://opencode.ai/zen/v1|OPENCODE_API_KEY
zengo|opencode-go|https://opencode.ai/zen/go/v1|OPENCODE_API_KEY
opencode-go|opencode-go|https://opencode.ai/zen/go/v1|OPENCODE_API_KEY
anthropic|anthropic|anthropic|ANTHROPIC_API_KEY
claude|anthropic|anthropic|ANTHROPIC_API_KEY
google|google|google|GOOGLE_GENERATIVE_AI_API_KEY~GEMINI_API_KEY~GOOGLE_API_KEY
gemini|google|google|GOOGLE_GENERATIVE_AI_API_KEY~GEMINI_API_KEY~GOOGLE_API_KEY
openai|openai|https://api.openai.com/v1|OPENAI_API_KEY
openrouter|openrouter|https://openrouter.ai/api/v1|OPENROUTER_API_KEY
groq|groq|https://api.groq.com/openai/v1|GROQ_API_KEY
mistral|mistral|https://api.mistral.ai/v1|MISTRAL_API_KEY
deepseek|deepseek|https://api.deepseek.com|DEEPSEEK_API_KEY
xai|xai|https://api.x.ai/v1|XAI_API_KEY
cerebras|cerebras|https://api.cerebras.ai/v1|CEREBRAS_API_KEY
moonshotai|moonshotai|https://api.moonshot.ai/v1|MOONSHOT_API_KEY
moonshot|moonshotai|https://api.moonshot.ai/v1|MOONSHOT_API_KEY
copilot|github-copilot|https://api.githubcopilot.com|GITHUB_TOKEN
github-copilot|github-copilot|https://api.githubcopilot.com|GITHUB_TOKEN
TABLE
}

# Print "<provider>\t<spec>\t<envs>" for a chain-entry prefix, nothing when the
# prefix is unknown.
opencode_probe_lookup() {
  local prefix="${1}"
  opencode_probe_provider_table | awk -F'|' -v p="${prefix}" \
    '$1 == p { print $2 "\t" $3 "\t" $4; found=1; exit } END { exit !found }'
}

# True when an env spec is satisfied: at least one '~' alternative whose every
# '+'-joined var is set.
opencode_probe_env_ok() {
  local envs="${1}" alt var ok
  local -a alts vars
  IFS='~' read -r -a alts <<< "${envs}"
  for alt in "${alts[@]}"; do
    IFS='+' read -r -a vars <<< "${alt}"
    ok=0
    for var in "${vars[@]}"; do
      [[ -n "${!var:-}" ]] || {
        ok=1
        break
      }
    done
    [[ "${ok}" -eq 0 ]] && return 0
  done
  return 1
}

# Bearer key for a satisfied env spec: the last '+'-joined var of the first
# satisfied alternative (for CLOUDFLARE that is CLOUDFLARE_API_TOKEN, not the
# account id). Prints nothing when no alternative is satisfied.
opencode_probe_env_key() {
  local envs="${1}" alt var ok last
  local -a alts vars
  IFS='~' read -r -a alts <<< "${envs}"
  for alt in "${alts[@]}"; do
    IFS='+' read -r -a vars <<< "${alt}"
    ok=0
    for var in "${vars[@]}"; do
      [[ -n "${!var:-}" ]] || {
        ok=1
        break
      }
    done
    if [[ "${ok}" -eq 0 ]]; then
      last="${vars[$((${#vars[@]} - 1))]}"
      printf '%s' "${!last}"
      return 0
    fi
  done
  return 1
}

# Space-separated "provider:model" pairs that must be registered in the emitted
# config because the provider is custom or the model id is not cataloged:
# cloudflare-workers-ai (@cf/... ids), model_api (Meta Model API ids),
# fireworks-ai (such as Nexus Auto `auto`), and synthetic (`syn:` aliases).
opencode_probe_custom_models() {
  local chains="${1}" entry pair out=""
  local -a entries
  IFS=',' read -r -a entries <<< "${chains}"
  for entry in "${entries[@]}"; do
    entry="${entry#"${entry%%[![:space:]]*}"}"
    entry="${entry%"${entry##*[![:space:]]}"}"
    case "${entry}" in
      cf:* | cloudflare-workers-ai:*) pair="cloudflare-workers-ai:${entry#*:}" ;;
      cloudflare-workers-ai/*) pair="cloudflare-workers-ai:${entry#*/}" ;;
      fireworks:* | fireworks-ai:*) pair="fireworks-ai:${entry#*:}" ;;
      fireworks-ai/*) pair="fireworks-ai:${entry#*/}" ;;
      synthetic:*) pair="synthetic:${entry#*:}" ;;
      synthetic/*) pair="synthetic:${entry#*/}" ;;
      meta:* | model_api:*) pair="model_api:${entry#*:}" ;;
      model_api/*) pair="model_api:${entry#*/}" ;;
      *) continue ;;
    esac
    case " ${out} " in
      *" ${pair} "*) ;;
      *) out+="${out:+ }${pair}" ;;
    esac
  done
  printf '%s' "${out}"
}

# Instruction entries for the emitted config. A repository that ships its own
# .opencode/github-commands.md wins; otherwise the bundled runbook is referenced
# by absolute path so nothing is written into the workspace (an injected file
# could otherwise end up committed by the agent). "github-commands.md" is
# always included alongside the bundled runbook: in review-only mode relative
# instructions resolve under the installed global config dir, where the bundled
# runbook is placed. With use-bundled-toolkit disabled, only a repository's own
# runbook is referenced.
opencode_probe_instructions() {
  local workspace="${1:-}" action_path="${2:-}" bundled_toolkit="${3:-true}"
  if [[ -n "${workspace}" && -f "${workspace}/.opencode/github-commands.md" ]]; then
    printf '.opencode/github-commands.md'
    [[ "${bundled_toolkit}" == "true" ]] && printf ' github-commands.md'
    printf '\n'
  elif [[ "${bundled_toolkit}" == "true" ]]; then
    printf '%s/.opencode/github-commands.md github-commands.md\n' "${action_path}"
  else
    printf '\n'
  fi
}

# Emit the inline config shared by every selection: context7 MCP, the GitHub
# command runbook instructions, and custom provider/model registrations
# (cloudflare-workers-ai, Meta model_api, fireworks-ai, and synthetic ids).
# Caller-provided
# OPENCODE_CONFIG_CONTENT is
# used as a merge base when present, except for isolated (REVIEW_ONLY) reviews,
# which ignore it.
opencode_emit_config() {
  local model="${1}" custom_models="${2:-}" instructions="${3}"
  local base="${OPENCODE_CONFIG_CONTENT:-"{}"}" console_provider='null'
  local console_connection='' bundle_json
  # Isolated reviews re-import this config, so it must never carry caller
  # configuration: start from an empty base and use only action-generated
  # settings (plus the validated console-connection-id).
  if [[ "${REVIEW_ONLY:-false}" == "true" ]]; then
    base='{}'
  fi
  if [[ "${model}" == console-fireworks-ai/* ]]; then
    console_connection="${CONSOLE_CONNECTION_ID:-}"
    # The connection ID selects the Console endpoint. Accept only the ID shape
    # and build the URL under a fixed prefix so it cannot redirect the key.
    if [[ -n "${console_connection}" && ! "${console_connection}" =~ ^conn_[A-Za-z0-9]{1,64}$ ]]; then
      echo "::error::console-connection-id must be an OpenCode Console connection ID such as conn_XXXXXXXX." >&2
      return 1
    fi
    # Read the trusted bundle so the selected provider is available even when
    # project config is disabled or the runner has an older installed config.
    # shellcheck disable=SC2153 # ACTION_PATH is provided by the action environment
    # A model the bundle does not declare is not an error: the caller may have
    # registered it in OPENCODE_CONFIG_CONTENT, so emit no bundled override.
    bundle_json="$(opencode_jsonc_to_json < "${ACTION_PATH}/.opencode/opencode.jsonc")" || return 1
    if [[ -z "${bundle_json//[[:space:]]/}" ]]; then
      echo "::error::The bundled OpenCode configuration is empty." >&2
      return 1
    fi
    console_provider="$(jq -c --arg id "${model#*/}" '
      .provider["console-fireworks-ai"] | select(.models[$id] != null)' <<< "${bundle_json}")" || return 1
    [[ -n "${console_provider}" ]] || console_provider='null'
  fi
  jq -n \
    --arg model "${model}" \
    --arg custom "${custom_models}" \
    --arg instructions "${instructions}" \
    --argjson console_provider "${console_provider}" \
    --arg console_connection "${console_connection}" \
    --argjson base "${base}" '
    ($instructions | split(" ") | map(select(length > 0))) as $instr
    | ($custom | split(" ") | map(select(length > 0))
      | map(split(":") | {provider: .[0], model: (.[1:] | join(":"))})) as $pairs
    | (reduce $pairs[] as $p ({};
        .[$p.provider].models[$p.model] =
          (if $p.provider == "model_api" then
            (if $p.model | startswith("muse-ember") then
              {name: "Muse Ember", limit: {context: 1048576, output: 524288}}
            elif $p.model | startswith("muse-spark") then
              {name: "Muse Spark", limit: {context: 1048576, output: 131072}}
            else {name: $p.model, limit: {context: 1048576, output: 131072}} end)
          elif $p.provider == "fireworks-ai" then
            (if $p.model == "auto" then
              {name: "Nexus Auto", variants: {}}
            else {name: $p.model} end)
          elif $p.provider == "synthetic" then
            (if $p.model == "syn:large:text" then
              {name: "syn:large:text", limit: {context: 524288, output: 65536}, modalities: {input: ["text", "image"], output: ["text"]}}
            elif $p.model == "syn:small:vision" then
              {name: "syn:small:vision", limit: {context: 1024000, output: 65536}, modalities: {input: ["text", "image"], output: ["text"]}}
            else {name: $p.model} end)
          else {name: $p.model} end))) as $custom_models
    | ($custom_models
      | if .["model_api"] then
          .["model_api"] = ({
            "npm": "@ai-sdk/openai-compatible",
            "name": "Meta Model API",
            "options": ({
              "baseURL": "https://api.meta.ai/v1"
            } + (if ($ENV.MODEL_API_KEY // "") != "" then
              {"apiKey": "{env:MODEL_API_KEY}"}
            else {} end))
          } + .["model_api"])
        else . end
      | if .["fireworks-ai"] then
          .["fireworks-ai"] = ({
            "npm": "@ai-sdk/openai-compatible",
            "name": "Fireworks AI",
            "options": ({
              "baseURL": "https://api.fireworks.ai/inference/v1"
            } + (if ($ENV.FIREWORKS_API_KEY // "") != "" then
              {"apiKey": "{env:FIREWORKS_API_KEY}"}
            else {} end))
          } + .["fireworks-ai"])
        else . end
      | if .["synthetic"] then
          .["synthetic"] = ({
            "npm": "@ai-sdk/openai-compatible",
            "name": "Synthetic",
            "options": ({
              "baseURL": "https://api.synthetic.new/openai/v1"
            } + (if ($ENV.SYNTHETIC_API_KEY // "") != "" then
              {"apiKey": "{env:SYNTHETIC_API_KEY}"}
            else {} end))
          } + .["synthetic"])
        else . end) as $registered_models
    | ({
        "mcp": {
          "context7": {
            "type": "remote",
            "url": "https://mcp.context7.com/mcp",
            "oauth": false,
            "headers": { "CONTEXT7_API_KEY": "{env:CONTEXT7_API_KEY}" },
            "enabled": true
          }
        },
        "model": $model
      }
      | if ($registered_models | length) > 0 then
          .provider = $registered_models
        else . end) as $emitted
    | ($base * $emitted)
    | if ($ENV.FIREWORKS_API_KEY // "") == "" and (.provider["fireworks-ai"].options? != null) then
        del(.provider["fireworks-ai"].options.apiKey)
      else . end
    | if ($ENV.SYNTHETIC_API_KEY // "") == "" and (.provider["synthetic"].options? != null) then
        del(.provider["synthetic"].options.apiKey)
      else . end
    | if $console_provider != null then
        # Bundled definition supplies defaults; explicit caller settings win.
        .provider["console-fireworks-ai"] =
          ($console_provider * (.provider["console-fireworks-ai"] // {}))
      else . end
    | if $console_connection != "" then
        .provider["console-fireworks-ai"].options.baseURL =
          "https://opencode.ai/inference/custom/" + $console_connection
      else . end
    | .instructions = ((($base.instructions // []) + $instr) + $instr | unique)
    | . + { "$schema": "https://opencode.ai/config.json" }'
}

_opencode_probe_choose() {
  local model="${1}" custom_models="${2:-}" instructions config_json probe_file
  instructions="$(opencode_probe_instructions \
    "${GITHUB_WORKSPACE:-}" "${ACTION_PATH:-}" "${USE_BUNDLED_TOOLKIT:-true}")"
  config_json="$(opencode_emit_config "${model}" "${custom_models}" "${instructions}")" || {
    echo "::error::Failed to render OpenCode config for model '${model}'."
    exit 1
  }
  probe_file="${RUNNER_TEMP:-$(mktemp -d)}/opencode-probe-config.json"
  printf '%s\n' "${config_json}" > "${probe_file}"
  {
    printf 'model=%s\n' "${model}"
  } >> "${GITHUB_OUTPUT}"
  {
    printf 'OPENCODE_CONFIG_CONTENT<<EOF\n'
    printf '%s\n' "${config_json}"
    printf 'EOF\n'
    printf 'OPENCODE_PROBE_CONFIG_FILE=%s\n' "${probe_file}"
  } >> "${GITHUB_ENV}"
  echo "::notice::Selected model ${model}"
  exit 0
}

# Print the API key stored for a provider id in the OpenCode auth.json
# (installed from OPENCODE_AUTH_JSON), for entries whose credential is a single
# API key (type "api"). OAuth entries are not API keys and are not probed here.
# Returns nonzero when no such key exists.
opencode_probe_auth_key() {
  local provider="${1}" file key
  file="${XDG_DATA_HOME:-${HOME}/.local/share}/opencode/auth.json"
  [[ -f "${file}" ]] || return 1
  key="$(jq -r --arg p "${provider}" '.[$p] | select(type == "object" and .type == "api") | (.key // empty)' "${file}" 2> /dev/null)" || return 1
  [[ -n "${key}" ]] || return 1
  printf '%s' "${key}"
}

# Probe one colon-prefixed chain entry. Prints the selected provider/model on
# stdout on success; warnings go to stderr. Returns nonzero when the prefix is
# unknown, credentials are missing, or the endpoint probe fails.
opencode_probe_entry() {
  local entry="${1}" prefix model row provider spec envs key auth_key
  prefix="${entry%%:*}"
  model="${entry#*:}"
  row="$(opencode_probe_lookup "${prefix}")" || {
    echo "::warning::Unrecognized provider prefix '${prefix}:' - skipping" >&2
    return 1
  }
  provider="${row%%$'\t'*}"
  spec="$(cut -f2 <<< "${row}")"
  envs="$(cut -f3 <<< "${row}")"
  auth_key=""
  if ! opencode_probe_env_ok "${envs}"; then
    # Fall back to a single-key credential from OPENCODE_AUTH_JSON. Entries that
    # need several variables (for example Cloudflare) still require env vars.
    if [[ "${envs}" == *+* ]] || ! auth_key="$(opencode_probe_auth_key "${provider}")"; then
      echo "::warning::Skipping ${entry} - credentials not set (${envs//~/ or })" >&2
      return 1
    fi
  fi
  case "${spec}" in
    anthropic)
      ANTHROPIC_API_KEY="${auth_key:-${ANTHROPIC_API_KEY:-}}" opencode_probe_anthropic "${model}"
      ;;
    google)
      key="${auth_key:-$(opencode_probe_env_key "${envs}")}"
      opencode_probe_google "${model}" "${key}"
      ;;
    *)
      key="${auth_key:-$(opencode_probe_env_key "${envs}")}"
      if [[ "${spec}" == *'$'* ]]; then eval "spec=\"${spec}\""; fi
      opencode_probe_openai_compat "${spec}" "${key}" "${model}"
      ;;
  esac || {
    echo "::warning::${entry} unavailable - trying next" >&2
    return 1
  }
  printf '%s/%s' "${provider}" "${model}"
}

_opencode_probe_main() {
  local script_dir chain_kind chain entries entry model custom_models selected
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

  # shellcheck source=scripts/opencode-action-lib.sh
  source "${script_dir}/opencode-action-lib.sh"

  custom_models="$(opencode_probe_custom_models "${MODELS_REVIEW:-},${MODELS_FIX:-}")"

  if [[ -n "${MODEL:-}" ]]; then
    if [[ "${MODEL}" != */* ]]; then
      echo "::error::Invalid model '${MODEL}'. Model must be in the format 'provider/model'."
      exit 1
    fi
    # Register explicit cloudflare-workers-ai, model_api, fireworks-ai, and
    # synthetic ids on their provider even when they are not part of a probe chain.
    case "${MODEL}" in
      cloudflare-workers-ai/* | model_api/* | fireworks-ai/* | synthetic/*)
        model="${MODEL%%/*}:${MODEL#*/}"
        case " ${custom_models} " in
          *" ${model} "*) ;;
          *) custom_models+="${custom_models:+ }${model}" ;;
        esac
        ;;
    esac
    echo "::notice::Using explicit model ${MODEL} (probing skipped)"
    _opencode_probe_choose "${MODEL}" "${custom_models}"
  fi

  opencode_effective_prompt "${PROMPT:-}" "${MENTIONS:-}" "${GITHUB_EVENT_PATH:-}"
  if opencode_probe_is_review "${OPENCODE_EFFECTIVE_PROMPT:-}" "${GITHUB_EVENT_NAME:-}"; then
    chain_kind="review"
    chain="${MODELS_REVIEW:-}"
  else
    chain_kind="fix"
    chain="${MODELS_FIX:-}"
  fi
  if [[ -z "${chain}" ]]; then
    echo "::error::No model configured. Set the 'model' input or a 'models-${chain_kind}' probe chain."
    exit 1
  fi
  echo "::notice::Probing ${chain_kind} chain: ${chain}"

  IFS=',' read -r -a entries <<< "${chain}"
  for entry in "${entries[@]}"; do
    entry="${entry#"${entry%%[![:space:]]*}"}"
    entry="${entry%"${entry##*[![:space:]]}"}"
    [[ -n "${entry}" ]] || continue
    # A colon-prefixed entry has the form <prefix>:<model> where the prefix
    # itself never contains '/'; a bare provider/model stays trusted even when
    # the model id contains ':' (e.g. openrouter's ':free' suffixes).
    if [[ "${entry}" == *:* && "${entry%%:*}" != */* ]]; then
      if selected="$(opencode_probe_entry "${entry}")"; then
        _opencode_probe_choose "${selected}" "${custom_models}"
      fi
    elif [[ "${entry}" == */* ]]; then
      echo "::notice::${entry} is selected without probing"
      _opencode_probe_choose "${entry}" "${custom_models}"
    else
      echo "::warning::Unrecognized chain entry '${entry}' - expected <prefix>:<model> or <provider>/<model>"
    fi
  done

  echo "::error::No model in the ${chain_kind} chain was reachable. Set the 'model' input to select one explicitly."
  exit 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  _opencode_probe_main
fi

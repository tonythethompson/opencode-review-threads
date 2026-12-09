#!/usr/bin/env bash
# Install OpenCode credentials from OPENCODE_AUTH_JSON into the runner's
# OpenCode data directory as auth.json (the file `opencode auth login` writes).
#
# Inputs: OPENCODE_AUTH_JSON  optional; JSON object of provider credentials.
#                             Empty or unset is a no-op.
#         XDG_DATA_HOME, HOME locate the data directory.
# The value is never echoed. Invalid JSON fails the step without printing it.
set -euo pipefail

auth_json="${OPENCODE_AUTH_JSON:-}"
if [[ -z "${auth_json}" ]]; then
  exit 0
fi

if ! printf '%s' "${auth_json}" | jq -e 'type == "object"' > /dev/null 2>&1; then
  echo "::error::OPENCODE_AUTH_JSON must be a JSON object of provider credentials (value not shown)" >&2
  exit 1
fi

data_dir="${XDG_DATA_HOME:-${HOME}/.local/share}/opencode"
mkdir -p "${data_dir}"
chmod 700 "${data_dir}"
(
  umask 077
  printf '%s\n' "${auth_json}" > "${data_dir}/auth.json"
)
chmod 600 "${data_dir}/auth.json"
echo "Installed OpenCode credentials from OPENCODE_AUTH_JSON"

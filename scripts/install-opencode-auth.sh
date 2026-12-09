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

if ! printf '%s' "${auth_json}" | jq -s -e 'length == 1 and (.[0] | type == "object")' > /dev/null 2>&1; then
  echo "::error::OPENCODE_AUTH_JSON must be a single JSON object of provider credentials (value not shown)" >&2
  exit 1
fi

data_dir="${XDG_DATA_HOME:-${HOME}/.local/share}/opencode"
dest="${data_dir}/auth.json"

# Fail closed on symlinked state (reused self-hosted runners): never write the
# credential through a link that could redirect it or truncate another file.
if [[ -L "${data_dir}" || -L "${dest}" ]]; then
  echo "::error::Refusing to write OpenCode credentials: '${data_dir}' or its auth.json is a symlink" >&2
  exit 1
fi
mkdir -p "${data_dir}"
if [[ -L "${data_dir}" || ! -d "${data_dir}" ]]; then
  echo "::error::Refusing to write OpenCode credentials: '${data_dir}' is not a plain directory" >&2
  exit 1
fi
chmod 700 "${data_dir}"

tmp="$(umask 077 && mktemp "${data_dir}/.auth.json.XXXXXX")"
trap 'rm -f "${tmp}"' EXIT
printf '%s\n' "${auth_json}" > "${tmp}"
chmod 600 "${tmp}"
mv -f "${tmp}" "${dest}"
trap - EXIT
echo "Installed OpenCode credentials from OPENCODE_AUTH_JSON"

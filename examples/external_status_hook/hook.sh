#!/usr/bin/env bash

# --- begin runfiles.bash initialization v3 ---
set -uo pipefail; set +e; f=bazel_tools/tools/bash/runfiles/runfiles.bash
# shellcheck disable=SC1090
source "${RUNFILES_DIR:-/dev/null}/$f" 2>/dev/null || \
  source "$(grep -sm1 "^$f " "${RUNFILES_MANIFEST_FILE:-/dev/null}" | cut -f2- -d' ')" 2>/dev/null || \
  source "$0.runfiles/$f" 2>/dev/null || \
  source "$(grep -sm1 "^$f " "$0.runfiles_manifest" | cut -f2- -d' ')" 2>/dev/null || \
  source "$(grep -sm1 "^$f " "$0.exe.runfiles_manifest" | cut -f2- -d' ')" 2>/dev/null || \
  { echo>&2 "ERROR: cannot find $f"; exit 1; }; f=; set -e
# --- end runfiles.bash initialization v3 ---

data_file="$(rlocation external_status_hook/ext_data.txt)"
if [[ -z "$data_file" || ! -f "$data_file" ]]; then
  echo "ERROR: could not resolve external_status_hook/ext_data.txt" >&2
  exit 1
fi

echo "ext_hook_data=$(cat "$data_file")"
echo "ext_hook_name=${BAZEL_ENV_NAME}"
echo "ext_hook_label=${BAZEL_ENV_LABEL}"
echo "ext_hook_dir=${BAZEL_ENV_DIR}"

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

if [[ -n "${HOOK_MARKER_FILE:-}" ]]; then
  echo "ran" >> "$HOOK_MARKER_FILE"
fi

if [[ -n "${HOOK_EXIT_CODE:-}" ]]; then
  echo "hook_exiting=${HOOK_EXIT_CODE}"
  exit "$HOOK_EXIT_CODE"
fi

data_via_apparent="$(rlocation _main/status_hook_data.txt)"
if [[ -z "$data_via_apparent" || ! -f "$data_via_apparent" ]]; then
  echo "ERROR: could not resolve _main/status_hook_data.txt" >&2
  exit 1
fi

data_via_arg=""
if [[ $# -ge 2 ]]; then
  data_via_arg="$(rlocation "$2")"
  if [[ -z "$data_via_arg" || ! -f "$data_via_arg" ]]; then
    echo "ERROR: could not resolve arg rlocationpath '$2'" >&2
    exit 1
  fi
fi

marker_on_path=false
if type "$BAZEL_ENV_MARKER" >/dev/null 2>&1; then
  marker_on_path=true
fi

echo "hook_data=$(cat "$data_via_apparent")"
if [[ -n "$data_via_arg" ]]; then
  echo "hook_arg_data=$(cat "$data_via_arg")"
fi
echo "hook_args=$*"
echo "hook_env=${HOOK_CUSTOM_ENV:-}"
echo "hook_name=${BAZEL_ENV_NAME}"
echo "hook_label=${BAZEL_ENV_LABEL}"
echo "hook_dir=${BAZEL_ENV_DIR}"
echo "hook_symlink_path=${BAZEL_ENV_SYMLINK_PATH}"
echo "hook_marker_on_path=${marker_on_path}"
echo "hook_pwd=${PWD}"

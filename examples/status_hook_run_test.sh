#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
workspace_dir="$(pwd -P)"
flags=("$@")

assert_contains() {
  echo "$2" | grep -sqF -- "$1" || {
    echo "Expected to find '$1' in:"
    echo "$2"
    exit 1
  }
}

# Python py_binary hook (rules_python's Unix launcher requires a runfiles tree).
py_out="$(bazelisk run ${flags[@]+"${flags[@]}"} //:py_hook_env)"
assert_contains "py_hook_data=root_hook_payload_ok" "$py_out"
assert_contains "py_hook_name=py_hook_env" "$py_out"
assert_contains "py_hook_label=//:py_hook_env" "$py_out"
assert_contains "py_hook_dir=$workspace_dir/.py_hook_env" "$py_out"
assert_contains "Tools available in PATH:" "$py_out"

# Root and external-module shell hooks under real --noenable_runfiles.
hook_out="$(bazelisk run ${flags[@]+"${flags[@]}"} --noenable_runfiles //:hook_env)"
test ! -e bazel-out/bazel_env-opt/bin/hook_env.sh.runfiles/bazel_tools/tools/bash/runfiles/runfiles.bash
assert_contains "hook_data=root_hook_payload_ok" "$hook_out"
assert_contains "hook_arg_data=root_hook_payload_ok" "$hook_out"
assert_contains "hook_name=hook_env" "$hook_out"
assert_contains "hook_label=//:hook_env" "$hook_out"
assert_contains "hook_dir=$workspace_dir/.hook_env" "$hook_out"
assert_contains "hook_symlink_path=.hook_env" "$hook_out"
assert_contains "Tools available in PATH:" "$hook_out"

set +e
fail_out="$(HOOK_EXIT_CODE=42 bazelisk run ${flags[@]+"${flags[@]}"} --noenable_runfiles //:hook_env 2>&1)"
fail_rc=$?
set -e
test "$fail_rc" -eq 42
assert_contains "hook_exiting=42" "$fail_out"
if echo "$fail_out" | grep -qF "Tools available in PATH:"; then
  echo "Tools list should not be printed when status_hook exits non-zero:"
  echo "$fail_out"
  exit 1
fi

ext_out="$(bazelisk run ${flags[@]+"${flags[@]}"} --noenable_runfiles //:ext_hook_env)"
test ! -e bazel-out/bazel_env-opt/bin/ext_hook_env.sh.runfiles/bazel_tools/tools/bash/runfiles/runfiles.bash
assert_contains "ext_hook_data=external_hook_payload_ok" "$ext_out"
assert_contains "ext_hook_name=ext_hook_env" "$ext_out"
assert_contains "ext_hook_label=//:ext_hook_env" "$ext_out"
assert_contains "ext_hook_dir=$workspace_dir/.ext_hook_env" "$ext_out"
assert_contains "Tools available in PATH:" "$ext_out"

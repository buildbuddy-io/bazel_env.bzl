#!/usr/bin/env bash

set -euo pipefail

build_workspace_directory="$(dirname "$(readlink -f MODULE.bazel)")"

# Run a command with a minimal PATH including the bazel_env and assert its
# output, possibly with wildcards.
function assert_cmd_output() {
  local -r cmd="$1"
  local -r expected_first_line="$2"
  local -r extra_path="${3:-}"
  local -r no_bazel_check="${4:-}"

  local -r bazel_env="${BAZEL_ENV_BIN_DIR:-$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/bin}"
  local -r fake_bazel_marker_file=$(mktemp)
  # The env var is no longer defined when the trap runs, so expand it early.
  # shellcheck disable=SC2064
  trap "rm '$fake_bazel_marker_file'" EXIT
  if ! full_output="$(env \
      -u TEST_SRCDIR \
      -u RUNFILES_DIR \
      -u RUNFILES_MANIFEST_FILE \
      FAKE_BAZEL_MARKER_FILE="$fake_bazel_marker_file" \
      BAZEL=./fake_bazel.sh \
      PATH="$bazel_env:/bin:/usr/bin$extra_path" \
      $cmd 2>&1)"; then
    echo "Command $cmd failed:"
    echo "$full_output"
    exit 1
  fi

  local -r actual_first_line="$(echo "$full_output" | head -n 1)"
  # Allow for wildcard matching and print a diff if the output doesn't match.
  # shellcheck disable=SC2053
  if [[ $actual_first_line == $expected_first_line ]]; then
    return
  fi
  diff <(echo "$expected_first_line") <(echo "$actual_first_line") || exit 1
}

function assert_contains() {
  local -r pattern="$1"
  local -r content="$2"

  echo "$content" | grep -sqF -- "$pattern" || {
    echo "Expected to find '$pattern' in:"
    echo "$content"
    exit 1
  }
}

#### Status script ####

# Verify the print-path subcommand works even without direnv.
print_path_out=$(PATH="/bin:/usr/bin" \
BUILD_WORKSPACE_DIRECTORY="$build_workspace_directory" \
  ./bazel_env.sh print-path) || {
    echo "print-path failed with output:"
    echo "$print_path_out"
    exit 1
  }
if [[ "$print_path_out" != "$build_workspace_directory/.bazel_env/bin" ]]; then
  echo "print-path output did not match the expected path:"
  echo "  $print_path_out"
  echo "Expected:"
  echo "  $build_workspace_directory/.bazel_env/bin"
  exit 1
fi
# print-path creates the symlink itself, so the printed path always exists.
if [[ ! -d "$print_path_out" ]]; then
  echo "print-path output is not a directory: $print_path_out"
  exit 1
fi

# Verify the update-symlink subcommand prints nothing.
update_symlink_out=$(PATH="/bin:/usr/bin" \
BUILD_WORKSPACE_DIRECTORY="$build_workspace_directory" \
  ./bazel_env.sh update-symlink 2>&1) || {
    echo "update-symlink failed with output:"
    echo "$update_symlink_out"
    exit 1
  }
if [[ -n "$update_symlink_out" ]]; then
  echo "update-symlink printed unexpected output: $update_symlink_out"
  exit 1
fi

# Place a fake direnv tool on the PATH.
tmpdir=$(mktemp -d 2>/dev/null || mktemp -d -t 'tmpdir')
trap 'rm -rf "$tmpdir"' EXIT
touch "$tmpdir/direnv"
chmod +x "$tmpdir/direnv"

# Imitate a bazel run environment for the status script.
status_out=$(PATH="$tmpdir:$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/bin:/bin:/usr/bin" \
BUILD_WORKSPACE_DIRECTORY="$build_workspace_directory" \
  ./bazel_env.sh) || {
    echo "Status script failed with output:"
    echo "$status_out"
    exit 1
  }

# Verify that the symlink exists in the package of the bazel_env target and
# resolves to the physical location of the bazel_env output directory.
if [[ ! -L "$build_workspace_directory/.bazel_env" ]]; then
  echo "Error: .bazel_env symlink was not created in the package directory"
  exit 1
fi
actual_target="$(cd "$build_workspace_directory/.bazel_env" && pwd -P)"
expected_target="$(cd "$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env" && pwd -P)"
if [[ "$actual_target" != "$expected_target" ]]; then
  echo "Error: .bazel_env symlink resolves to '$actual_target', expected '$expected_target'"
  exit 1
fi

# shellcheck disable=SC2016
function expected_output {
  local -r sep="$1"
  if [ "$2" = true ]; then
    local -r toolchain_type_toolchains="  * go:                .bazel_env/toolchains/go
"
  else
    local -r toolchain_type_toolchains=""
  fi
  printf '%s' "
====== bazel_env ======

✅ direnv is installed
✅ direnv added ./.bazel_env/bin to PATH

Tools available in PATH:
  * bazel-cc:    \$(CC)
  * buildifier:  @buildifier_prebuilt//:buildifier
  * buildozer:   @@buildozer${sep}${sep}buildozer_binary${sep}buildozer_binary//:buildozer.exe
  * go:          @rules_go//go
  * jar:         \$(JAVABASE)/bin/jar
  * java:        \$(JAVA)
  * jq:          :jq
  * node:        \$(NODE_PATH)
  * pnpm:        @pnpm
  * python:      \$(PYTHON3)
  * python_tool: :python_tool
  * cargo:       @rules_rust//tools/upstream_wrapper:cargo
  * echo_tool:   :echo_tool_bin
  * loc_tool:    :loc_tool_bin
  * rustc:       @rules_rust//tools/upstream_wrapper:rustc
  * rustfmt:     @rules_rust//tools/upstream_wrapper:rustfmt
  * ibazel:      @@rules_multitool${sep}${sep}multitool${sep}multitool//tools/ibazel:ibazel
  * terraform:   @@rules_multitool${sep}${sep}multitool${sep}multitool//tools/terraform:terraform

ℹ️  The bin directory is also reachable at bazel-out/bazel_env-opt/bin/bazel_env/bin relative to the workspace root.

Toolchains available at stable relative paths:
  * cc_toolchain:      .bazel_env/toolchains/cc_toolchain
  * jdk:               .bazel_env/toolchains/jdk
  * python:            .bazel_env/toolchains/python
  * nodejs:            .bazel_env/toolchains/nodejs
  * rust:              .bazel_env/toolchains/rust
  * rules_python_docs: .bazel_env/toolchains/rules_python_docs
${toolchain_type_toolchains}
⚠️  Remember to run 'hash -r' in bash to update the locations of binaries on the PATH.
"
}

diff <(expected_output "$BAZEL_REPO_NAME_SEPARATOR" "$TOOLCHAIN_TYPES_SUPPORTED") <(echo "$status_out") || exit 1

# The shell should also be detected without a working ps, e.g. in minimal containers. The fallback
# relies on procfs, which is only available on Linux.
if [[ "$(uname)" == Linux ]]; then
  printf '#!/bin/sh\nexit 127\n' > "$tmpdir/ps"
  chmod +x "$tmpdir/ps"
  status_out=$(PATH="$tmpdir:$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/bin:/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$build_workspace_directory" \
    ./bazel_env.sh) || {
      echo "Status script without ps failed with output:"
      echo "$status_out"
      exit 1
    }
  rm "$tmpdir/ps"
  diff <(expected_output "$BAZEL_REPO_NAME_SEPARATOR" "$TOOLCHAIN_TYPES_SUPPORTED") <(echo "$status_out") || exit 1
fi

#### Non-root package instructions ####

# The setup instructions anchor at the workspace-root .envrc file and prefix
# all paths with the package of the bazel_env target. An empty temporary
# workspace serves as BUILD_WORKSPACE_DIRECTORY so that the check for an
# existing .envrc file does not suppress the instructions.
nested_ws=$(mktemp -d 2>/dev/null || mktemp -d -t 'nested_ws')
trap 'rm -rf "$nested_ws"' EXIT
mkdir -p "$nested_ws/nested"
if nested_out=$(PATH="$tmpdir:/bin:/usr/bin" \
BUILD_WORKSPACE_DIRECTORY="$nested_ws" \
  ./nested/nested_env.sh 2>&1); then
  echo "Expected the nested status script to fail without the marker tool on PATH:"
  echo "$nested_out"
  exit 1
fi
assert_contains "Create a .envrc file next to your MODULE.bazel file" "$nested_out"
assert_contains "watch_file nested/.nested_env/bin" "$nested_out"
assert_contains "PATH_add nested/.nested_env/bin" "$nested_out"
if [[ ! -L "$nested_ws/nested/.nested_env" ]]; then
  echo "Error: .nested_env symlink was not created in the nested package directory"
  exit 1
fi

#### .envrc consistency ####

# The checked-in .envrc file matches the snippet the status script emits for
# the root-package target, so the two cannot drift apart. An empty temporary
# workspace serves as BUILD_WORKSPACE_DIRECTORY so that the instructions are
# printed.
envrc_ws=$(mktemp -d 2>/dev/null || mktemp -d -t 'envrc_ws')
trap 'rm -rf "$envrc_ws"' EXIT
if envrc_instructions=$(PATH="$tmpdir:/bin:/usr/bin" \
BUILD_WORKSPACE_DIRECTORY="$envrc_ws" \
  ./bazel_env.sh 2>&1); then
  echo "Expected the status script to fail without the marker tool on PATH:"
  echo "$envrc_instructions"
  exit 1
fi
while IFS= read -r envrc_line; do
  [[ -z "$envrc_line" ]] && continue
  assert_contains "$envrc_line" "$envrc_instructions"
done < "$build_workspace_directory/.envrc"

#### Tools ####

# Ensure repeated test configurations begin with the same auto-rebuild state.
rm -f "$build_workspace_directory/bazel_env.lock"

# The assertions in this section invoke tools through the bazel-out path style
# of the bin directory; together with the "Tools via the package-scoped
# symlink" section, both supported path styles are exercised.

# First call to any bazel_env tool will trigger rebuild
assert_cmd_output "bazel-cc --version" "Detected changes in watched files, rebuilding bazel_env..."
assert_cmd_output "bazel-cc --version" "@(*gcc*|*clang*)"
assert_cmd_output "buildifier --version" "buildifier version: 7.3.1 "
assert_cmd_output "buildozer --version" "buildozer version: 7.1.2 "
case "$(arch)" in
  i386|x86_64) goarch="amd64";;
  *) goarch="$(arch)";;
esac
assert_cmd_output "go version" "go version go1.21.13 $(uname|tr '[:upper:]' '[:lower:]')/$goarch"
# The exact remote JDK version depends on the resolved version of rules_java, which differs between
# Bazel versions (Bazel@HEAD requires rules_java 10+, which doesn't support Bazel 7). Expect the
# version of the JDK provided by the toolchain, which is verified to be a JDK 17 below.
jdk_toolchain_java="$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/toolchains/jdk/bin/java"
jdk_version_line="$("$jdk_toolchain_java" --version)"
jdk_version_line="${jdk_version_line%%$'\n'*}"
jdk_version="$(echo "$jdk_version_line" | cut -d' ' -f2)"
assert_cmd_output "jar --version" "jar $jdk_version"
assert_cmd_output "java --version" "$jdk_version_line"
assert_cmd_output "jq --version" "jq-1.7"
assert_cmd_output "node --version" "v16.18.1"
assert_cmd_output "pnpm --version" "8.6.7"
assert_cmd_output "python --version" "Python 3.11.8"
# Bazel's Python launcher requires a system installation of python3.
# python_tool has its own watch_files, so first call triggers rebuild.
assert_cmd_output "python_tool" "Detected changes in watched files, rebuilding bazel_env..." ":$(dirname "$(which python3)")"
assert_cmd_output "python_tool" "python_tool version 0.0.1" ":$(dirname "$(which python3)")"
assert_cmd_output "cargo --version" "cargo 1.80.0 (376290515 2024-07-16)"
assert_cmd_output "rustc --version" "rustc 1.80.0 (051478957 2024-07-21)"
assert_cmd_output "rustfmt --version" "rustfmt 1.7.0-stable (0514789* 2024-07-21)"
assert_cmd_output "ibazel" "iBazel - Version v0.25.3"
assert_cmd_output "terraform --version" "Terraform v1.9.3"

#### Tools via the package-scoped symlink ####

# The launchers are also reachable through the package-scoped symlink and
# behave identically to the bazel-out path style. Together with the section
# above, both supported path styles are exercised.
BAZEL_ENV_BIN_DIR="$build_workspace_directory/.bazel_env/bin"
assert_cmd_output "buildifier --version" "buildifier version: 7.3.1 "
assert_cmd_output "loc_tool" "found: *location_test_data*"
assert_cmd_output "python_tool" "python_tool version 0.0.1" ":$(dirname "$(which python3)")"
unset BAZEL_ENV_BIN_DIR

#### Binary args and env forwarding ####

if [ "$SH_BINARY_EMITS_RUN_ENVIRONMENT_INFO" = false ]; then
  echo "Skipping env var forwarding test since native sh_binary doesn't emit RunEnvironmentInfo."
else
  # Verify that the args attribute is forwarded before user args.
  assert_cmd_output "echo_tool --user-arg" "TOOL_VAR=from_env args=--default-arg --user-arg"
  # Verify that without extra user args, only the default args are passed.
  assert_cmd_output "echo_tool" "TOOL_VAR=from_env args=--default-arg"
fi
# Verify that $(rlocationpath) in args is expanded and the file is accessible via RUNFILES_DIR.
assert_cmd_output "loc_tool" "found: *location_test_data*"

#### Toolchains ####

[[ -d "$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/toolchains/cc_toolchain" ]]
if [ "$TOOLCHAIN_TYPES_SUPPORTED" = true ]; then
  assert_cmd_output "$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/toolchains/go/bin/go version" "go version go1.21.13 $(uname|tr '[:upper:]' '[:lower:]')/$goarch"
fi
assert_cmd_output "$jdk_toolchain_java --version" "openjdk 17.0.* LTS"
assert_cmd_output "$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/toolchains/python/bin/python3 --version" "Python 3.11.8"
assert_cmd_output "$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/toolchains/rust/bin/cargo --version" "cargo 1.80.0 (376290515 2024-07-16)"
assert_cmd_output "$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/toolchains/rust/bin/rustc --version" "rustc 1.80.0 (051478957 2024-07-21)"
[[ -f "$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/toolchains/rules_python_docs/extending.md" ]]

#### Running from outside workspace ####

# Test that tools work when run from a directory outside the Bazel workspace.
# This verifies that watch_dirs/watch_files are resolved relative to the source
# workspace (derived from the script path) rather than the current directory.

external_tmpdir=$(mktemp -d 2>/dev/null || mktemp -d -t 'external_tmpdir')
trap 'rm -rf "$external_tmpdir"' EXIT

# Run buildifier from outside the workspace - should work without errors
# Note: BAZEL must be an absolute path since we're running from a different directory
external_output=$(cd "$external_tmpdir" && env \
    -u TEST_SRCDIR \
    -u RUNFILES_DIR \
    -u RUNFILES_MANIFEST_FILE \
    BAZEL="$build_workspace_directory/fake_bazel.sh" \
    PATH="$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/bin:/bin:/usr/bin" \
    buildifier --version 2>&1) || {
  echo "Running buildifier from outside workspace failed:"
  echo "$external_output"
  exit 1
}

# Verify the output contains the version (not an error about missing directories)
assert_contains "buildifier version:" "$external_output"

# Verify there's no "find:" error in the output (which would indicate watch_dirs failed)
if echo "$external_output" | grep -q "^find:"; then
  echo "Found 'find:' error when running from outside workspace:"
  echo "$external_output"
  exit 1
fi

# The launcher derives the source workspace from the invocation path also when
# a tool is invoked through the package-scoped symlink, so the auto-rebuild
# triggers from any working directory. With a missing lock file, exactly one
# rebuild must happen.
rm -f "$build_workspace_directory/bazel_env.lock"
symlink_rebuild_marker=$(mktemp)
trap 'rm -f "$symlink_rebuild_marker"' EXIT
symlink_external_output=$(cd "$external_tmpdir" && env \
    -u TEST_SRCDIR \
    -u RUNFILES_DIR \
    -u RUNFILES_MANIFEST_FILE \
    FAKE_BAZEL_MARKER_FILE="$symlink_rebuild_marker" \
    BAZEL="$build_workspace_directory/fake_bazel.sh" \
    PATH="$build_workspace_directory/.bazel_env/bin:/bin:/usr/bin" \
    buildifier --version 2>&1) || {
  echo "Running buildifier through the package-scoped symlink from outside the workspace failed:"
  echo "$symlink_external_output"
  exit 1
}
assert_contains "Detected changes in watched files, rebuilding bazel_env..." "$symlink_external_output"
assert_contains "buildifier version:" "$symlink_external_output"
rebuild_count=$(wc -l < "$symlink_rebuild_marker" | tr -d ' ')
if [[ "$rebuild_count" != 1 ]]; then
  echo "Expected exactly one rebuild through the package-scoped symlink, got $rebuild_count"
  exit 1
fi

# The workspace derivation matches the symlink-based launcher path as an exact
# suffix, so a directory elsewhere in the path that shares the symlink's name
# does not change the derived workspace. The workspace is reached through a
# symlink inside a directory literally named like the package-scoped symlink,
# and the rebuild still fires exactly once.
hostile_base=$(mktemp -d 2>/dev/null || mktemp -d -t 'hostile_base')
trap 'rm -rf "$hostile_base"' EXIT
mkdir -p "$hostile_base/.bazel_env"
ln -s "$build_workspace_directory" "$hostile_base/.bazel_env/ws"
rm -f "$build_workspace_directory/bazel_env.lock"
hostile_marker=$(mktemp)
trap 'rm -f "$hostile_marker"' EXIT
hostile_output=$(cd "$external_tmpdir" && env \
    -u TEST_SRCDIR \
    -u RUNFILES_DIR \
    -u RUNFILES_MANIFEST_FILE \
    FAKE_BAZEL_MARKER_FILE="$hostile_marker" \
    BAZEL="$build_workspace_directory/fake_bazel.sh" \
    PATH="$hostile_base/.bazel_env/ws/.bazel_env/bin:/bin:/usr/bin" \
    buildifier --version 2>&1) || {
  echo "Running buildifier through a path containing a hostile directory name failed:"
  echo "$hostile_output"
  exit 1
}
assert_contains "Detected changes in watched files, rebuilding bazel_env..." "$hostile_output"
assert_contains "buildifier version:" "$hostile_output"
hostile_rebuild_count=$(wc -l < "$hostile_marker" | tr -d ' ')
if [[ "$hostile_rebuild_count" != 1 ]]; then
  echo "Expected exactly one rebuild through the hostile path, got $hostile_rebuild_count"
  exit 1
fi

#### Auto-rebuild logs go to stderr, not stdout ####

# When watched files change, the launcher runs a bazel build to rebuild
# bazel_env. Those build logs must go to stderr so they don't pollute the
# wrapped tool's stdout and break piping. fake_bazel.sh emits "Fake Bazel
# stdout" on stdout and "Fake Bazel stderr" on stderr; after the redirect both
# should end up on the launcher's stderr.

# Remove the lock file to force a rebuild on the next tool invocation.
rm -f "$build_workspace_directory/bazel_env.lock"

rebuild_stdout=$(mktemp)
rebuild_stderr=$(mktemp)
rebuild_marker=$(mktemp)
trap 'rm -f "$rebuild_stdout" "$rebuild_stderr" "$rebuild_marker"' EXIT

env \
    -u TEST_SRCDIR \
    -u RUNFILES_DIR \
    -u RUNFILES_MANIFEST_FILE \
    FAKE_BAZEL_MARKER_FILE="$rebuild_marker" \
    BAZEL=./fake_bazel.sh \
    PATH="$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/bin:/bin:/usr/bin" \
    buildifier --version >"$rebuild_stdout" 2>"$rebuild_stderr" || {
  echo "buildifier --version failed during rebuild:"
  cat "$rebuild_stderr"
  exit 1
}

# Sanity check: a rebuild actually happened (otherwise this test is vacuous).
assert_contains "Detected changes in watched files, rebuilding bazel_env..." "$(cat "$rebuild_stderr")"

# The bazel build's stdout must have been redirected to stderr.
assert_contains "Fake Bazel stdout" "$(cat "$rebuild_stderr")"

# stdout must contain only the wrapped tool's output, not the build logs.
if grep -qF "Fake Bazel stdout" "$rebuild_stdout"; then
  echo "Bazel build logs leaked onto the tool's stdout:"
  cat "$rebuild_stdout"
  exit 1
fi
assert_contains "buildifier version:" "$(cat "$rebuild_stdout")"

#### Auto-rebuild re-materializes runfiles trees ####

# The runfiles trees of the tools are only (re-)created when the bazel_env
# target's helper action actually executes. On a fully cached build, Bazel
# skips the action and never re-verifies the trees, so externally corrupted
# runfiles (e.g. after a cache cleaner ran over the output base) would stay
# broken forever. The launcher must therefore delete the helper action's
# output before invoking bazel so that the action re-executes and Bazel
# itself repairs the runfiles trees of all tools.

all_tools_out="$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env_all_tools"
# The rebuilds triggered earlier in this test already deleted the helper
# action's output and the fake bazel doesn't recreate it. Recreate it here to
# verify that the launcher deletes it before invoking bazel.
rm -f "$all_tools_out"
: > "$all_tools_out"

# Remove the lock file to force a rebuild on the next tool invocation.
rm -f "$build_workspace_directory/bazel_env.lock"

observation_file=$(mktemp)
repair_marker=$(mktemp)
trap 'rm -f "$rebuild_stdout" "$rebuild_stderr" "$rebuild_marker" "$observation_file" "$repair_marker"' EXIT

repair_output=$(env \
    -u TEST_SRCDIR \
    -u RUNFILES_DIR \
    -u RUNFILES_MANIFEST_FILE \
    FAKE_BAZEL_MARKER_FILE="$repair_marker" \
    FAKE_BAZEL_OBSERVED_FILE="$all_tools_out" \
    FAKE_BAZEL_OBSERVATION_FILE="$observation_file" \
    BAZEL=./fake_bazel.sh \
    PATH="$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env/bin:/bin:/usr/bin" \
    buildifier --version 2>&1) || {
  echo "buildifier --version failed during rebuild:"
  echo "$repair_output"
  exit 1
}

# Sanity check: a rebuild actually happened (otherwise this test is vacuous).
assert_contains "Detected changes in watched files, rebuilding bazel_env..." "$repair_output"

# The launcher must have deleted the helper action's output before invoking
# bazel so that the action re-executes even on an otherwise fully cached build.
if [[ "$(cat "$observation_file")" != "absent" ]]; then
  echo "Expected the launcher to delete $all_tools_out before invoking bazel, but it still existed"
  exit 1
fi

#### Auto-rebuild repoints the package-scoped symlink ####

# A stale symlink that still resolves, as left behind by a moved output directory.
stale_dir=$(mktemp -d 2>/dev/null || mktemp -d -t 'stale_dir')
trap 'rm -rf "$rebuild_stdout" "$rebuild_stderr" "$rebuild_marker" "$observation_file" "$repair_marker" "$stale_dir"; ln -sfn "$expected_target" "$build_workspace_directory/.bazel_env"' EXIT
ln -s "$expected_target" "$stale_dir/bazel_env"
ln -sfn "$stale_dir/bazel_env" "$build_workspace_directory/.bazel_env"

# Remove the lock file to force a rebuild on the next tool invocation.
rm -f "$build_workspace_directory/bazel_env.lock"

repoint_output=$(env \
    -u TEST_SRCDIR \
    -u RUNFILES_DIR \
    -u RUNFILES_MANIFEST_FILE \
    FAKE_BAZEL_RUN_SCRIPT="$build_workspace_directory/bazel-out/bazel_env-opt/bin/bazel_env.sh" \
    BAZEL="$build_workspace_directory/fake_bazel.sh" \
    PATH="$build_workspace_directory/.bazel_env/bin:/bin:/usr/bin" \
    buildifier --version 2>&1) || {
  echo "buildifier --version failed during rebuild through a stale symlink:"
  echo "$repoint_output"
  exit 1
}

# Sanity check: a rebuild actually happened (otherwise this test is vacuous).
assert_contains "Detected changes in watched files, rebuilding bazel_env..." "$repoint_output"
assert_contains "buildifier version:" "$repoint_output"

actual_link="$(readlink "$build_workspace_directory/.bazel_env")"
if [[ "$actual_link" != "$expected_target" ]]; then
  echo "Error: auto-rebuild left .bazel_env pointing at '$actual_link', expected '$expected_target'"
  exit 1
fi

#### status_hook ####

hook_ws=$(mktemp -d 2>/dev/null || mktemp -d -t 'hook_ws')
hook_space_ws="$hook_ws/space dir/ws"
mkdir -p "$hook_space_ws/nested"
hook_marker="$hook_ws/hook_ran"
trap 'rm -rf "$rebuild_stdout" "$rebuild_stderr" "$rebuild_marker" "$observation_file" "$repair_marker" "$stale_dir" "$hook_ws"; ln -sfn "$expected_target" "$build_workspace_directory/.bazel_env"' EXIT

# print-path and update-symlink must never invoke status_hook.
hook_print_path=$(PATH="/bin:/usr/bin" \
  HOOK_MARKER_FILE="$hook_marker" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./hook_env.sh print-path) || {
  echo "hook_env print-path failed:"
  echo "$hook_print_path"
  exit 1
}
if [[ "$hook_print_path" != "$hook_space_ws/.hook_env/bin" ]]; then
  echo "hook_env print-path mismatch: got '$hook_print_path', expected '$hook_space_ws/.hook_env/bin'"
  exit 1
fi
if [[ -e "$hook_marker" ]]; then
  echo "Error: status_hook ran during print-path"
  exit 1
fi

hook_update_out=$(PATH="/bin:/usr/bin" \
  HOOK_MARKER_FILE="$hook_marker" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./hook_env.sh update-symlink 2>&1) || {
  echo "hook_env update-symlink failed:"
  echo "$hook_update_out"
  exit 1
}
if [[ -n "$hook_update_out" ]]; then
  echo "hook_env update-symlink printed unexpected output: $hook_update_out"
  exit 1
fi
if [[ -e "$hook_marker" ]]; then
  echo "Error: status_hook ran during update-symlink"
  exit 1
fi

# Onboarding flow: no direnv on PATH, no .envrc, no marker tool on PATH, space in workspace path.
# status_hook replaces the built-in direnv check so it runs and succeeds, and tools are listed after.
hook_onboard_out=$(PATH="/bin:/usr/bin" \
  HOOK_MARKER_FILE="$hook_marker" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./hook_env.sh 2>&1) || {
  echo "hook_env onboarding status failed:"
  echo "$hook_onboard_out"
  exit 1
}
if [[ ! -f "$hook_marker" ]]; then
  echo "Error: status_hook did not run during status"
  exit 1
fi
assert_contains "hook_data=root_hook_payload_ok" "$hook_onboard_out"
assert_contains "hook_arg_data=root_hook_payload_ok" "$hook_onboard_out"
assert_contains "hook_args=--hook-arg _main/status_hook_data.txt" "$hook_onboard_out"
if [[ "$SH_BINARY_EMITS_RUN_ENVIRONMENT_INFO" != false ]]; then
  assert_contains "hook_env=from_hook_env" "$hook_onboard_out"
fi
assert_contains "hook_name=hook_env" "$hook_onboard_out"
assert_contains "hook_label=//:hook_env" "$hook_onboard_out"
assert_contains "hook_dir=$hook_space_ws/.hook_env" "$hook_onboard_out"
assert_contains "hook_symlink_path=.hook_env" "$hook_onboard_out"
assert_contains "hook_marker_on_path=false" "$hook_onboard_out"
assert_contains "hook_pwd=$hook_space_ws" "$hook_onboard_out"
assert_contains "Tools available in PATH:" "$hook_onboard_out"
assert_contains "* echo_tool:" "$hook_onboard_out"
if echo "$hook_onboard_out" | grep -qF "direnv is not installed"; then
  echo "Built-in direnv check should not run when status_hook is set:"
  echo "$hook_onboard_out"
  exit 1
fi

# Normal flow: bin directory on PATH makes BAZEL_ENV_MARKER discoverable by the hook.
hook_normal_out=$(PATH="$hook_space_ws/.hook_env/bin:/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./hook_env.sh 2>&1) || {
  echo "hook_env normal status failed:"
  echo "$hook_normal_out"
  exit 1
}
assert_contains "hook_marker_on_path=true" "$hook_normal_out"

# Non-zero exit code from status_hook propagates and suppresses tool listing.
set +e
hook_fail_out=$(PATH="/bin:/usr/bin" \
  HOOK_EXIT_CODE=42 \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./hook_env.sh 2>&1)
hook_fail_rc=$?
set -e
if [[ "$hook_fail_rc" -ne 42 ]]; then
  echo "Expected status_hook exit code 42, got $hook_fail_rc:"
  echo "$hook_fail_out"
  exit 1
fi
assert_contains "hook_exiting=42" "$hook_fail_out"
if echo "$hook_fail_out" | grep -qF "Tools available in PATH:"; then
  echo "Tools list should not be printed when status_hook exits non-zero:"
  echo "$hook_fail_out"
  exit 1
fi

# Direct invocation of the built status script outside the test's runfiles environment:
# exercises all four runfiles discovery branches (sibling .runfiles dir, sibling
# .runfiles_manifest, inherited relative RUNFILES_DIR, inherited relative
# RUNFILES_MANIFEST_FILE) plus the missing-runfiles error path.
hook_script_direct="$build_workspace_directory/bazel-out/bazel_env-opt/bin/hook_env.sh"
hook_manifest_file="${hook_script_direct}.runfiles_manifest"
if [[ ! -f "$hook_manifest_file" ]]; then
  hook_manifest_file="${hook_script_direct}.runfiles/MANIFEST"
fi
test_runfiles_dir="${RUNFILES_DIR:-$(dirname "$PWD")}"

hook_direct_out=$(env \
  -u TEST_SRCDIR \
  -u RUNFILES_DIR \
  -u RUNFILES_MANIFEST_FILE \
  -u RUNFILES_MANIFEST_ONLY \
  -u JAVA_RUNFILES \
  -u PYTHON_RUNFILES \
  -u RUNFILES \
  PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  "$hook_script_direct" 2>&1) || {
  echo "Direct hook_env.sh invocation failed:"
  echo "$hook_direct_out"
  exit 1
}
assert_contains "hook_data=root_hook_payload_ok" "$hook_direct_out"
assert_contains "hook_arg_data=root_hook_payload_ok" "$hook_direct_out"

# Branch 1: sibling .runfiles directory with cleared runfiles env.
mkdir -p "$hook_ws/sibling_tree"
ln -s "$build_workspace_directory/bazel-out/bazel_env-opt/bin/hook_env" "$hook_ws/sibling_tree/hook_env"
ln -s "$hook_script_direct" "$hook_ws/sibling_tree/hook_env.sh"
ln -s "$test_runfiles_dir" "$hook_ws/sibling_tree/hook_env.sh.runfiles"
hook_sibling_tree_out=$(env \
  -u TEST_SRCDIR \
  -u RUNFILES_DIR \
  -u RUNFILES_MANIFEST_FILE \
  -u RUNFILES_MANIFEST_ONLY \
  -u JAVA_RUNFILES \
  -u PYTHON_RUNFILES \
  -u RUNFILES \
  PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  "$hook_ws/sibling_tree/hook_env.sh" 2>&1) || {
  echo "Sibling .runfiles dir hook_env.sh invocation failed:"
  echo "$hook_sibling_tree_out"
  exit 1
}
assert_contains "hook_data=root_hook_payload_ok" "$hook_sibling_tree_out"
assert_contains "hook_arg_data=root_hook_payload_ok" "$hook_sibling_tree_out"

# Branch 2: sibling .runfiles_manifest with no .runfiles directory and cleared runfiles env.
mkdir -p "$hook_ws/sibling_manifest"
ln -s "$build_workspace_directory/bazel-out/bazel_env-opt/bin/hook_env" "$hook_ws/sibling_manifest/hook_env"
ln -s "$hook_script_direct" "$hook_ws/sibling_manifest/hook_env.sh"
ln -s "$hook_manifest_file" "$hook_ws/sibling_manifest/hook_env.sh.runfiles_manifest"
hook_sibling_manifest_out=$(env \
  -u TEST_SRCDIR \
  -u RUNFILES_DIR \
  -u RUNFILES_MANIFEST_FILE \
  -u RUNFILES_MANIFEST_ONLY \
  -u JAVA_RUNFILES \
  -u PYTHON_RUNFILES \
  -u RUNFILES \
  PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  "$hook_ws/sibling_manifest/hook_env.sh" 2>&1) || {
  echo "Sibling .runfiles_manifest hook_env.sh invocation failed:"
  echo "$hook_sibling_manifest_out"
  exit 1
}
assert_contains "hook_data=root_hook_payload_ok" "$hook_sibling_manifest_out"
assert_contains "hook_arg_data=root_hook_payload_ok" "$hook_sibling_manifest_out"

# Manifest-only override (--noenable_runfiles simulation) even when sibling .runfiles dir exists.
hook_manifest_out=$(env \
  -u TEST_SRCDIR \
  -u RUNFILES_DIR \
  -u JAVA_RUNFILES \
  -u PYTHON_RUNFILES \
  -u RUNFILES \
  RUNFILES_MANIFEST_ONLY=1 \
  RUNFILES_MANIFEST_FILE="$hook_manifest_file" \
  PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  "$hook_ws/sibling_tree/hook_env.sh" 2>&1) || {
  echo "Manifest-only override hook_env.sh invocation failed:"
  echo "$hook_manifest_out"
  exit 1
}
assert_contains "hook_data=root_hook_payload_ok" "$hook_manifest_out"
assert_contains "hook_arg_data=root_hook_payload_ok" "$hook_manifest_out"

# Branch 3: inherited relative RUNFILES_DIR (no sibling .runfiles*).
hook_rel_dir_out=$(
  hook_in_test_runfiles="$PWD/hook_env.sh"
  cd "$(dirname "$test_runfiles_dir")"
  env \
    -u TEST_SRCDIR \
    -u RUNFILES_MANIFEST_FILE \
    -u RUNFILES_MANIFEST_ONLY \
    -u JAVA_RUNFILES \
    -u PYTHON_RUNFILES \
    -u RUNFILES \
    RUNFILES_DIR="$(basename "$test_runfiles_dir")" \
    PATH="/bin:/usr/bin" \
    BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
    "$hook_in_test_runfiles" 2>&1
) || {
  echo "Inherited relative RUNFILES_DIR hook_env.sh invocation failed:"
  echo "$hook_rel_dir_out"
  exit 1
}
assert_contains "hook_data=root_hook_payload_ok" "$hook_rel_dir_out"
assert_contains "hook_arg_data=root_hook_payload_ok" "$hook_rel_dir_out"

# Branch 4: inherited relative RUNFILES_MANIFEST_FILE (no sibling .runfiles*, RUNFILES_DIR unset).
hook_rel_manifest_out=$(
  hook_in_test_runfiles="$PWD/hook_env.sh"
  cd "$(dirname "$hook_manifest_file")"
  env \
    -u TEST_SRCDIR \
    -u RUNFILES_DIR \
    -u RUNFILES_MANIFEST_ONLY \
    -u JAVA_RUNFILES \
    -u PYTHON_RUNFILES \
    -u RUNFILES \
    RUNFILES_MANIFEST_FILE="$(basename "$hook_manifest_file")" \
    PATH="/bin:/usr/bin" \
    BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
    "$hook_in_test_runfiles" 2>&1
) || {
  echo "Inherited relative RUNFILES_MANIFEST_FILE hook_env.sh invocation failed:"
  echo "$hook_rel_manifest_out"
  exit 1
}
assert_contains "hook_data=root_hook_payload_ok" "$hook_rel_manifest_out"
assert_contains "hook_arg_data=root_hook_payload_ok" "$hook_rel_manifest_out"

# Missing runfiles error branch: no sibling .runfiles* and no inherited runfiles env.
set +e
hook_no_runfiles_out=$(env \
  -u TEST_SRCDIR \
  -u RUNFILES_DIR \
  -u RUNFILES_MANIFEST_FILE \
  -u RUNFILES_MANIFEST_ONLY \
  -u JAVA_RUNFILES \
  -u PYTHON_RUNFILES \
  -u RUNFILES \
  PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./hook_env.sh 2>&1)
hook_no_runfiles_rc=$?
set -e
if [[ "$hook_no_runfiles_rc" -eq 0 ]]; then
  echo "Expected hook_env.sh without any runfiles to fail, but it succeeded:"
  echo "$hook_no_runfiles_out"
  exit 1
fi
assert_contains "ERROR: could not locate runfiles for status_hook of //:hook_env." "$hook_no_runfiles_out"

# Direct invocation through a symlinked directory with cleared runfiles env.
ln -s "$build_workspace_directory/bazel-out/bazel_env-opt/bin" "$hook_ws/linked_bin"
hook_symlink_out=$(env \
  -u TEST_SRCDIR \
  -u RUNFILES_DIR \
  -u RUNFILES_MANIFEST_FILE \
  -u RUNFILES_MANIFEST_ONLY \
  -u JAVA_RUNFILES \
  -u PYTHON_RUNFILES \
  -u RUNFILES \
  PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  "$hook_ws/linked_bin/hook_env.sh" 2>&1) || {
  echo "Symlinked hook_env.sh invocation failed:"
  echo "$hook_symlink_out"
  exit 1
}
assert_contains "hook_data=root_hook_payload_ok" "$hook_symlink_out"

# Non-root package bazel_env with status_hook.
nested_hook_out=$(PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./nested/nested_hook_env.sh 2>&1) || {
  echo "nested_hook_env status failed:"
  echo "$nested_hook_out"
  exit 1
}
assert_contains "hook_data=root_hook_payload_ok" "$nested_hook_out"
assert_contains "hook_name=nested_hook_env" "$nested_hook_out"
assert_contains "hook_label=//nested:nested_hook_env" "$nested_hook_out"
assert_contains "hook_dir=$hook_space_ws/nested/.nested_hook_env" "$nested_hook_out"
assert_contains "hook_symlink_path=nested/.nested_hook_env" "$nested_hook_out"
assert_contains "hook_pwd=$hook_space_ws/nested" "$nested_hook_out"

# Python py_binary status_hook using @rules_python//python/runfiles (requires a runfiles tree on Unix).
py_hook_out=$(PATH="/bin:/usr/bin:$(dirname "$(which python3)")" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./py_hook_env.sh 2>&1) || {
  echo "py_hook_env status failed:"
  echo "$py_hook_out"
  exit 1
}
assert_contains "py_hook_data=root_hook_payload_ok" "$py_hook_out"
assert_contains "py_hook_name=py_hook_env" "$py_hook_out"
assert_contains "py_hook_label=//:py_hook_env" "$py_hook_out"
assert_contains "py_hook_dir=$hook_space_ws/.py_hook_env" "$py_hook_out"

# External Bzlmod module status_hook resolving its own apparent repo name via _repo_mapping,
# tested both through a runfiles directory tree and via direct manifest-only invocation.
ext_hook_tree_out=$(PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  ./ext_hook_env.sh 2>&1) || {
  echo "ext_hook_env runfiles-tree status failed:"
  echo "$ext_hook_tree_out"
  exit 1
}
assert_contains "ext_hook_data=external_hook_payload_ok" "$ext_hook_tree_out"
assert_contains "ext_hook_name=ext_hook_env" "$ext_hook_tree_out"
assert_contains "ext_hook_label=//:ext_hook_env" "$ext_hook_tree_out"
assert_contains "ext_hook_dir=$hook_space_ws/.ext_hook_env" "$ext_hook_tree_out"

ext_hook_script="$build_workspace_directory/bazel-out/bazel_env-opt/bin/ext_hook_env.sh"
ext_hook_out=$(env \
  -u TEST_SRCDIR \
  -u RUNFILES_DIR \
  -u RUNFILES_MANIFEST_FILE \
  -u RUNFILES_MANIFEST_ONLY \
  -u JAVA_RUNFILES \
  -u PYTHON_RUNFILES \
  -u RUNFILES \
  PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  "$ext_hook_script" 2>&1) || {
  echo "ext_hook_env direct status failed:"
  echo "$ext_hook_out"
  exit 1
}
assert_contains "ext_hook_data=external_hook_payload_ok" "$ext_hook_out"

ext_hook_manifest="${ext_hook_script}.runfiles_manifest"
if [[ ! -f "$ext_hook_manifest" ]]; then
  ext_hook_manifest="${ext_hook_script}.runfiles/MANIFEST"
fi
ext_hook_manifest_out=$(env \
  -u TEST_SRCDIR \
  -u RUNFILES_DIR \
  -u JAVA_RUNFILES \
  -u PYTHON_RUNFILES \
  -u RUNFILES \
  RUNFILES_MANIFEST_ONLY=1 \
  RUNFILES_MANIFEST_FILE="$ext_hook_manifest" \
  PATH="/bin:/usr/bin" \
  BUILD_WORKSPACE_DIRECTORY="$hook_space_ws" \
  "$ext_hook_script" 2>&1) || {
  echo "ext_hook_env manifest-only status failed:"
  echo "$ext_hook_manifest_out"
  exit 1
}
assert_contains "ext_hook_data=external_hook_payload_ok" "$ext_hook_manifest_out"

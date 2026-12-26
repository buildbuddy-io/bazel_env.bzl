#!/usr/bin/env bash

set -euo pipefail

function fail_with_usage() {
  echo "Usage: bazel run {{label}} [status|print-path|update-symlink]" >&2
  exit 1
}

if [[ $# -gt 1 ]]; then
  fail_with_usage
fi

if [[ $# -eq 1 ]]; then
  subcommand="$1"
else
  subcommand="status"
fi

if [[ "$subcommand" != "status" && "$subcommand" != "print-path" && "$subcommand" != "update-symlink" ]]; then
  fail_with_usage
fi

# Resolve the physical location of the bin directory relative to this script
# and expose it through a symlink in the package of the bazel_env target. The
# symlink provides a stable path that works with any --symlink_prefix setting,
# including one that suppresses the bazel-* convenience symlinks.
TOOLS_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/{{name}}/bin" && pwd -P)"
BAZEL_ENV_ROOT="$(dirname "$TOOLS_BIN_DIR")"

_bazel_env_abs_file() {
  (cd "$(dirname "$1")" && printf '%s/%s\n' "$PWD" "$(basename "$1")")
}

_bazel_env_setup_runfiles() {
  local own_path="$1"
  local runfiles_lib_rel="bazel_tools/tools/bash/runfiles/runfiles.bash"
  if [[ "${RUNFILES_MANIFEST_ONLY:-}" != "1" && -f "${own_path}.runfiles/${runfiles_lib_rel}" ]]; then
    RUNFILES_DIR="${own_path}.runfiles"
    export RUNFILES_DIR
    unset RUNFILES_MANIFEST_FILE RUNFILES_MANIFEST_ONLY
  elif [[ -f "${own_path}.runfiles_manifest" ]]; then
    RUNFILES_MANIFEST_FILE="${own_path}.runfiles_manifest"
    export RUNFILES_MANIFEST_FILE
    export RUNFILES_MANIFEST_ONLY=1
    unset RUNFILES_DIR
  elif [[ "${RUNFILES_MANIFEST_ONLY:-}" != "1" && -n "${RUNFILES_DIR:-}" && -d "${RUNFILES_DIR}" ]]; then
    RUNFILES_DIR="$(cd "$RUNFILES_DIR" && pwd)"
    export RUNFILES_DIR
    unset RUNFILES_MANIFEST_FILE RUNFILES_MANIFEST_ONLY
  elif [[ -n "${RUNFILES_MANIFEST_FILE:-}" && -f "${RUNFILES_MANIFEST_FILE}" ]]; then
    RUNFILES_MANIFEST_FILE="$(_bazel_env_abs_file "$RUNFILES_MANIFEST_FILE")"
    export RUNFILES_MANIFEST_FILE
    export RUNFILES_MANIFEST_ONLY=1
    unset RUNFILES_DIR
  else
    echo "ERROR: could not locate runfiles for status_hook of {{label}}." >&2
    exit 1
  fi

  if [[ -n "${RUNFILES_DIR:-}" ]]; then
    export RUNFILES="$RUNFILES_DIR"
    export JAVA_RUNFILES="$RUNFILES_DIR"
    export PYTHON_RUNFILES="$RUNFILES_DIR"
  else
    unset RUNFILES JAVA_RUNFILES PYTHON_RUNFILES
  fi
}

_bazel_env_run_status_hook() {
  local hook_bin
  hook_bin="$(
    set +e
    f=bazel_tools/tools/bash/runfiles/runfiles.bash
    # shellcheck disable=SC1090
    source "${RUNFILES_DIR:-/dev/null}/$f" 2>/dev/null || \
      source "$(grep -sm1 "^$f " "${RUNFILES_MANIFEST_FILE:-/dev/null}" | cut -f2- -d' ')" 2>/dev/null || \
      { echo >&2 "ERROR: cannot find $f"; exit 1; }
    set -e
    runfiles_rlocation_checked {{status_hook_rlocation_path}}
  )"
  if [[ -z "$hook_bin" || ! -e "$hook_bin" ]]; then
    echo "ERROR: could not resolve status_hook executable ({{status_hook_rlocation_path}})." >&2
    exit 1
  fi
  (
    export BAZEL_ENV_NAME={{name_quoted}}
    export BAZEL_ENV_LABEL={{label_quoted}}
    export BAZEL_ENV_DIR="$PWD/$SYMLINK_NAME"
    export BAZEL_ENV_SYMLINK_PATH={{symlink_path_quoted}}
    export BAZEL_ENV_MARKER={{unique_name_tool_quoted}}
    {{status_hook_env}}
    exec "$hook_bin" {{status_hook_args}}
  )
}

if [[ {{has_status_hook}} == True && "$subcommand" == "status" ]]; then
  _bazel_env_own_path="$(_bazel_env_abs_file "${BASH_SOURCE[0]}")"
  _bazel_env_setup_runfiles "$_bazel_env_own_path"
fi

cd "$BUILD_WORKSPACE_DIRECTORY/{{package_path}}"

SYMLINK_NAME="{{symlink_name}}"

# Only touch the symlink when its target is out of date so that repeated runs
# do not update its timestamp. Retry to tolerate concurrent runs.
symlink_err=""
symlink_attempts=0
while [[ "$(readlink "$SYMLINK_NAME" 2>/dev/null)" != "$BAZEL_ENV_ROOT" ]]; do
  if [[ $symlink_attempts -ge 10 ]]; then
    echo "$symlink_err" >&2
    exit 1
  fi
  symlink_attempts=$((symlink_attempts + 1))
  if [[ -L "$SYMLINK_NAME" ]]; then
    rm -f "$SYMLINK_NAME"
  elif [[ -e "$SYMLINK_NAME" ]]; then
    # May be a symlink a concurrent run just created, so retry.
    symlink_err="Error: '$SYMLINK_NAME' exists and is not a symlink. Aborting to prevent data loss."
    continue
  fi
  symlink_err=$(ln -sn "$BAZEL_ENV_ROOT" "$SYMLINK_NAME" 2>&1) || true
done

if [[ "$subcommand" == "update-symlink" ]]; then
  exit 0
fi

if [[ "$subcommand" == "print-path" ]]; then
  echo "$PWD/$SYMLINK_NAME/bin"
  exit 0
fi

cat << 'EOF'

====== {{name}} ======

EOF

if [[ {{has_status_hook}} == True ]]; then
  _bazel_env_run_status_hook
elif [[ {{has_tools}} == True ]]; then

if type direnv >/dev/null 2>/dev/null; then
    echo "✅ direnv is installed"
else
    echo "❌ direnv is not installed. Please follow the instructions at https://direnv.net/docs/installation.html."
fi

if type {{unique_name_tool}} >/dev/null 2>/dev/null; then
    echo "✅ direnv added ./{{symlink_path}}/bin to PATH"
else
    echo "❌ {{name}}'s bin directory is not in PATH. Please follow these steps:"

    step_num=1

    if [[ -z "${DIRENV_DIR:-}" ]]; then
      echo ""
      echo "$step_num. Enable direnv's shell hook as described in https://direnv.net/docs/hook.html."
      step_num=$((step_num + 1))
    fi

    # The .envrc file lives in the workspace root so that direnv activates the
    # environment in the entire workspace; the paths in it are relative to the
    # workspace root and thus include the package path.
    if ! grep -qE '[[:<:]]bazel_env[[:>:]]' "$BUILD_WORKSPACE_DIRECTORY/.envrc" 2>/dev/null; then
      echo ""
      if [[ -f "$BUILD_WORKSPACE_DIRECTORY/.envrc" ]]; then
        echo "$step_num. Add the following content to your existing .envrc file:"
      else
        echo "$step_num. Create a .envrc file next to your MODULE.bazel file with this content:"
      fi
      cat << 'EOF'

watch_file {{symlink_path}}/bin
PATH_add {{symlink_path}}/bin
if [[ ! -d {{symlink_path}}/bin ]]; then
  log_error "ERROR[bazel_env.bzl]: Run 'bazel run {{label}}' to regenerate {{symlink_path}}/bin"
fi
EOF
      step_num=$((step_num + 1))
    fi

    echo ""
    echo "$step_num. Run 'direnv allow' to allowlist your .envrc file."

    if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      if ! git check-ignore -q "$SYMLINK_NAME" 2>/dev/null; then
          echo ""
          echo "ℹ️  Recommended: Add '$SYMLINK_NAME' to your .gitignore file."
      fi
    fi

    exit 1
fi
fi

if [[ {{has_tools}} == True ]]; then
cat << 'EOF'

Tools available in PATH:
{{tools}}

EOF

# The bazel-out path only exists if convenience symlinks are enabled via
# --symlink_prefix.
if [[ -d "$BUILD_WORKSPACE_DIRECTORY/{{bin_dir}}" ]]; then
  echo "ℹ️  The bin directory is also reachable at {{bin_dir}} relative to the workspace root."
  echo ""
fi
fi

if [[ {{has_toolchains}} == True ]]; then
cat << 'EOF'
Toolchains available at stable relative paths:
{{toolchains}}

EOF
fi

# Fall back to procfs if ps isn't available (e.g. in minimal Linux containers) or doesn't support
# the required options (e.g. BusyBox).
function process_name() {
  local name
  if name=$(ps -p "$1" -o comm= 2>/dev/null); then
    echo "$name" | tr -d ' '
  else
    cat "/proc/$1/comm" 2>/dev/null
  fi
}

function parent_pid() {
  local ppid
  if ppid=$(ps -o ppid= -p "$1" 2>/dev/null); then
    echo "$ppid" | tr -d ' '
  else
    sed -n 's/^PPid:[[:space:]]*//p' "/proc/$1/status" 2>/dev/null
  fi
}

set +e
# $$ is bash's PID, $PPID is whatever called bazel
# this might be bazelisk or the user's interactive shell
parent_name=$(process_name $PPID)
if [[ "$parent_name" == *bazel* ]]; then
  parent_name=$(process_name "$(parent_pid $PPID)")
fi
set -e
if [[ "$parent_name" == *zsh* ]]; then
  echo "⚠️  Remember to run 'rehash' in zsh to update the locations of binaries on the PATH."
elif [[ "$parent_name" == *bash* ]]; then
  echo "⚠️  Remember to run 'hash -r' in bash to update the locations of binaries on the PATH."
fi

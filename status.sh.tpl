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

SYMLINK_NAME="{{symlink_name}}"
if [[ -z "{{repo_name}}" ]]; then
  cd "$BUILD_WORKSPACE_DIRECTORY/{{package_path}}"
  SYMLINK_PATH="{{symlink_path}}"
else
  # Cached downloads can also be symlinks, but lack a per-output-base marker.
  external="${TOOLS_BIN_DIR%/execroot/*}/external"
  if [[ ! -L "$external/{{repo_name}}" || ! -f "$external/@{{repo_name}}.marker" ]]; then
    echo "Error: {{label}} requires a local repository to create $SYMLINK_NAME." >&2
    exit 1
  fi
  cd -P "$external/{{repo_name}}/{{package_path}}"
  workspace_dir="$(cd "$BUILD_WORKSPACE_DIRECTORY" && pwd -P)"
  SYMLINK_PATH="${PWD#"$workspace_dir"/}/$SYMLINK_NAME"
fi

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

if [[ {{has_tools}} == True ]]; then

if type direnv >/dev/null 2>/dev/null; then
    echo "✅ direnv is installed"
else
    echo "❌ direnv is not installed. Please follow the instructions at https://direnv.net/docs/installation.html."
fi

if type {{unique_name_tool}} >/dev/null 2>/dev/null; then
    display_path="$SYMLINK_PATH"
    [[ "$display_path" == /* ]] || display_path="./$display_path"
    echo "✅ direnv added $display_path/bin to PATH"
else
    echo "❌ {{name}}'s bin directory is not in PATH. Please follow these steps:"

    step_num=1

    if [[ -z "${DIRENV_DIR:-}" ]]; then
      echo ""
      echo "$step_num. Enable direnv's shell hook as described in https://direnv.net/docs/hook.html."
      step_num=$((step_num + 1))
    fi

    envrc_bin_path=$(printf '%q' "$SYMLINK_PATH/bin")
    if ! grep -Fxq -- "PATH_add $envrc_bin_path" "$BUILD_WORKSPACE_DIRECTORY/.envrc" 2>/dev/null; then
      echo ""
      if [[ -f "$BUILD_WORKSPACE_DIRECTORY/.envrc" ]]; then
        echo "$step_num. Add the following content to your existing .envrc file:"
      else
        echo "$step_num. Create a .envrc file next to your MODULE.bazel file with this content:"
      fi
      message="ERROR[bazel_env.bzl]: Run 'bazel run {{label}}' to regenerate $SYMLINK_PATH/bin"
      if [[ "$envrc_bin_path" == "$SYMLINK_PATH/bin" ]]; then
        envrc_error="\"$message\""
      else
        envrc_error=$(printf '%q' "$message")
      fi
      cat << EOF

watch_file $envrc_bin_path
PATH_add $envrc_bin_path
if [[ ! -d $envrc_bin_path ]]; then
  log_error $envrc_error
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
toolchains=$(cat << 'EOF'
{{toolchains}}
EOF
)
echo "Toolchains available at stable relative paths:"
echo "${toolchains//"{{symlink_path}}/"/"$SYMLINK_PATH/"}"
echo ""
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

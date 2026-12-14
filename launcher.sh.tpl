#!/usr/bin/env bash

set -euo pipefail

# Taken from
# https://github.com/bazelbuild/bazel/blob/73b0faff39ed435b3cbeb09c93185b155fbd3e09/scripts/bazel-complete-template.bash#L84C1-L99C2.
_bazel__get_workspace_path() {
  local workspace=$PWD
  while true; do
    if [ -f "${workspace}/WORKSPACE" ] || \
       [ -f "${workspace}/WORKSPACE.bazel" ] || \
       [ -f "${workspace}/MODULE.bazel" ] || \
       [ -f "${workspace}/REPO.bazel" ]; then
      break
    elif [ -z "$workspace" ] || [ "$workspace" = "/" ]; then
      workspace=$PWD
      break;
    fi
    workspace=${workspace%/*}
  done
  echo "$workspace"
}

# Derive the source workspace from the script's own path.
# The script lives in the output base (which can be anywhere), but is invoked
# either through the convenience symlink at <workspace>/bazel-out/... or
# through the package-scoped symlink maintained by the status script, so we
# can extract the workspace from the invocation path.
# This is used for watch_dirs to ensure we watch the correct source files
# regardless of where the tool is run from.
_bazel__get_source_workspace_path() {
  local script_path="$1"
  # Workspace-root-relative path of this launcher when it is reached through
  # the package-scoped symlink. It is quoted wherever it is used in a pattern
  # so that bash matches it literally, as an exact suffix, and directories
  # elsewhere in the path that happen to share the symlink's name cannot
  # change the result.
  local symlink_suffix='{{symlink_suffix}}'
  # Extract everything before /bazel-out/
  if [[ "$script_path" == */bazel-out/* ]]; then
    local workspace="${script_path%%/bazel-out/*}"
    # Remove trailing /. or / if present (can occur with ./bazel-out/...)
    workspace="${workspace%/.}"
    workspace="${workspace%/}"
    echo "$workspace"
  elif [[ "$script_path" == */"$symlink_suffix" ]]; then
    local workspace="${script_path%/"$symlink_suffix"}"
    # Remove trailing /. or / if present (can occur with ./relative/paths)
    workspace="${workspace%/.}"
    workspace="${workspace%/}"
    echo "$workspace"
  else
    # Fallback: not invoked through a known path style
    echo ""
  fi
}

case "${BASH_SOURCE[0]}" in
  /*) own_path="${BASH_SOURCE[0]}" ;;
  *) own_path="$PWD/${BASH_SOURCE[0]}" ;;
esac
own_dir="$(dirname "$own_path")"
own_name="$(basename "$own_path")"

if [[ -z "{{repo_name}}" ]]; then
  workspace_path="$(_bazel__get_workspace_path)"
  source_workspace_path="$(_bazel__get_source_workspace_path "$own_path")"
else
  # The symlink belongs to the dependency. Rebuild in the workspace that built this launcher.
  physical_dir="$(cd "$own_dir" && pwd -P)"
  execroot="${physical_dir%/bazel-out/*}"
  workspace_path=""
  for file in MODULE.bazel REPO.bazel WORKSPACE.bazel WORKSPACE; do
    if workspace_file=$(readlink "$execroot/$file" 2>/dev/null); then
      workspace_path="$(dirname "$workspace_file")"
      break
    fi
  done
  source_workspace_path="${workspace_path:?Cannot locate the consuming workspace for {{bazel_env_label}}}"
fi
files_to_watch=()

# Use source_workspace_path for watch_dirs to ensure we watch the correct
# source files regardless of where the tool is run from.
# Fall back to workspace_path if source_workspace_path is empty.
watch_base="${source_workspace_path:-$workspace_path}"

if [[ -f "${own_dir}/__common_watch_dirs.txt" ]]; then
  for dir in $(cat "${own_dir}/__common_watch_dirs.txt"); do
    if [[ -d "$watch_base/$dir" ]]; then
      for file in $(find "$watch_base/$dir" -type f); do
        files_to_watch+=("$file")
      done
    fi
  done
fi

if [[ -f "${own_dir}/__common_watch_files.txt" ]]; then
  for file in $(cat "${own_dir}/__common_watch_files.txt"); do
    if [[ -f "$watch_base/$file" ]]; then
      files_to_watch+=("$watch_base/$file")
    fi
  done
fi

if [[ -f "${own_dir}/_${own_name}_watch_dirs.txt" ]]; then
  for dir in $(cat "${own_dir}/_${own_name}_watch_dirs.txt"); do
    if [[ -d "$watch_base/$dir" ]]; then
      for file in $(find "$watch_base/$dir" -type f); do
        files_to_watch+=("$file")
      done
    fi
  done
fi

if [[ -f "${own_dir}/_${own_name}_watch_files.txt" ]]; then
  for file in $(cat "${own_dir}/_${own_name}_watch_files.txt"); do
    if [[ -f "$watch_base/$file" ]]; then
      files_to_watch+=("$watch_base/$file")
    fi
  done
fi

rebuild_env=False
sha256_cmd="${own_path}.runfiles/{{sha256sum_rlocation_path}}"

if [[ ${#files_to_watch[@]} -gt 0 ]]; then
  lock_file="$watch_base/bazel_env.lock"

  if [[ ! -f "$lock_file" ]]; then
    touch "$lock_file"
  fi

  matched_lines=$(awk '
    NR==FNR { files[$0]=1; next }
    {
      match($0, /^[^ ]+ +/)
      filepath = substr($0, RSTART + RLENGTH)
      if (filepath in files) print
    }
  ' <(printf "%s\n" "${files_to_watch[@]}") "$lock_file" 2>/dev/null || true)

  if [[ -n "$matched_lines" ]]; then
    matched_count=$(echo "$matched_lines" | wc -l)
  else
    matched_count=0
  fi

  if [[ $matched_count -eq ${#files_to_watch[@]} ]]; then
    if echo "$matched_lines" | "$sha256_cmd" -c - >/dev/null 2>&1; then
      rebuild_env=False
    else
      rebuild_env=True
    fi
  else
    rebuild_env=True
  fi
fi

if [[ $rebuild_env == True && "${BAZEL_ENV_INTERNAL_EXEC:-False}" != True ]]; then
  echo "Detected changes in watched files, rebuilding bazel_env..." >&2
  if [[ ${#files_to_watch[@]} -gt 0 ]]; then
    echo "Changed files:" >&2
    for file in "${files_to_watch[@]}"; do
      if [[ -f "$file" ]]; then
        matched_line=$(awk -v file="$file" '
          {
            match($0, /^[^ ]+ +/)
            filepath = substr($0, RSTART + RLENGTH)
            if (filepath == file) print
          }
        ' "$lock_file" 2>/dev/null || true)

        if [[ -n "$matched_line" ]]; then
          if ! echo "$matched_line" | "$sha256_cmd" -c - >/dev/null 2>&1; then
            echo "  - $file (modified)" >&2
          fi
        else
          echo "  - $file (new)" >&2
        fi
      fi
    done
  fi
  # The runfiles trees of the tools are only (re-)created when the bazel_env
  # target's helper action actually executes, which it doesn't if the build is
  # an incremental action cache hit (its no-cache tag only disables the remote
  # and disk caches). Delete its output so that the build below re-executes it
  # and Bazel re-verifies and, if necessary, repairs the runfiles trees of all
  # tools, e.g. after a cache cleaner deleted files from the output base.
  rm -f "${own_dir}/{{all_tools_path}}"
  # Run bazel from the source workspace to ensure it can find the WORKSPACE/MODULE file.
  # 'bazel run' repoints the package-scoped symlink if the output directory moved.
  # Redirect stdout to stderr so build logs don't pollute stdout and break piping.
  (cd "$watch_base" && "${BAZEL:-bazel}" run {{bazel_env_label}} -- update-symlink >&2)
  tmp=$(mktemp)
  trap 'rm -f "$tmp"' EXIT INT TERM
  awk '
    NR==FNR { files[$0]=1; next }
    {
      match($0, /^[^ ]+ +/)
      filepath = substr($0, RSTART + RLENGTH)
      if (!(filepath in files)) print
    }
  ' <(printf "%s\n" "${files_to_watch[@]}") "$lock_file" > "$tmp" 2>/dev/null || true
  "$sha256_cmd" "${files_to_watch[@]}" >> "$tmp"
  mv "$tmp" "$lock_file"
  BAZEL_ENV_INTERNAL_EXEC=True exec "$own_path" "$@"
fi

# Set up an environment similar to 'bazel run' to support tools designed to be
# run with it.
# Since tools may cd into BUILD_WORKSPACE_DIRECTORY, ensure that RUNFILES_DIR
# is absolute.
export RUNFILES_DIR="${own_path}.runfiles"
# Also set legacy RUNFILES variables for compatibility with runfiles logic that
# predates the runfiles library (e.g. in rules_js).
export RUNFILES="${RUNFILES_DIR}"
export JAVA_RUNFILES="${RUNFILES_DIR}"
export PYTHON_RUNFILES="${RUNFILES_DIR}"
# Let rules_js' js_binary work by not having it try to cd into BINDIR.
export JS_BINARY__NO_CD_BINDIR=1
# Let rules_js's js_binary work by allowing it to follow symlinks outside of sandbox.
export JS_BINARY__PATCH_NODE_FS=0
# Environment of the executable target or of the toolchain providing the tool.
{{extra_env}}

# Fails unless the Xcode with the given developer directory has the given
# version in one of the forms Bazel's xcode-locator accepts: X, X.Y, X.Y.Z,
# X.Y.Z.<build> or <build>.
_bazel__check_xcode_version() {
  local developer_dir="$1"
  local requested_version="$2"
  local version_plist="$developer_dir/../version.plist"
  local version build
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$version_plist" 2>/dev/null)" || version=""
  build="$(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$version_plist" 2>/dev/null)" || build=""
  # Expand the version to three components, as xcode-locator does.
  case "$version" in
    "" | *.*.*) ;;
    *.*) version="$version.0" ;;
    *) version="$version.0.0" ;;
  esac
  local full_version="$version${build:+.$build}"
  if [[ -n "$version" ]] && [[ "$requested_version" == "$build" || "$full_version" == "$requested_version" || "$full_version" == "$requested_version".* ]]; then
    return
  fi
  echo "Bazel builds with Xcode $requested_version, but the Xcode selected via xcode-select at $developer_dir has version ${full_version:-unknown}." >&2
  echo "Select a matching Xcode with 'sudo xcode-select --switch <path>' or set DEVELOPER_DIR." >&2
  exit 1
}

# For actions whose environment requests an Xcode version and an Apple SDK, as
# the Apple C++ toolchain's does, Bazel's local executor derives DEVELOPER_DIR
# and SDKROOT at execution time. Mirror this so that the toolchain's compiler
# wrapper, which requires both, also works when invoked directly.
if [[ -n "${XCODE_VERSION_OVERRIDE:-}" && -z "${DEVELOPER_DIR:-}" ]]; then
  if [[ "$XCODE_VERSION_OVERRIDE" == /* ]]; then
    DEVELOPER_DIR="$XCODE_VERSION_OVERRIDE"
  else
    # Unlike Bazel, which locates the Xcode with the requested version, only
    # use the one selected via xcode-select, but fail if it isn't the Xcode
    # Bazel builds with.
    DEVELOPER_DIR="$(xcode-select --print-path)"
    _bazel__check_xcode_version "$DEVELOPER_DIR" "$XCODE_VERSION_OVERRIDE"
  fi
  export DEVELOPER_DIR
fi
if [[ -n "${APPLE_SDK_PLATFORM:-}" && -z "${SDKROOT:-}" ]]; then
  apple_sdk="$(echo "$APPLE_SDK_PLATFORM" | tr '[:upper:]' '[:lower:]')${APPLE_SDK_VERSION_OVERRIDE:-}"
  SDKROOT="$(xcrun --sdk "$apple_sdk" --show-sdk-path)"
  export SDKROOT
fi

BUILD_WORKING_DIRECTORY="$(pwd)"
export BUILD_WORKING_DIRECTORY

BUILD_WORKSPACE_DIRECTORY="$workspace_path"
export BUILD_WORKSPACE_DIRECTORY

case "{{rlocation_path}}" in
  /*) bin_path="{{rlocation_path}}" ;;
  *) bin_path="$RUNFILES_DIR/{{rlocation_path}}" ;;
esac
exec "$bin_path" {{extra_args}} "$@"

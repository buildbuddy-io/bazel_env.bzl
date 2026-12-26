<!-- Generated with Stardoc: http://skydoc.bazel.build -->



<a id="bazel_env"></a>

## bazel_env

<pre>
load("@bazel_env.bzl", "bazel_env")

bazel_env(*, <a href="#bazel_env-name">name</a>, <a href="#bazel_env-tools">tools</a>, <a href="#bazel_env-toolchains">toolchains</a>, <a href="#bazel_env-watch_dirs">watch_dirs</a>, <a href="#bazel_env-watch_files">watch_files</a>, <a href="#bazel_env-status_hook">status_hook</a>, <a href="#bazel_env-kwargs">**kwargs</a>)
</pre>

Makes Bazel-managed tools and toolchains available under stable paths.

Build this target to make the given tools and toolchains available under stable,
platform-independent paths:

* tools are staged in `bazel-out/bazel_env-opt/bin/path/to/pkg/name/bin`
* toolchains are staged in `bazel-out/bazel_env-opt/bin/path/to/pkg/name/toolchains`

The `bin` directory is regenerated as a whole on each build, so tools removed from `tools`
also disappear from `PATH` with the next build.

Run this target with `bazel run` for instructions on how to make the tools available on `PATH`
using [`direnv`](https://direnv.net/). This also prints a list of all tools and toolchains.


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="bazel_env-name"></a>name |  The name of the rule.   |  none |
| <a id="bazel_env-tools"></a>tools |  A dictionary mapping tool names to their targets or paths. The name is used as the basename of the tool in the `bin` directory and will be available on `PATH`.<br><br>If a target is provided, the corresponding executable is staged in the `bin` directory together with its runfiles.<br><br>If a path is provided, Make variables provided by `toolchains` are expanded in it and all the files of referenced toolchains are staged as runfiles. If a referenced toolchain is a C++ toolchain, the tool runs with the environment Bazel sets for its compile actions, which compiler wrappers such as the one of the Apple C++ toolchain require.   |  `{}` |
| <a id="bazel_env-toolchains"></a>toolchains |  A dictionary mapping toolchain names to their targets. The name is used as the basename of the toolchain directory in the `toolchains` directory. The directory is a symlink to the repository root of the (single) repository containing the toolchain. Only the files of the toolchain target are guaranteed to be present in it.<br><br>With Bazel 9.0.0-pre.20250311.1 and later, toolchain_type targets can be used directly. In older versions, use a "resolved" toolchain target such as `@bazel_tools//tools/cpp:current_cc_toolchain` instead.   |  `{}` |
| <a id="bazel_env-watch_dirs"></a>watch_dirs |  A dictionary mapping tool names to directories that will be monitored by `bazel_env`. When any file within these directories changes, it triggers a rebuild of `bazel_env`. Paths are relative to the workspace root.<br><br>Use the tool name "_common" for directories which are common to all tools.<br><br>This attribute is fully optional. It allows you to provide a heuristic set of directories that approximates what Bazel tracks during the analysis phase. This can significantly improve performance, at the cost of manually maintaining the directory list.<br><br>When changes are detected, a message will be displayed listing the changed files (marked as "modified" or "new") before the rebuild begins.   |  `{}` |
| <a id="bazel_env-watch_files"></a>watch_files |  A dictionary mapping tool names to specific files that will be monitored by `bazel_env`. When any of these files are modified, `bazel_env` will be rebuilt. Paths are relative to the workspace root.<br><br>Use the tool name "_common" for files which are common to all tools.<br><br>Like `watch_dirs`, this attribute is optional. It gives you fine-grained control over rebuild triggers by specifying individual files rather than entire directories. This is useful when only a small set of known files affect the tool's behavior, providing even lower overhead while still mimicking Bazel's file-tracking during the analysis phase.<br><br>When changes are detected, a message will be displayed listing the changed files (marked as "modified" or "new") before the rebuild begins.<br><br>Prefer to use this over the `watch_dirs` attribute for better performance.   |  `{}` |
| <a id="bazel_env-status_hook"></a>status_hook |  An optional executable target to run during `bazel run <label>` (the `status` subcommand) in place of the built-in `direnv` check and setup instructions.<br><br>The status script still creates and updates the package-scoped symlink and handles the `print-path` and `update-symlink` subcommands without invoking the hook. During `status`, the hook runs after the symlink has been updated, so it covers both initial onboarding (before `direnv` or `.envrc` is configured) and regular status runs. If the hook exits with a non-zero status, `status` exits with the same status before printing the tool and toolchain lists; if it exits with 0, the tool and toolchain lists and the shell rehash reminder are printed afterwards.<br><br>The hook runs in the target's package directory under `BUILD_WORKSPACE_DIRECTORY` with its own `args`, `RunEnvironmentInfo` environment variables, and Bazel runfiles discovery environment (`RUNFILES_DIR` or `RUNFILES_MANIFEST_FILE` / `RUNFILES_MANIFEST_ONLY`, plus `JAVA_RUNFILES`, `PYTHON_RUNFILES`, and `RUNFILES`, with Bzlmod repository mapping) configured. In addition, the following environment variables are exported to the hook:<br><br>* `BAZEL_ENV_NAME`: the name of the `bazel_env` target.<br><br>* `BAZEL_ENV_LABEL`: the label of the `bazel_env` target (e.g. `//:bazel_env`).<br><br>* `BAZEL_ENV_DIR`: the absolute path to the package-scoped symlink containing `bin/`   and `toolchains/`.<br><br>* `BAZEL_ENV_SYMLINK_PATH`: the workspace-relative path of the symlink (e.g.   `.bazel_env` or `tools/.bazel_env`).<br><br>* `BAZEL_ENV_MARKER`: the name of the unique marker executable in `$BAZEL_ENV_DIR/bin`,   which can be checked via `type "$BAZEL_ENV_MARKER"` to test whether the bin directory   is on `PATH`.   |  `None` |
| <a id="bazel_env-kwargs"></a>kwargs |  Additional arguments to pass to the main `bazel_env` target. It is usually not necessary to provide any and the target should have private visibility.   |  none |



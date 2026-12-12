load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load(":sha256sum_tool.bzl", _Sha256sumInfo = "Sha256sumInfo")

def _rlocation_path(ctx, file):
    # type: (ctx, File) -> string
    if file.short_path.startswith("../"):
        return file.short_path[3:]
    else:
        return ctx.workspace_name + "/" + file.short_path

def _heuristic_rlocation_path(ctx, path):
    # type: (ctx, string) -> string
    # TODO: Remove this workaround once https://github.com/bazelbuild/rules_cc/pull/901 has been
    # released. rules_cc prefixes tool paths of the C++ toolchain with the package of the
    # toolchain even if they are paths of generated files, which results in non-existent paths
    # such as external/<repo>/bazel-out/<cfg>/bin/external/<repo2>/<pkg>/<file>. Only the
    # observed shape of a toolchain in the root package of an external repository is handled.
    if path.startswith("external/"):
        repo_end = path.find("/", len("external/"))
        if repo_end != -1 and path.startswith("bazel-out/", repo_end + 1):
            path = path[repo_end + 1:]

    if path.startswith("bazel-out/"):
        # Skip over bazel-out/<cfg>/bin.
        path = "/".join(path.split("/")[3:])

    if path.startswith("external/"):
        return path.removeprefix("external/")
    elif path.startswith("../"):
        return path[3:]
    elif path.startswith("/"):
        return path
    elif not path.startswith(ctx.workspace_name + "/"):
        return ctx.workspace_name + "/" + path
    else:
        return path

# Based on:
# https://github.com/bazelbuild/bazel/blob/73b0faff39ed435b3cbeb09c93185b155fbd3e09/src/main/starlark/builtins_bzl/common/cc/cc_helper.bzl#L749C1-L802C27
def _expand_make_variables(expression, vars):
    # type: (string, dict[string, string]) -> tuple[string, dict[string, bool]]
    idx = 0
    last_make_var_end = 0
    result = []
    n = len(expression)
    vars_used = {}
    for _ in range(n):
        if idx >= n:
            break
        if expression[idx] != "$":
            idx += 1
            continue

        idx += 1

        # We've met $$ pattern, so $ is escaped.
        if idx < n and expression[idx] == "$":
            idx += 1
            result.append(expression[last_make_var_end:idx - 1])
            last_make_var_end = idx
            # We might have found a potential start for Make Variable.

        elif idx < n and expression[idx] == "(":
            # Try to find the closing parentheses.
            make_var_start = idx
            make_var_end = make_var_start
            for j in range(idx + 1, n):
                if expression[j] == ")":
                    make_var_end = j
                    break

            # Note we cannot go out of string's bounds here,
            # because of this check.
            # If start of the variable is different from the end,
            # we found a make variable.
            if make_var_start != make_var_end:
                # Some clarifications:
                # *****$(MAKE_VAR_1)*******$(MAKE_VAR_2)*****
                #                   ^       ^          ^
                #                   |       |          |
                #   last_make_var_end  make_var_start make_var_end
                result.append(expression[last_make_var_end:make_var_start - 1])
                make_var = expression[make_var_start + 1:make_var_end]

                # Fail on location expansion.
                if " " in make_var:
                    fail("location expansion such as '$(rlocationpath ...)' is not supported: $({})".format(make_var))
                exp = vars.get(make_var)
                if exp == None:
                    fail("variable $({}) is not defined".format(make_var))
                vars_used[make_var] = True
                result.append(exp)

                # Update indexes.
                idx = make_var_end + 1
                last_make_var_end = idx

    # Add the last substring which would be skipped by for loop.
    if last_make_var_end < n:
        result.append(expression[last_make_var_end:n])

    return "".join(result), vars_used

_COMPILATION_MODE_SETTING = "//command_line_option:compilation_mode"
_CPU_SETTING = "//command_line_option:cpu"
_EXTRA_EXECUTION_PLATFORMS_SETTING = "//command_line_option:extra_execution_platforms"
_HOST_CPU_SETTING = "//command_line_option:host_cpu"
_HOST_PLATFORM_SETTING = "//command_line_option:host_platform"
_PLATFORM_SUFFIX_SETTING = "//command_line_option:platform_suffix"
_ALL_SETTINGS = [
    _COMPILATION_MODE_SETTING,
    _CPU_SETTING,
    _EXTRA_EXECUTION_PLATFORMS_SETTING,
    _HOST_CPU_SETTING,
    _HOST_PLATFORM_SETTING,
    _PLATFORM_SUFFIX_SETTING,
]

def _flip_output_dir_impl(settings, _attr):
    # type: (dict[string, string | list[string]], attr) -> dict[string, string]
    if settings[_CPU_SETTING] != "bazel_env":
        # Force "opt" mode for tools as they aren't rebuilt frequently and should be fast.
        # Force the output directory mnemonic to be the fixed string "bazel_env-opt" on all
        # platforms by using a fake CPU.
        # Important: don't set any settings other than --compilation_mode and --cpu as they
        # would result in an ST hash appended to the output directory name, which must stay
        # "bazel_env-opt". This is verified by tests.
        return settings | {
            _COMPILATION_MODE_SETTING: "opt",
            _CPU_SETTING: "bazel_env",
            _PLATFORM_SUFFIX_SETTING: "",
        }
    else:
        # Switch back to the host CPU for building tools and selecting toolchains. With Bazel 7,
        # they usually shouldn't care about the value of --cpu and "bazel_env" is very unlikely
        # to have a platform mapping, but it's less confusing and potentially better for caching
        # if tool artifacts are under meaningful output directories.
        # Also ensure that the host platform has the highest precedence among the registered
        # execution platforms so that toolchain resolution picks one that runs on the host.
        # Note: We keep the target platform as is so that users can use toolchains with
        # target constraints that are not the host platform, e.g., to have a C++ compiler compile
        # for WASM if that's what the project usually does by setting `--platforms`.
        return settings | {
            _CPU_SETTING: settings[_HOST_CPU_SETTING],
            _EXTRA_EXECUTION_PLATFORMS_SETTING: [settings[_HOST_PLATFORM_SETTING]],
        }

_flip_output_dir = transition(
    implementation = _flip_output_dir_impl,
    inputs = _ALL_SETTINGS,
    outputs = _ALL_SETTINGS,
)

_ToolInfo = provider(fields = ["name", "raw_tool"])
_ToolchainInfo = provider(fields = ["env", "files", "label", "variables"])
_ToolchainFilesInfo = provider(fields = ["files"])
_BinaryArgsInfo = provider(fields = ["args"])
_IsToolchainTypeInfo = provider(fields = ["value"])
_BAZEL_ENV_GENRULE_TAG = "bazel_env.bzl_genrule_tag"

# Requires 9.0.0-pre.20250311.1 or higher to be able to extract the resolved toolchain target out of
# the helper genrule via an aspect. Any such version also supports toolchain_type rules in genrule's
# toolchains attribute (https://github.com/bazelbuild/bazel/commit/0e876b1794d4db58b72949014401d22cc65d94a1).
_TOOLCHAIN_TYPES_SUPPORTED = bazel_features.rules.aspect_propagation_context

def _is_toolchain_type_aspect_impl(_target, ctx):
    # type: (Target, ctx) -> list[Provider]
    is_toolchain_type = ctx.rule.kind == "toolchain_type"
    if is_toolchain_type and not _TOOLCHAIN_TYPES_SUPPORTED:
        fail("toolchain_type targets in bazel_env's toolchains attribute are not supported with this version of Bazel, please upgrade to 9.0.0-pre.20250311.1 or higher")
    return [_IsToolchainTypeInfo(value = is_toolchain_type)]

_is_toolchain_type_aspect = aspect(_is_toolchain_type_aspect_impl)

def _is_toolchain_type_flag_impl(ctx):
    # type: (ctx) -> FeatureFlagInfo
    if _IsToolchainTypeInfo in ctx.attr.target:
        is_toolchain_type = ctx.attr.target[_IsToolchainTypeInfo].value
    else:
        # Aspects don't apply to targets analyzed without a configuration, which includes
        # toolchain_type targets as of https://github.com/bazelbuild/bazel/pull/32216. Since
        # ToolchainTypeInfo isn't exposed to Starlark, assume that such a target is a toolchain
        # type: the only other rules analyzed without a configuration are constraint_setting and
        # constraint_value, which aren't valid toolchains either way.
        is_toolchain_type = True
    return [config_common.FeatureFlagInfo(value = str(is_toolchain_type))]

_is_toolchain_type_flag = rule(
    implementation = _is_toolchain_type_flag_impl,
    attrs = {
        "target": attr.label(
            aspects = [_is_toolchain_type_aspect],
        ),
    },
)

def _cc_toolchain_action_env(ctx, target):
    # type: (ctx, Target) -> dict[string, string]
    """Returns the environment Bazel sets for compile actions that use the given C++ toolchain.

    Compiler wrappers such as the one of the Apple C++ toolchain rely on this environment and thus
    need it to be set also when they are invoked directly via a Make variable such as $(CC).
    """
    if cc_common.CcToolchainInfo not in target:
        return {}
    cc_toolchain = target[cc_common.CcToolchainInfo]
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
    )
    return cc_common.get_environment_variables(
        feature_configuration = feature_configuration,
        action_name = "c-compile",
        variables = cc_common.create_compile_variables(
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
        ),
    )

def _extract_toolchain_info_impl(target, ctx):
    # type: (Target, ctx) -> list[Provider]
    if _BAZEL_ENV_GENRULE_TAG in ctx.rule.attr.tags:
        # The target is the helper genrule we use to dynamically resolve the toolchain type provided
        # by the user. Forward the aspect's provider from the resolved toolchain target.
        toolchain_type_target = ctx.rule.attr.toolchains[0]
        resolved_target = ctx.rule.toolchains[toolchain_type_target.label]
        return [resolved_target[_ToolchainInfo]]

    # This is a resolved toolchain target, either resolved via the genrule trick or specified
    # directly by the user.
    return [
        _ToolchainInfo(
            env = _cc_toolchain_action_env(ctx, target),
            files = target[DefaultInfo].files,
            label = target.label,
            variables = target[platform_common.TemplateVariableInfo].variables if platform_common.TemplateVariableInfo in target else {},
        ),
    ]

_extract_toolchain_info = aspect(
    implementation = _extract_toolchain_info_impl,
    fragments = ["cpp"],
    **(
        # This feature is required to extracted the info of the resolved toolchain target from the
        # helper genrule.
        dict(
            toolchains_aspects = lambda ctx: ctx.rule.attr.toolchains.value if _BAZEL_ENV_GENRULE_TAG in ctx.rule.attr.tags.value else [],
        ) if _TOOLCHAIN_TYPES_SUPPORTED else {}
    )
)

_STRING_TYPE = type("")
_LIST_TYPE = type([])

def _extract_binary_args_impl(target, ctx):
    # type: (Target, ctx) -> list[Provider]
    raw_args = getattr(ctx.rule.attr, "args", [])
    if type(raw_args) != _LIST_TYPE or not all([type(arg) == _STRING_TYPE for arg in raw_args]):
        return [_BinaryArgsInfo(args = [])]

    # Collect targets for location expansion from common dependency attributes.
    # Bazel's RunfilesSupport.computeArgs uses withDataLocations(), which resolves against
    # srcs, deps, and data with rootpath (not execpath) semantics.
    location_targets = []
    for attr_name in ("srcs", "deps", "data"):
        val = getattr(ctx.rule.attr, attr_name, None)
        if val != None and type(val) == _LIST_TYPE:
            location_targets.extend(val)

    return [
        _BinaryArgsInfo(args = [
            ctx.expand_make_variables(
                "args",
                # Rewrite to $(rootpath) to match the rootpath semantics of Bazel's
                # RunfilesSupport.computeArgs (withDataLocations with execPaths=false),
                # since ctx.expand_location expands $(location) to execpath by default.
                ctx.expand_location(
                    arg.replace("$(location ", "$(rootpath ").replace("$(locations ", "$(rootpaths "),
                    location_targets,
                ),
                {},
            )
            for arg in raw_args
        ]),
    ]

_extract_binary_args = aspect(implementation = _extract_binary_args_impl)

def _shell_quote(s):
    # type: (string) -> string
    return "'" + s.replace("'", "'\\''") + "'"

_CHMOD_TOOLCHAIN_TYPE = Label("@rules_coreutils//coreutils/toolchain/chmod:type")

def _tool_impl(ctx):
    # type: (ctx) -> list[Provider]
    name = ctx.label.name.rpartition("/")[-1]
    out = ctx.actions.declare_file(ctx.label.name)

    extra_env = {}
    extra_args = []
    if ctx.attr.path:
        vars = {
            k: v
            for toolchain in ctx.attr.toolchain_targets
            for k, v in toolchain[_ToolchainInfo].variables.items()
        }
        raw_path, used_vars = _expand_make_variables(ctx.attr.path, vars)
        rlocation_path = _heuristic_rlocation_path(ctx, raw_path)

        # The tool needs the files and the action environment of the toolchains whose Make
        # variables its path references.
        transitive_files = []
        for toolchain in ctx.attr.toolchain_targets:
            toolchain_info = toolchain[_ToolchainInfo]
            if any([key in used_vars for key in toolchain_info.variables.keys()]):
                transitive_files.append(toolchain_info.files)
                extra_env |= toolchain_info.env
        runfiles = ctx.runfiles(transitive_files = depset(transitive = transitive_files))
    else:
        # There is only ever a single target, the attribute only takes an array value because of the transition.
        target = ctx.attr.target[0]

        rlocation_path = _rlocation_path(ctx, ctx.executable.target)

        runfiles = ctx.runfiles(ctx.files.target)
        runfiles = runfiles.merge(target[DefaultInfo].default_runfiles)

        if RunEnvironmentInfo in target:
            extra_env = target[RunEnvironmentInfo].environment

        if _BinaryArgsInfo in target:
            extra_args = target[_BinaryArgsInfo].args

    sha256sum = ctx.attr._sha256sum[0][_Sha256sumInfo]

    runfiles = runfiles.merge(sha256sum.default_runfiles)

    # Path of the helper action output of the bazel_env target (see
    # _bazel_env_rule_impl) relative to the directory containing the launcher.
    # It is built from ".." segments instead of stripping path suffixes so
    # that it also resolves correctly if the launcher is invoked through a
    # symlink to the bin directory.
    bazel_env_name = ctx.label.name.removesuffix("/tools/" + name)
    all_tools_path = "/".join(
        [".."] * (2 + bazel_env_name.count("/")) + [bazel_env_name + "_all_tools"],
    )

    # Workspace-root-relative path of this launcher when it is reached through
    # the package-scoped symlink maintained by the status script. The launcher
    # matches it as an exact suffix of its own path to derive the workspace
    # root.
    symlink_suffix = "." + ctx.label.name
    if ctx.label.package:
        symlink_suffix = ctx.label.package + "/" + symlink_suffix

    ctx.actions.expand_template(
        template = ctx.file._launcher,
        output = out,
        is_executable = True,
        substitutions = {
            "{{all_tools_path}}": all_tools_path,
            "{{bazel_env_label}}": str(ctx.label).removeprefix("@@").removesuffix("/tools/" + name),
            "{{symlink_suffix}}": symlink_suffix,
            "{{rlocation_path}}": rlocation_path,
            "{{sha256sum_rlocation_path}}": _rlocation_path(ctx, sha256sum.executable),
            "{{extra_env}}": "\n".join([
                "export {}={}".format(k, repr(v))
                for k, v in extra_env.items()
            ]),
            "{{extra_args}}": " ".join([_shell_quote(arg) for arg in extra_args]),
        },
    )

    return [
        DefaultInfo(
            executable = out,
            runfiles = runfiles,
        ),
        _ToolInfo(
            name = name,
            raw_tool = ctx.attr.raw_tool,
        ),
    ]

_tool = rule(
    implementation = _tool_impl,
    attrs = {
        "target": attr.label(
            allow_files = True,
            aspects = [_extract_binary_args],
            cfg = _flip_output_dir,
            executable = True,
        ),
        "path": attr.string(),
        "raw_tool": attr.string(),
        "toolchain_targets": attr.label_list(
            cfg = _flip_output_dir,
            aspects = [_extract_toolchain_info],
        ),
        "_launcher": attr.label(
            allow_single_file = True,
            cfg = _flip_output_dir,
            default = ":launcher.sh.tpl",
            executable = True,
        ),
        # The launcher runs sha256sum on the host machine, so its toolchain has to be resolved
        # with the host platform as the highest-precedence execution platform. _tool itself can't
        # force this via its own configuration without adding an ST hash to the "bazel_env-opt"
        # output directory, so it instead depends on the resolving rule via the _flip_output_dir
        # transition, which restores the host platform's precedence.
        "_sha256sum": attr.label(
            cfg = _flip_output_dir,
            default = ":sha256sum_tool",
        ),
    },
    executable = True,
)

def _toolchain_impl(ctx):
    # type: (ctx) -> list[Provider]
    toolchain_name = ctx.label.name.rpartition("/")[-1]

    toolchain_info = ctx.attr.target[0][_ToolchainInfo]
    repos = {file.owner.workspace_root: None for file in toolchain_info.files.to_list()}
    if not repos:
        fail(
            "toolchain target",
            toolchain_info.label,
            "for '{}' has no files".format(toolchain_name),
        )
    if len(repos) > 1:
        fail(
            "toolchain target",
            toolchain_info.label,
            "for '{}' has files from different repositories: {}".format(
                toolchain_name,
                ", ".join(repos.keys()),
            ),
        )
    single_repo = repos.keys()[0]

    # bazel_env/toolchains/jdk --> 2 segments as symlink resolution is relative to the parent of jdk
    up_to_output_base_segments = ctx.label.name.count("/")

    # pkg/foo --> 2 segments, pkg --> 1 segment, but the root package should be counted as 0 segments
    up_to_output_base_segments += ctx.label.package.count("/") + 1 if ctx.label.package else 0

    # bazel-out/k8-fastbuild/bin --> 3 segments
    up_to_output_base_segments += ctx.bin_dir.path.count("/") + 1

    # execroot/<workspace_name> --> 2 segments
    up_to_output_base_segments += 2

    out = ctx.actions.declare_symlink(ctx.label.name)
    ctx.actions.symlink(output = out, target_path = up_to_output_base_segments * "../" + single_repo)

    return [
        DefaultInfo(files = depset([out])),
        # The symlink action doesn't consume the files it points to, so they are forwarded to the
        # bazel_env rule, which stages them (see _bazel_env_rule_impl).
        _ToolchainFilesInfo(files = toolchain_info.files),
    ]

_toolchain = rule(
    implementation = _toolchain_impl,
    attrs = {
        "target": attr.label(
            cfg = _flip_output_dir,
            aspects = [_extract_toolchain_info],
        ),
    },
)

# Populates the PATH-facing bin directory (a tree artifact) with a trampoline script per tool
# plus the marker script used by the status script to detect whether the directory is on PATH.
# The trampolines exec the real launchers, which live under <name>/tools/ as individual
# artifacts: launchers cannot live in the tree artifact themselves as Bazel materializes their
# runfiles trees next to them, which isn't possible within a tree artifact.
# $0 is always a filesystem path (absolute, or relative to $PWD), never a bare name, even when
# the trampoline is found via PATH lookup: a spawner has to resolve a bare name to a path before
# it can execve() the file, and for a #! script the kernel passes that resolved path to the
# interpreter as the script operand, replacing the caller's argv[0].
# The single `%` strips the shortest matching suffix, i.e., the final /bin/<tool> segment, not
# the /bin/ segment of the bazel-out bin directory.
_ASSEMBLE_BIN_DIR_COMMAND = """\
set -euo pipefail
chmod="$1"
out="$2"
marker="$3"
shift 3
marker_content='#!/usr/bin/env bash
exit 0'
printf '%s\\n' "$marker_content" > "$out/$marker"
trampoline='#!/usr/bin/env bash
case "$0" in
  /*) own_path="$0" ;;
  *) own_path="$PWD/$0" ;;
esac
exec "${own_path%/bin/*}/tools/@TOOL@" "$@"'
for tool in "$@"; do
  printf '%s\\n' "${trampoline//@TOOL@/$tool}" > "$out/$tool"
done
"$chmod" +x "$out"/*
"""

def _bazel_env_rule_impl(ctx):
    # type: (ctx) -> list[Provider]
    # The launcher deletes this output before an auto-rebuild to force the
    # action below to re-execute, which makes Bazel re-verify the runfiles
    # trees of all tools. Keep the name in sync with the {{all_tools_path}}
    # substitution in _tool_impl.
    implicit_out = ctx.actions.declare_file(ctx.label.name + "_all_tools")

    # The toolchain directories are symlinks to the roots of external repos, but a fetched repo
    # isn't necessarily materialized on disk: with --experimental_remote_repo_contents_cache, the
    # files of a repo that was a remote cache hit are only downloaded when Bazel reads them or a
    # local action consumes them. Stage the toolchain files as inputs of this local action so that
    # the toolchain directories don't contain dangling paths.
    transitive_inputs = [toolchain[DefaultInfo].files for toolchain in ctx.attr.toolchain_targets]
    transitive_inputs += [
        toolchain[_ToolchainFilesInfo].files
        for toolchain in ctx.attr.toolchain_targets
    ]
    direct_inputs = ctx.files.tool_dirs + ctx.files.tool_files
    tools = [tool[DefaultInfo].files_to_run for tool in ctx.attr.tool_targets]
    ctx.actions.run_shell(
        outputs = [implicit_out],
        inputs = depset(direct_inputs, transitive = transitive_inputs),
        tools = tools,
        # Use the bash builtin `:` (true) with output redirection instead of
        # `touch`, which is an external command that requires PATH. Unpatched
        # Bazel binaries (e.g. via bazelisk on NixOS) run shell actions with a
        # stripped environment where external commands are not available.
        command = """: > "$1" """,
        arguments = [implicit_out.path],
        # Run this action locally to force the runfiles directories for the tools to be created even
        # with --nobuild_runfile_links.
        execution_requirements = {
            "no-cache": "",
            "no-remote": "",
            "no-sandbox": "",
        },
    )

    tool_infos = [tool[_ToolInfo] for tool in ctx.attr.tool_targets]
    tool_name_pad = max([len(tool_info.name) for tool_info in tool_infos] + [0])

    # The bin directory is a single tree artifact so that Bazel replaces it wholesale and a
    # build never leaves trampolines of removed tools behind on PATH. The action intentionally
    # only depends on the tool *names*, not the launchers, so it only reruns when the tool set
    # changes.
    bin_dir = ctx.actions.declare_directory(ctx.label.name + "/bin")
    chmod = ctx.toolchains[_CHMOD_TOOLCHAIN_TYPE]
    assemble_args = ctx.actions.args()
    assemble_args.add(chmod.run.executable)
    assemble_args.add(bin_dir.path)
    assemble_args.add(ctx.attr.unique_marker_name)
    assemble_args.add_all([tool_info.name for tool_info in tool_infos])
    ctx.actions.run_shell(
        outputs = [bin_dir],
        tools = [chmod.run],
        command = _ASSEMBLE_BIN_DIR_COMMAND,
        arguments = [assemble_args],
        toolchain = _CHMOD_TOOLCHAIN_TYPE,
        mnemonic = "BazelEnvBinDir",
    )

    toolchain_infos = [struct(
        name = toolchain.label.name.rpartition("/")[-1],
        path = toolchain[DefaultInfo].files.to_list()[0].path,
    ) for toolchain in ctx.attr.toolchain_targets]
    toolchain_name_pad = max([len(toolchain_info.name) for toolchain_info in toolchain_infos] + [0])

    status_script = ctx.actions.declare_file(ctx.label.name + ".sh")

    symlink_name = ".{}".format(ctx.label.name)

    # Path of the symlink relative to the workspace root, for use in the
    # workspace-root .envrc file and in displayed paths.
    symlink_path = symlink_name if not ctx.label.package else ctx.label.package + "/" + symlink_name

    has_status_hook = bool(ctx.attr.status_hook)
    status_hook_rlocation_path = ""
    status_hook_env = {}
    status_hook_args = []
    runfiles = None
    if has_status_hook:
        # There is only ever a single target; the attribute is a list because of the transition.
        hook_target = ctx.attr.status_hook[0]
        hook_exe = ctx.executable.status_hook
        status_hook_rlocation_path = _rlocation_path(ctx, hook_exe)

        runfiles = ctx.runfiles(files = [hook_exe] + ctx.files.status_hook)
        runfiles = runfiles.merge(hook_target[DefaultInfo].default_runfiles)
        runfiles = runfiles.merge(ctx.attr.runfiles_lib[DefaultInfo].default_runfiles)

        if RunEnvironmentInfo in hook_target:
            status_hook_env = hook_target[RunEnvironmentInfo].environment
        if _BinaryArgsInfo in hook_target:
            status_hook_args = hook_target[_BinaryArgsInfo].args

    ctx.actions.expand_template(
        template = ctx.file._status,
        output = status_script,
        is_executable = True,
        substitutions = {
            "{{package_path}}": ctx.label.package,
            "{{name}}": ctx.label.name,
            "{{name_quoted}}": _shell_quote(ctx.label.name),
            "{{label}}": str(ctx.label).removeprefix("@@"),
            "{{label_quoted}}": _shell_quote(str(ctx.label).removeprefix("@@")),
            "{{bin_dir}}": bin_dir.path,
            "{{unique_name_tool}}": ctx.attr.unique_marker_name,
            "{{unique_name_tool_quoted}}": _shell_quote(ctx.attr.unique_marker_name),
            "{{has_tools}}": str(bool(tool_infos)),
            "{{symlink_name}}": symlink_name,
            "{{symlink_path}}": symlink_path,
            "{{symlink_path_quoted}}": _shell_quote(symlink_path),
            "{{has_status_hook}}": str(has_status_hook),
            "{{status_hook_rlocation_path}}": _shell_quote(status_hook_rlocation_path),
            "{{status_hook_env}}": "\n".join([
                "export {}={}".format(k, _shell_quote(v))
                for k, v in status_hook_env.items()
            ]),
            "{{status_hook_args}}": " ".join([_shell_quote(arg) for arg in status_hook_args]),
            "{{tools}}": "\n".join(
                [
                    "  * {}:{} {}".format(tool_info.name, (tool_name_pad - len(tool_info.name)) * " ", tool_info.raw_tool)
                    for tool_info in tool_infos
                ],
            ),
            "{{has_toolchains}}": str(bool(ctx.attr.toolchain_targets)),
            "{{toolchains}}": "\n".join(
                [
                    "  * {}:{} {}/toolchains/{}".format(toolchain_info.name, (toolchain_name_pad - len(toolchain_info.name)) * " ", symlink_path, toolchain_info.name)
                    for toolchain_info in toolchain_infos
                ],
            ),
        },
    )

    default_info_kwargs = {}
    if runfiles != None:
        default_info_kwargs["runfiles"] = runfiles

    return [
        DefaultInfo(
            executable = status_script,
            files = depset([implicit_out, bin_dir]),
            **default_info_kwargs
        ),
    ]

_bazel_env_rule = rule(
    cfg = _flip_output_dir,
    implementation = _bazel_env_rule_impl,
    attrs = {
        "tool_dirs": attr.label_list(allow_files = True),
        "tool_files": attr.label_list(allow_files = True),
        "unique_marker_name": attr.string(),
        "tool_targets": attr.label_list(
            providers = [_ToolInfo],
        ),
        "toolchain_targets": attr.label_list(
            aspects = [_extract_toolchain_info],
        ),
        "status_hook": attr.label(
            allow_files = True,
            aspects = [_extract_binary_args],
            cfg = _flip_output_dir,
            executable = True,
        ),
        "runfiles_lib": attr.label(),
        "_status": attr.label(
            allow_single_file = True,
            cfg = "target",
            default = ":status.sh.tpl",
            executable = True,
        ),
    },
    executable = True,
    toolchains = [_CHMOD_TOOLCHAIN_TYPE],
)

_FORBIDDEN_TOOL_NAMES = ["direnv", "bazel", "bazelisk"]

def _write_watch_dirs(name, tool_name, dirs):
    watch_file = name + "/tools/_{}_watch_dirs".format(tool_name)
    write_file(
        name = watch_file,
        out = watch_file + ".txt",
        content = [" " + " ".join(dirs) + " "],
        is_executable = False,
        visibility = ["//visibility:private"],
        tags = ["manual"],
    )
    return watch_file

def _write_watch_files(name, tool_name, files):
    watch_file = name + "/tools/_{}_watch_files".format(tool_name)
    write_file(
        name = watch_file,
        out = watch_file + ".txt",
        content = [" " + " ".join(files) + " "],
        is_executable = False,
        visibility = ["//visibility:private"],
        tags = ["manual"],
    )
    return watch_file

def bazel_env(*, name, tools = {}, toolchains = {}, watch_dirs = {}, watch_files = {}, status_hook = None, **kwargs):
    # type: (string, dict[string, string | Label], dict[string, string | Label], dict[string, list[string]], dict[string, list[string]], string | Label | None) -> None
    """Makes Bazel-managed tools and toolchains available under stable paths.

    Build this target to make the given tools and toolchains available under stable,
    platform-independent paths:

    * tools are staged in `bazel-out/bazel_env-opt/bin/path/to/pkg/name/bin`
    * toolchains are staged in `bazel-out/bazel_env-opt/bin/path/to/pkg/name/toolchains`

    The `bin` directory is regenerated as a whole on each build, so tools removed from `tools`
    also disappear from `PATH` with the next build.

    Run this target with `bazel run` for instructions on how to make the tools available on `PATH`
    using [`direnv`](https://direnv.net/). This also prints a list of all tools and toolchains.

    Args:
        name: The name of the rule.

        tools: A dictionary mapping tool names to their targets or paths. The name is used as the
            basename of the tool in the `bin` directory and will be available on `PATH`.

            If a target is provided, the corresponding executable is staged in the `bin` directory
            together with its runfiles.

            If a path is provided, Make variables provided by `toolchains` are expanded in it and
            all the files of referenced toolchains are staged as runfiles. If a referenced toolchain
            is a C++ toolchain, the tool runs with the environment Bazel sets for its compile
            actions, which compiler wrappers such as the one of the Apple C++ toolchain require.

        toolchains: A dictionary mapping toolchain names to their targets. The name is used as the
            basename of the toolchain directory in the `toolchains` directory. The directory is
            a symlink to the repository root of the (single) repository containing the toolchain.
            Only the files of the toolchain target are guaranteed to be present in it.

            With Bazel 9.0.0-pre.20250311.1 and later, toolchain_type targets can be used directly.
            In older versions, use a "resolved" toolchain target such as
            `@bazel_tools//tools/cpp:current_cc_toolchain` instead.

        watch_dirs: A dictionary mapping tool names to directories that will be monitored by
            `bazel_env`. When any file within these directories changes, it triggers
            a rebuild of `bazel_env`. Paths are relative to the workspace root.

            Use the tool name "_common" for directories which are common to all tools.

            This attribute is fully optional. It allows you to provide a heuristic
            set of directories that approximates what Bazel tracks during the
            analysis phase. This can significantly improve performance,
            at the cost of manually maintaining the directory list.

            When changes are detected, a message will be displayed listing the changed
            files (marked as "modified" or "new") before the rebuild begins.

        watch_files: A dictionary mapping tool names to specific files that will be monitored
            by `bazel_env`. When any of these files are modified, `bazel_env` will
            be rebuilt. Paths are relative to the workspace root.

            Use the tool name "_common" for files which are common to all tools.

            Like `watch_dirs`, this attribute is optional. It gives you fine-grained
            control over rebuild triggers by specifying individual files rather than
            entire directories. This is useful when only a small set of known files
            affect the tool's behavior, providing even lower overhead while still
            mimicking Bazel's file-tracking during the analysis phase.

            When changes are detected, a message will be displayed listing the changed
            files (marked as "modified" or "new") before the rebuild begins.

            Prefer to use this over the `watch_dirs` attribute for better performance.

        status_hook: An optional executable target to run during `bazel run <label>` (the `status`
            subcommand) in place of the built-in `direnv` check and setup instructions.

            The status script still creates and updates the package-scoped symlink and handles the
            `print-path` and `update-symlink` subcommands without invoking the hook. During
            `status`, the hook runs after the symlink has been updated, so it covers both initial
            onboarding (before `direnv` or `.envrc` is configured) and regular status runs. If the
            hook exits with a non-zero status, `status` exits with the same status before printing
            the tool and toolchain lists; if it exits with 0, the tool and toolchain lists and the
            shell rehash reminder are printed afterwards.

            The hook runs in the target's package directory under `BUILD_WORKSPACE_DIRECTORY` with
            its own `args`, `RunEnvironmentInfo` environment variables, and Bazel runfiles
            discovery environment (`RUNFILES_DIR` or `RUNFILES_MANIFEST_FILE` /
            `RUNFILES_MANIFEST_ONLY`, plus `JAVA_RUNFILES`, `PYTHON_RUNFILES`, and `RUNFILES`, with
            Bzlmod repository mapping) configured. In addition, the following environment variables
            are exported to the hook:

            * `BAZEL_ENV_NAME`: the name of the `bazel_env` target.

            * `BAZEL_ENV_LABEL`: the label of the `bazel_env` target (e.g. `//:bazel_env`).

            * `BAZEL_ENV_DIR`: the absolute path to the package-scoped symlink containing `bin/`
              and `toolchains/`.

            * `BAZEL_ENV_SYMLINK_PATH`: the workspace-relative path of the symlink (e.g.
              `.bazel_env` or `tools/.bazel_env`).

            * `BAZEL_ENV_MARKER`: the name of the unique marker executable in `$BAZEL_ENV_DIR/bin`,
              which can be checked via `type "$BAZEL_ENV_MARKER"` to test whether the bin directory
              is on `PATH`.

        **kwargs: Additional arguments to pass to the main `bazel_env` target. It is usually not
            necessary to provide any and the target should have private visibility.
    """
    tool_targets = []
    toolchain_targets = []
    toolchain_info_targets = {}

    # This name is supposed to be unique in PATH on a best-effort basis. If it isn't unique,
    # status.sh may fail to detect that direnv isn't set up correctly - it looks for this tool
    # in PATH to determine if the environment is active.
    unique_suffix = "_bazel_env_marker_{}_{}_{}_{}".format(
        native.module_name(),
        native.module_version(),
        native.package_name(),
        name,
    ).replace("/", "-")

    for toolchain_name, toolchain in toolchains.items():
        if not toolchain_name:
            fail("empty toolchain names are not allowed")
        toolchain_target_name = name + "/toolchains/" + toolchain_name

        # Use the special capability of genrule to dynamically resolve toolchain types specified in
        # its toolchains attribute to give the same power to bazel_env.
        genrule_or_toolchain_name = name + ".genrule_or_toolchain." + toolchain_name
        toolchain_genrule_name = name + ".helper_genrule." + toolchain_name
        is_toolchain_type_flag_name = name + ".is_toolchain_type_flag." + toolchain_name
        is_toolchain_type_name = name + ".is_toolchain_type." + toolchain_name
        toolchain_targets.append(toolchain_target_name)
        toolchain_info_targets[genrule_or_toolchain_name] = toolchain_name

        _is_toolchain_type_flag(
            name = is_toolchain_type_flag_name,
            target = toolchain,
            visibility = ["//visibility:private"],
            tags = ["manual"],
        )
        native.config_setting(
            name = is_toolchain_type_name,
            flag_values = {
                is_toolchain_type_flag_name: str(True),
            },
            visibility = ["//visibility:private"],
            tags = ["manual"],
        )
        native.genrule(
            name = toolchain_genrule_name,
            outs = [toolchain_genrule_name + ".txt"],
            # This genrule is never built and tagged as manual, but if a user
            # ends up requesting it, it should not fail. Use the bash builtin
            # `:` instead of `touch` to avoid depending on PATH.
            cmd = ": > $@",
            toolchains = [toolchain],
            visibility = ["//visibility:private"],
            tags = [
                _BAZEL_ENV_GENRULE_TAG,
                "manual",
            ],
        )
        native.alias(
            name = genrule_or_toolchain_name,
            actual = select({
                native.package_relative_label(is_toolchain_type_name): ":" + toolchain_genrule_name,
                "//conditions:default": toolchain,
            }),
            visibility = ["//visibility:private"],
            tags = ["manual"],
        )
        _toolchain(
            name = toolchain_target_name,
            target = ":" + genrule_or_toolchain_name,
            visibility = ["//visibility:private"],
            tags = ["manual"],
        )

    tool_dirs = []
    tool_files = []
    common = "_common"

    if common in watch_dirs:
        tool_dirs.append(_write_watch_dirs(name, common, watch_dirs[common]))
    if common in watch_files:
        tool_files.append(_write_watch_files(name, common, watch_files[common]))

    for tool_name, tool in tools.items():
        if not tool_name:
            fail("empty tool names are not allowed")
        if "/" in tool_name:
            fail("tool names must not contain '/', got '{}'".format(tool_name))
        if tool_name in _FORBIDDEN_TOOL_NAMES:
            fail("tool name '{}' is forbidden".format(tool_name))
        tool_kwargs = {}
        is_str = type(tool) == type("")
        if is_str and "$" in tool:
            tool_kwargs["path"] = tool
        elif is_str and tool.startswith("/") and not tool.startswith("//"):
            fail("absolute paths are not supported, got '{}' for tool '{}'".format(tool, tool_name))
        else:
            tool_kwargs["target"] = tool

        tool_target_name = name + "/tools/" + tool_name
        tool_targets.append(tool_target_name)
        _tool(
            name = tool_target_name,
            raw_tool = str(tool),
            toolchain_targets = toolchain_info_targets,
            visibility = ["//visibility:private"],
            tags = ["manual"],
            **tool_kwargs
        )
        if tool_name in watch_dirs:
            tool_dirs.append(_write_watch_dirs(name, tool_name, watch_dirs[tool_name]))
        if tool_name in watch_files:
            tool_files.append(_write_watch_files(name, tool_name, watch_files[tool_name]))

    _bazel_env_rule(
        name = name,
        tool_dirs = tool_dirs,
        tool_files = tool_files,
        unique_marker_name = unique_suffix,
        tool_targets = tool_targets,
        toolchain_targets = toolchain_targets,
        status_hook = status_hook,
        runfiles_lib = Label("@bazel_tools//tools/bash/runfiles") if status_hook != None else None,
        **kwargs
    )

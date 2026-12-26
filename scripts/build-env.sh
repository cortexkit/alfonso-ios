# Sourced by the scripts that run xcodebuild for tests, so a build and its
# tests work from every checkout of this repository: the main one, a worktree
# beside it, CI's workspace, and an agent's sandboxed worker checkout elsewhere
# on disk. Run it from inside the checkout.

# Interface Builder compiles asset catalogs in actool's own process instead of
# handing them to a shared ibtoold helper. A helper started from an agent's
# sandboxed command outlives that command, keeps its sandbox, and breaks later
# builds on the macOS machine; measured on 23 Oct 2026 (an investigation in the ignored
# .cortexkit/internal-docs/investigations folder): with this set, no helper
# was left, and without it two sandboxed ones were, at no measurable build
# cost. A value the caller already set is left alone.
export IBToolNeverDeque="${IBToolNeverDeque:-1}"

build_env_top="$(git rev-parse --show-toplevel)"

# Two builds at a time for this user. scripts/bin/xcodebuild waits for one of
# two shared build slots and then runs the real xcodebuild; putting its folder
# first on PATH sends every later `xcodebuild`, including one run under
# `timeout`, through it. See that script for why and for its exceptions.
case ":$PATH:" in
  *":$build_env_top/scripts/bin:"*) ;;
  *) export PATH="$build_env_top/scripts/bin:$PATH" ;;
esac
unset build_env_top

# Xcode's own sandboxes. Xcode runs package manifests, package plugins and
# Swift macros each inside a sandbox it starts, and macOS refuses to start a
# sandbox inside a process whose own sandbox profile has even one deny rule, as
# every worker's does. In a sandboxed worker, every build then fails
# ("sandbox_apply: Operation not permitted"). Where that refusal happens,
# XCODE_SANDBOX_ARGS turns Xcode's sandboxes off; the worker's own sandbox
# still bounds what those steps can do. Such a worker can't read
# GitHub credentials either, so its packages resolve only from the local package
# cache, at the versions the project already pins. Everywhere else the array is
# empty and Xcode keeps its sandboxes. Expand it as
# ${XCODE_SANDBOX_ARGS[@]+"${XCODE_SANDBOX_ARGS[@]}"}, because macOS's bash 3.2
# treats an empty array as unbound under `set -u`.
XCODE_SANDBOX_ARGS=()
if command -v sandbox-exec >/dev/null 2>&1 \
   && ! sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1; then
  XCODE_SANDBOX_ARGS=(
    -IDEPackageSupportDisableManifestSandbox=1
    -IDEPackageSupportDisablePluginExecutionSandbox=1
    -skipPackageUpdates
    -onlyUsePackageVersionsFromResolvedFile
    'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox'
  )
  echo "==> this process can't start nested sandboxes; building with Xcode's own sandboxes off" >&2
fi

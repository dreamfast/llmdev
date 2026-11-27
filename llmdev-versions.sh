#!/bin/sh
# llmdev tool manifest. Prints one "tool version" line per installed tool
# for ./llmdev --info. A missing tool means its BUILD_* gate was off, so it
# is skipped silently.

# Print the tool name and the first line of its version command. The line
# always ends here, so a tool that prints nothing cannot glue itself to the
# next one. Extra args pass through for tools that differ from --version.
v() {
  if command -v "$1" >/dev/null 2>&1; then
    n="$1"
    shift
    ver="$("${n}" "$@" 2>/dev/null | head -1)"
    # xclip prints its version to stderr and nothing to stdout.
    [ -n "${ver}" ] || ver="$("${n}" "$@" 2>&1 >/dev/null | head -1)"
    printf '%s %s\n' "${n}" "${ver}"
  fi
}

v pi --version
v go version
v gcc --version
v autoconf --version
v automake --version
v libtoolize --version
v meson --version
v ninja --version
v flex --version
v bison --version
v gawk --version
v makeinfo --version
v gopls version
v golangci-lint version
v gosec --version
v gitea-mcp --version
v node --version
v bun --version
v tsc --version
v pnpm --version
v php --version
v composer --version
v python3 --version
v uv --version
v ruff --version
v mypy --version
v black --version
v pytest --version
v bandit --version
v pip-audit --version
v pre-commit --version
v ipython --version
v twine --version
v hugo version
v jira version
v docker --version
v gh --version
v chromium --version
v convert --version
v virsh --version
v xclip -version
v qemu-system-x86_64 --version
v nbdfuse --version

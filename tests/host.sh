#!/bin/bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Kevin T. Coughlin
#
# host.sh — regression tests for the kit's scripts that run on the host
# (Linux or macOS, bash 3.2+), without root, a network, Apple `container`
# or launchd: argument and config parsing, path handling and the rendered
# launchd plist. `container` is replaced by a stub where a command needs it.
# The scripts are run with the bash running this file, so on macOS
# `/bin/bash tests/host.sh` checks them under the stock bash 3.2 that
# launchd uses.
#
# The image scripts' installs run against stub apt-get, dpkg, curl, readelf
# and gcc on PATH, with I386_KIT_ROOT pointing every file they write at a
# directory under the test's temporary directory: nothing is downloaded or
# installed, and nothing outside that directory is touched.
#
#   bash tests/host.sh
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/i386-kit-host.XXXXXX")
trap 'rm -rf "${tmp}"' EXIT
# Canonical (macOS: TMPDIR ends in / and /var is a symlink), to compare
# with the paths the scripts print.
tmp=$(CDPATH='' cd -- "${tmp}" && pwd -P)
failures=0

pass() { echo "ok   $*"; }
fail() {
    echo "FAIL $*" >&2
    failures=$((failures + 1))
}
# expect DESC WANT_STATUS -- CMD...: run CMD, output in ${tmp}/out
expect() {
    local desc="$1" want="$2" got=0
    shift 3
    "$@" > "${tmp}/out" 2>&1 || got=$?
    if [[ "${got}" == "${want}" ]]; then
        pass "${desc}"
    else
        fail "${desc}: exit ${got}, wanted ${want}"
        sed 's/^/     | /' "${tmp}/out" >&2
    fi
}
in_dir() { # in_dir DIR CMD...: run CMD in DIR (macOS env has no -C)
    local dir="$1"
    shift
    (CDPATH='' cd -- "${dir}" && "$@")
}
check() { # check DESC CONDITION...: pass if the test command succeeds
    local desc="$1"
    shift
    if "$@"; then pass "${desc}"; else fail "${desc}"; fi
}
has() { # has DESC TEXT: the last command's output contains TEXT
    if grep -qF -- "$2" "${tmp}/out"; then pass "$1"; else
        fail "$1: no '$2' in output"
        sed 's/^/     | /' "${tmp}/out" >&2
    fi
}

stub="${tmp}/stub"
mkdir -p "${stub}"
# shellcheck disable=SC2016 # $1 is for the stub
printf '#!/bin/sh\n[ "$1" = --print-architecture ] && echo arm64\n' > "${stub}/dpkg"
chmod +x "${stub}/dpkg"

# --- image/i386-compat.sh ---------------------------------------------------

# Run as `bash i386-compat.sh` from its own directory: no slash in BASH_SOURCE.
expect "i386-compat.sh runs by bare name" 0 -- \
    in_dir "${ROOT}/image" env PATH="${stub}:${PATH}" "${BASH}" i386-compat.sh packages
has "i386-compat.sh packages lists :i386 libs" "libc6:i386"

# Stubs for the image's tools. Each logs its command line to $STUB_LOG.
kitbin="${tmp}/kitbin"
mkdir -p "${kitbin}"
# shellcheck disable=SC2016 # the stubs expand their own variables
{
    printf '%s\n' '#!/bin/sh' 'if [ "$1" = --print-architecture ]; then echo "${STUB_ARCH}"; exit 0; fi' \
        'echo "dpkg $*" >> "${STUB_LOG}"' > "${kitbin}/dpkg"
    printf '%s\n' '#!/bin/sh' 'echo "apt-get $*" >> "${STUB_LOG}"' > "${kitbin}/apt-get"
    printf '%s\n' '#!/bin/sh' 'case "$1" in' \
        '    -S) echo "qemu-user: $2" ;;' \
        "    -W) printf '%s' 'qemu 1:10.0.0+ds-1' ;;" \
        'esac' > "${kitbin}/dpkg-query"
    printf '%s\n' '#!/bin/sh' 'echo "  LOAD 0x0"' \
        'if [ "${STUB_QEMU_DYNAMIC:-0}" = 1 ]; then echo "  INTERP 0x0"; echo " 0x1 (NEEDED) libglib-2.0.so.0"; fi' \
        > "${kitbin}/i686-linux-gnu-readelf"
    printf '%s\n' '#!/bin/sh' 'echo "i686-linux-gnu-gcc $*" >> "${STUB_LOG}"' \
        'while [ "$#" -gt 0 ]; do if [ "$1" = -o ]; then echo shim > "$2"; fi; shift; done' \
        > "${kitbin}/i686-linux-gnu-gcc"
}
chmod +x "${kitbin}"/*

# new_root NAME: a fresh I386_KIT_ROOT with apt lists and Debian's qemu-user
# files in place. Sets root.
new_root() {
    root="${tmp}/root-$1"
    mkdir -p "${root}/var/lib/apt/lists" "${root}/usr/bin" "${root}/usr/share/doc/qemu-user"
    echo list > "${root}/var/lib/apt/lists/deb.debian.org_Packages"
    echo keep > "${root}/var/lib/apt/extended_states"
    printf '%s\n' '#!/bin/sh' 'echo "qemu-i386 version 10.0.0 (stub)"' > "${root}/usr/bin/qemu-i386"
    chmod +x "${root}/usr/bin/qemu-i386"
    echo "QEMU copyright (stub)" > "${root}/usr/share/doc/qemu-user/copyright"
    : > "${root}.log"
}
# kit ARCH ARGS...: run i386-compat.sh as on a dpkg ARCH image in ${root}
# (log: ${root}.log). KIT_EXTRA is passed as I386_EXTRA_PACKAGES.
kit() {
    local arch="$1"
    shift
    env PATH="${kitbin}:${PATH}" STUB_ARCH="${arch}" STUB_LOG="${root}.log" \
        STUB_QEMU_DYNAMIC="${KIT_DYNAMIC:-0}" I386_KIT_ROOT="${root}" \
        I386_EXTRA_PACKAGES="${KIT_EXTRA:-}" "${BASH}" "${ROOT}/image/i386-compat.sh" "$@"
}
logged() { # logged DESC LINE: ${root}.log has exactly LINE
    if grep -qxF -- "$2" "${root}.log"; then pass "$1"; else
        fail "$1: no line '$2' in the stub log"
        sed 's/^/     | /' "${root}.log" >&2
    fi
}
untouched() { # untouched DESC: nothing installed or apt-get run in ${root}
    if [[ ! -s "${root}.log" && ! -e "${root}/usr/local" && -f "${root}/var/lib/apt/lists/deb.debian.org_Packages" ]]; then
        pass "$1"
    else
        fail "$1: something ran or was written"
        sed 's/^/     | /' "${root}.log" >&2
    fi
}

new_root args
for a in arm64:"libc6:i386 libgcc-s1:i386 libstdc++6:i386 zlib1g:i386" \
    amd64:"libc6:i386 libgcc-s1:i386 libstdc++6:i386 zlib1g:i386" \
    i386:"libc6 libgcc-s1 libstdc++6 zlib1g"; do
    expect "i386-compat.sh packages on ${a%%:*}" 0 -- kit "${a%%:*}" packages
    has "  ... prints ${a#*:}" "${a#*:}"
done
expect "i386-compat.sh emulated on arm64" 0 -- kit arm64 emulated
expect "i386-compat.sh emulated on amd64" 1 -- kit amd64 emulated
expect "i386-compat.sh emulated on i386" 1 -- kit i386 emulated
expect "i386-compat.sh without a command" 2 -- kit arm64
expect "i386-compat.sh unknown command" 2 -- kit arm64 bogus

# The install tests need bash 4.4+ (empty arrays under set -u); the script
# itself runs in Debian images, never under macOS's bash 3.2.
if [[ "${BASH_VERSINFO[0]}" -gt 4 || ("${BASH_VERSINFO[0]}" -eq 4 && "${BASH_VERSINFO[1]}" -ge 4) ]]; then
    # Rejected before anything runs: no apt-get, nothing written. A bad
    # --launcher used to be found only after the whole apt-get install.
    rejects() { # rejects DESC [ARGS...]: install ARGS exits 1 and changes nothing
        local desc="$1"
        shift
        new_root reject
        expect "i386-compat.sh install rejects ${desc}" 1 -- kit arm64 install "$@"
        untouched "  ... before running or writing anything"
    }
    rejects "an unknown option" --bogus
    rejects "--i386-pkg without a value" --i386-pkg
    rejects "--launcher without a value" --launcher
    # apt-get reads a leading - as an option; Pre-Invoke runs a command.
    rejects "an option as --i386-pkg" --i386-pkg "-oAPT::Update::Pre-Invoke::=touch ${tmp}/pwned"
    rejects "an option after --" -- "-oAPT::Update::Pre-Invoke::=touch ${tmp}/pwned"
    rejects "an --i386-pkg with :arch" --i386-pkg libfoo:i386
    rejects "a package name with a space" -- "curl procps"
    for l in noequals =/x a/b=/x rel=bin/x run-i386=/x qemu-i386=/x .=/x ..=/x $'x=/a\nb'; do
        rejects "--launcher ${l//$'\n'/\\n}" --launcher hello=/ok --launcher "${l}"
    done
    check "  ... and never ran a Pre-Invoke command" [ ! -e "${tmp}/pwned" ]
    # I386_EXTRA_PACKAGES is split on spaces but not globbed against the
    # current directory (lib* used to become the file names there).
    mkdir -p "${tmp}/globdir"
    : > "${tmp}/globdir/libzz"
    new_root reject
    KIT_EXTRA='lib*' expect "i386-compat.sh install rejects I386_EXTRA_PACKAGES='lib*'" 1 -- in_dir "${tmp}/globdir" kit arm64 install
    has "  ... unexpanded" "'lib*'"
    untouched "  ... before running or writing anything"
    new_root reject
    expect "i386-compat.sh install rejects a relative I386_KIT_ROOT" 1 -- \
        env PATH="${kitbin}:${PATH}" STUB_ARCH=arm64 STUB_LOG="${root}.log" I386_KIT_ROOT=rel \
        "${BASH}" "${ROOT}/image/i386-compat.sh" install
    untouched "  ... before running or writing anything"

    new_root multiline
    KIT_EXTRA=$'libfoo\n\tlibbar\nlibbaz' expect "i386-compat.sh install accepts multiline I386_EXTRA_PACKAGES" 0 -- kit amd64 install
    logged "  ... installs every line of I386_EXTRA_PACKAGES" \
        "apt-get install -y --no-install-recommends ca-certificates libc6:i386 libgcc-s1:i386 libstdc++6:i386 zlib1g:i386 libfoo:i386 libbar:i386 libbaz:i386"
    new_root reject
    KIT_EXTRA=$'libfoo\n-oAPT::Update::Pre-Invoke::=touch' expect "i386-compat.sh install rejects invalid package on later line of I386_EXTRA_PACKAGES" 1 -- kit amd64 install
    untouched "  ... before running or writing anything"

    # amd64: multiarch libs, plain-exec run-i386 and launchers, no qemu.
    new_root amd64
    game="${tmp}/game dir"
    mkdir -p "${game}" "${root}/usr/local/bin"
    printf '%s\n' '#!/bin/sh' 'echo "target ran: $*"' > "${game}/it's srv"
    chmod +x "${game}/it's srv"
    cp "${game}/it's srv" "${tmp}/srv.orig"
    # An image may already link /usr/local/bin/NAME to the binary itself:
    # the launcher must replace the link, not overwrite the game binary.
    ln -s "${game}/it's srv" "${root}/usr/local/bin/srv"
    KIT_EXTRA="libfoo  libbar" expect "i386-compat.sh install on amd64" 0 -- kit amd64 install \
        --i386-pkg libcurl4t64 --launcher "srv=${game}/it's srv" curl procps
    logged "  ... adds the i386 architecture" "dpkg --add-architecture i386"
    logged "  ... updates apt" "apt-get update"
    logged "  ... installs native + :i386 packages in one go" \
        "apt-get install -y --no-install-recommends ca-certificates curl procps libc6:i386 libgcc-s1:i386 libstdc++6:i386 zlib1g:i386 libfoo:i386 libbar:i386 libcurl4t64:i386"
    check "  ... installs no qemu" [ ! -e "${root}/usr/local/bin/qemu-i386" ]
    check "  ... run-i386 is valid sh" sh -n "${root}/usr/local/bin/run-i386"
    expect "  ... run-i386 is a plain exec" 0 -- sh "${root}/usr/local/bin/run-i386" echo plain exec
    has "  ... (output)" "plain exec"
    expect "  ... run-i386 without a program" 2 -- sh "${root}/usr/local/bin/run-i386"
    has "  ... prints usage" "usage: run-i386 PROGRAM"
    mkdir -p "${tmp}/dashwd/-dir"
    # shellcheck disable=SC2016 # $* expands inside the fixture script
    printf '%s\n' '#!/bin/sh' 'echo "dash-dir ran: $*"' > "${tmp}/dashwd/-dir/app"
    # shellcheck disable=SC2016 # $* expands inside the fixture script
    printf '%s\n' '#!/bin/sh' 'echo "dash-cmd ran: $*"' > "${tmp}/dashwd/-dir/-cmd"
    chmod +x "${tmp}/dashwd/-dir/app" "${tmp}/dashwd/-dir/-cmd"
    expect "  ... run-i386 runs a leading-dash relative path" 0 -- \
        in_dir "${tmp}/dashwd" sh "${root}/usr/local/bin/run-i386" -dir/app arg1
    has "  ... (output)" "dash-dir ran: arg1"
    expect "  ... run-i386 runs a leading-dash program from PATH" 0 -- \
        in_dir "${tmp}/dashwd" env PATH="-dir:${PATH}" sh "${root}/usr/local/bin/run-i386" -cmd arg2
    has "  ... (output)" "dash-cmd ran: arg2"
    expect "  ... run-i386 does not parse -l as an exec option" 127 -- \
        sh "${root}/usr/local/bin/run-i386" -l /bin/echo hi
    expect "  ... run-i386 does not parse -- as an exec option" 127 -- \
        sh "${root}/usr/local/bin/run-i386" -- /bin/echo hi
    if command -v dash > /dev/null 2>&1; then
        expect "  ... run-i386 works under dash" 0 -- dash "${root}/usr/local/bin/run-i386" echo dash ok
        has "  ... (dash output)" "dash ok"
        expect "  ... run-i386 runs leading-dash relative path under dash" 0 -- \
            in_dir "${tmp}/dashwd" dash "${root}/usr/local/bin/run-i386" -dir/app arg1
        has "  ... (dash path output)" "dash-dir ran: arg1"
        expect "  ... run-i386 rejects unknown -l under dash" 127 -- \
            dash "${root}/usr/local/bin/run-i386" -l /bin/echo hi
    fi
    expect "  ... the launcher runs a target with a space and a quote" 0 -- sh "${root}/usr/local/bin/srv" a 'b c'
    has "  ... (output)" "target ran: a b c"
    check "  ... the launcher replaced the symlink" [ ! -L "${root}/usr/local/bin/srv" ]
    check "  ... and left the game binary alone" cmp -s "${game}/it's srv" "${tmp}/srv.orig"
    check "  ... empties the apt lists" [ ! -e "${root}/var/lib/apt/lists/deb.debian.org_Packages" ]
    check "  ... and nothing beside them" [ -f "${root}/var/lib/apt/extended_states" ]

    new_root keep
    expect "i386-compat.sh install --keep-apt-lists" 0 -- kit amd64 install --keep-apt-lists
    check "  ... keeps the apt lists" [ -f "${root}/var/lib/apt/lists/deb.debian.org_Packages" ]

    new_root i386
    expect "i386-compat.sh install on i386" 0 -- kit i386 install --i386-pkg libfoo
    logged "  ... installs native-named libs" \
        "apt-get install -y --no-install-recommends ca-certificates libc6 libgcc-s1 libstdc++6 zlib1g libfoo"
    if grep -q -- --add-architecture "${root}.log"; then fail "  ... adds no architecture"; else pass "  ... adds no architecture"; fi

    # arm64: static qemu-i386 kept, shim built, build tools purged.
    new_root arm64
    expect "i386-compat.sh install on arm64" 0 -- kit arm64 install --launcher "hello=/opt/x y/hello"
    logged "  ... installs the build tools" "apt-get install -y --no-install-recommends qemu-user gcc-i686-linux-gnu libc6-dev-i386-cross"
    logged "  ... and purges them" "apt-get purge -y --auto-remove qemu-user gcc-i686-linux-gnu libc6-dev-i386-cross"
    has "  ... runs the installed qemu-i386" "qemu-i386 version 10.0.0 (stub)"
    check "  ... installs qemu-i386" [ -x "${root}/usr/local/bin/qemu-i386" ]
    check "  ... builds the shim" [ -f "${root}/usr/local/lib/i386-qemu-shim.so" ]
    check "  ... writes an x86 cpuinfo" grep -q '^flags' "${root}/usr/local/share/i386-kit/cpuinfo"
    check "  ... keeps QEMU's copyright file" [ -f "${root}/usr/local/share/i386-kit/qemu-i386.copyright" ]
    check "  ... records the QEMU source version" grep -qF 'qemu 1:10.0.0+ds-1' "${root}/usr/local/share/i386-kit/qemu-i386.SOURCE"
    link=$(readlink "${root}/usr/local/libexec/i386-kit/emu/hello") || link=""
    check "  ... links the launcher's comm name to qemu" [ "${link}" = /usr/local/bin/qemu-i386 ]
    cp "${root}/usr/local/bin/hello" "${tmp}/out" || : > "${tmp}/out"
    # shellcheck disable=SC2016 # the generated line, literally
    has "  ... the launcher runs qemu by its real path with the shim" \
        'exec '\''/usr/local/libexec/i386-kit/emu/hello'\'' -E '\''LD_PRELOAD=/usr/local/lib/i386-qemu-shim.so'\''"${LD_PRELOAD:+:${LD_PRELOAD}}" -E '\''I386_FAKE_CPUINFO=/usr/local/share/i386-kit/cpuinfo'\'' '\''/opt/x y/hello'\'' "$@"'
    check "  ... run-i386 is valid sh" sh -n "${root}/usr/local/bin/run-i386"
    expect "  ... run-i386 without a program" 2 -- sh "${root}/usr/local/bin/run-i386"
    expect "  ... run-i386 with an unknown program" 127 -- sh "${root}/usr/local/bin/run-i386" no-such-program-i386
    # Point a copy of run-i386 at a stub qemu-i386 to test PATH lookup and
    # argument forwarding end to end.
    stub_qemu="${tmp}/stub-qemu-i386"
    # shellcheck disable=SC2016 # $1/$* expand inside the stub
    printf '%s\n' '#!/bin/sh' 'printf "qemu-args:"; for a in "$@"; do printf " [%s]" "$a"; done; printf "\n"' > "${stub_qemu}"
    chmod +x "${stub_qemu}"
    run_copy="${tmp}/run-i386-stub"
    sed "s|/usr/local/bin/qemu-i386|${stub_qemu}|g" "${root}/usr/local/bin/run-i386" > "${run_copy}"
    chmod +x "${run_copy}"
    # Flag-like names (-v, -p, --bogus) must fail lookup with 127 instead of
    # being parsed as options to `command -v`.
    for flag_prog in -v -p --bogus; do
        expect "  ... run-i386 rejects unknown ${flag_prog}" 127 -- sh "${run_copy}" "${flag_prog}"
        has "  ... and reports ${flag_prog} not found" "run-i386: ${flag_prog}: not found"
    done
    # A program sharing a name with a /bin/sh builtin (echo) must resolve to
    # an executable path on PATH because qemu-user does not search PATH.
    expect "  ... run-i386 resolves builtin-named executable in PATH" 0 -- sh "${run_copy}" echo hi
    has "  ... passing an executable path (not bare echo)" "/echo] [hi]"
    # shellcheck disable=SC2016
    expect "  ... empty PATH searches the current directory" 0 -- \
        sh -c 'cd "$1" && PATH="" /bin/sh "$2" stub-qemu-i386' sh "${tmp}" "${run_copy}"
    has "  ... passing the local executable to qemu" "[./stub-qemu-i386]"
    # A relative path starting with - must be prefixed with ./ so qemu-i386
    # does not parse it as a QEMU flag.
    expect "  ... run-i386 guards leading-dash relative path" 0 -- sh "${run_copy}" -dir/app arg1
    has "  ... passing ./-dir/app to qemu" "[./-dir/app] [arg1]"
    check "  ... empties the apt lists" [ ! -e "${root}/var/lib/apt/lists/deb.debian.org_Packages" ]

    new_root dynamic
    KIT_DYNAMIC=1 expect "i386-compat.sh install refuses a dynamic qemu-i386" 1 -- kit arm64 install
    has "  ... and says why" "is not statically linked"
    check "  ... before installing it" [ ! -e "${root}/usr/local/bin/qemu-i386" ]

    # Keep a trailing newline in i386-compat.sh's own directory so SHIM_SRC
    # points to the shim beside the script rather than a stripped sibling dir.
    nlkit="${tmp}/kit-nl"$'\n'
    mkdir -p "${nlkit}" "${tmp}/kit-nl"
    cp "${ROOT}/image/i386-compat.sh" "${nlkit}/i386-compat.sh"
    echo "/* right shim */" > "${nlkit}/i386-qemu-shim.c"
    echo "/* wrong shim */" > "${tmp}/kit-nl/i386-qemu-shim.c"
    new_root scriptdir-nl
    expect "i386-compat.sh install preserves trailing newline in SCRIPT_DIR" 0 -- \
        env PATH="${kitbin}:${PATH}" STUB_ARCH=arm64 STUB_LOG="${root}.log" I386_KIT_ROOT="${root}" \
        "${BASH}" "${nlkit}/i386-compat.sh" install
    kit_log=$(< "${root}.log")
    nl_expect="i686-linux-gnu-gcc -O2 -shared -fPIC -Wall -Wextra -Werror -o ${root}/usr/local/lib/i386-qemu-shim.so ${nlkit}/i386-qemu-shim.c -ldl"
    check "  ... compiles the shim beside the script" \
        [ "${kit_log}" != "${kit_log#*"${nl_expect}"}" ]
else
    echo "skip i386-compat.sh install tests (bash ${BASH_VERSION} < 4.4; the script runs in Debian images)"
fi

# --- image/install-steamcmd.sh ----------------------------------------------
# Accepted arguments get as far as the run-i386 check (exit 1, PATH without
# it); rejected ones stop at the usage line (exit 2) before touching anything.

nopath="${tmp}/nopath"
mkdir -p "${nopath}"
for args in "--bootstrap ${tmp}/sc" "${tmp}/sc --bootstrap" "${tmp}/sc" "--bootstrap"; do
    # shellcheck disable=SC2086 # split the argument list on purpose
    expect "install-steamcmd.sh accepts: ${args//${tmp}\//}" 1 -- \
        env PATH="${nopath}" "${BASH}" "${ROOT}/image/install-steamcmd.sh" ${args}
    has "  ... and reaches the run-i386 check" "run-i386 missing"
done
for args in "${tmp}/a ${tmp}/b" "--bogus" "${tmp}/a --bootstrap ${tmp}/b"; do
    # shellcheck disable=SC2086
    expect "install-steamcmd.sh rejects: ${args//${tmp}\//}" 2 -- \
        env PATH="${nopath}" "${BASH}" "${ROOT}/image/install-steamcmd.sh" ${args}
done

# The install itself, with a stub curl that serves a fixture tarball (its
# steamcmd.sh logs how it was started) and the wrapper under a test root.
scbin="${tmp}/scbin"
mkdir -p "${scbin}" "${tmp}/fixture" "${tmp}/sctmp"
# shellcheck disable=SC2016 # the stubs expand their own variables
{
    printf '%s\n' '#!/bin/sh' 'echo "curl $*" >> "${SC_LOG}"' \
        'while [ "$#" -gt 0 ]; do if [ "$1" = -o ]; then cp "${SC_FIXTURE}" "$2"; fi; shift; done' > "${scbin}/curl"
    printf '%s\n' '#!/bin/sh' 'exec "$@"' > "${scbin}/run-i386"
    printf '%s\n' '#!/bin/sh' \
        'echo "steamcmd.sh DEBUGGER=${DEBUGGER} STEAM_PLATFORM=${STEAM_PLATFORM} args: $*" >> "${SC_LOG}"' \
        > "${tmp}/fixture/steamcmd.sh"
}
chmod +x "${scbin}"/* "${tmp}/fixture/steamcmd.sh"
tar -czf "${tmp}/fixture.tar.gz" -C "${tmp}/fixture" steamcmd.sh
fixture_sha=$(sha256sum < "${tmp}/fixture.tar.gz" 2> /dev/null || shasum -a 256 < "${tmp}/fixture.tar.gz")
fixture_sha="${fixture_sha%% *}"
upper_sha=$(printf '%s' "${fixture_sha}" | tr '[:lower:]' '[:upper:]')
# sc ROOT ARGS...: install-steamcmd.sh, wrapper under ROOT (log: ROOT.log).
# SC_URL / SC_SHA256 set STEAMCMD_URL / STEAMCMD_SHA256.
sc() {
    local r="$1"
    shift
    env PATH="${scbin}:${PATH}" SC_LOG="${r}.log" SC_FIXTURE="${tmp}/fixture.tar.gz" \
        TMPDIR="${tmp}/sctmp" I386_KIT_ROOT="${r}" \
        STEAMCMD_URL="${SC_URL:-https://example.invalid/steamcmd_linux.tar.gz}" \
        STEAMCMD_SHA256="${SC_SHA256:-}" "${BASH}" "${ROOT}/image/install-steamcmd.sh" "$@"
}
no_leftovers() { # no_leftovers DESC: the download's temp file is gone
    local left
    left=$(ls -A "${tmp}/sctmp") || left="(ls failed)"
    if [[ -z "${left}" ]]; then pass "$1"; else fail "$1: ${left}"; fi
}
sclogged() { # sclogged DESC ROOT TEXT: ROOT.log contains TEXT
    if grep -qF -- "$3" "$2.log" 2> /dev/null; then pass "$1"; else
        fail "$1: no '$3' in the stub log"
        sed 's/^/     | /' "$2.log" >&2 2> /dev/null || true
    fi
}

scdir="${tmp}/steam dir/it's"
scr="${tmp}/sc-ok"
mkdir -p "${scr}/usr/local/bin"
echo victim > "${tmp}/victim"
ln -s "${tmp}/victim" "${scr}/usr/local/bin/steamcmd"
SC_SHA256="${fixture_sha}" expect "install-steamcmd.sh --bootstrap with a pinned sha256" 0 -- sc "${scr}" --bootstrap "${scdir}"
sclogged "  ... downloads over https only" "${scr}" "curl -fsSL --proto =https --proto-redir =https -o "
check "  ... unpacks into DIR (a space and a quote)" [ -x "${scdir}/steamcmd.sh" ]
check "  ... writes the wrapper" [ -x "${scr}/usr/local/bin/steamcmd" ]
check "  ... as a file of its own" [ ! -L "${scr}/usr/local/bin/steamcmd" ]
check "  ... replacing a symlink, not writing through it" grep -qx victim "${tmp}/victim"
sclogged "  ... bootstraps through the wrapper" "${scr}" "steamcmd.sh DEBUGGER=run-i386 STEAM_PLATFORM=linux32 args: +quit"
no_leftovers "  ... and removes the download"

scr="${tmp}/sc-upper"
SC_SHA256="${upper_sha}" expect "install-steamcmd.sh takes an upper-case sha256" 0 -- sc "${scr}" "${tmp}/sc-upper-dir"

scr="${tmp}/sc-nopin"
expect "install-steamcmd.sh without STEAMCMD_SHA256" 0 -- sc "${scr}" "${tmp}/sc-nopin-dir"
has "  ... prints the sha256 to pin" "steamcmd_linux.tar.gz sha256 ${fixture_sha}"

scr="${tmp}/sc-bad"
zeros=0000000000000000000000000000000000000000000000000000000000000000
SC_SHA256="${zeros}" expect "install-steamcmd.sh refuses a download with another sha256" 1 -- sc "${scr}" "${tmp}/sc-bad-dir"
has "  ... and says so" "expected STEAMCMD_SHA256="
check "  ... before unpacking it" [ ! -e "${tmp}/sc-bad-dir/steamcmd.sh" ]
check "  ... or writing the wrapper" [ ! -e "${scr}/usr/local/bin/steamcmd" ]
no_leftovers "  ... and removes the download"

for bad in "STEAMCMD_SHA256=abc" "STEAMCMD_URL=http://example.invalid/steamcmd_linux.tar.gz" \
    "STEAMCMD_URL=file:///etc/passwd"; do
    scr="${tmp}/sc-reject"
    rm -f "${scr}.log"
    bad_sha=""
    bad_url=""
    case "${bad}" in
        STEAMCMD_SHA256=*) bad_sha="${bad#*=}" ;;
        *) bad_url="${bad#*=}" ;;
    esac
    SC_SHA256="${bad_sha}" SC_URL="${bad_url}" expect "install-steamcmd.sh rejects ${bad}" 1 -- sc "${scr}" "${tmp}/sc-reject-dir"
    check "  ... before downloading" [ ! -e "${scr}.log" ]
done

# A DIR that starts with - (after --) is a directory, not a mkdir option.
mkdir -p "${tmp}/scwd"
scr="${tmp}/sc-dash"
expect "install-steamcmd.sh -- -dir" 0 -- in_dir "${tmp}/scwd" sc "${scr}" -- -dir
check "  ... installs into ./-dir" [ -x "${tmp}/scwd/-dir/steamcmd.sh" ]

# A DIR ending in a newline (or a relative DIR inside a cwd ending in a
# newline) must be rejected instead of having $(... && pwd) strip the newline
# and unpack into the stripped path.
mkdir -p "${tmp}/sc-nl-existing"
scr="${tmp}/sc-nl"
rm -f "${scr}.log"
expect "install-steamcmd.sh rejects DIR ending in a newline" 1 -- sc "${scr}" "${tmp}/sc-nl-existing"$'\n'
has "  ... and says why" "DIR must not contain a newline"
check "  ... without creating the newline directory" [ ! -e "${tmp}/sc-nl-existing"$'\n' ]
check "  ... without unpacking into the stripped directory" [ ! -e "${tmp}/sc-nl-existing/steamcmd.sh" ]
check "  ... without writing the wrapper" [ ! -e "${scr}/usr/local/bin/steamcmd" ]

mkdir -p "${tmp}/sc-nl-cwd"$'\n' "${tmp}/sc-nl-cwd"
scr="${tmp}/sc-nl-rel"
rm -f "${scr}.log"
expect "install-steamcmd.sh rejects a relative DIR when cwd ends in a newline" 1 -- \
    in_dir "${tmp}/sc-nl-cwd"$'\n' sc "${scr}" .
has "  ... and says why" "DIR must not contain a newline"
check "  ... without unpacking into the stripped cwd" [ ! -e "${tmp}/sc-nl-cwd/steamcmd.sh" ]
check "  ... without writing the wrapper" [ ! -e "${scr}/usr/local/bin/steamcmd" ]

# --- macos/container-launchd ------------------------------------------------

home="${tmp}/my home"
conf="${home}/.config/container-launchd"
mkdir -p "${conf}" "${tmp}/cfg dir"
cl() { HOME="${home}" CONTAINER_LAUNCHD_AGENTS_DIR="${home}/la" "${BASH}" "${ROOT}/macos/container-launchd" "$@"; }
has_int() { # has_int DESC KEY N: <key>KEY</key> is followed by <integer>N</integer>
    local got
    got=$(awk -v k="<key>$2</key>" 'f {gsub(/[^0-9]/, ""); print; exit} index($0, k) {f=1}' "${tmp}/out")
    if [[ "${got}" == "$3" ]]; then pass "$1"; else fail "$1: $2 is '${got}', wanted $3"; fi
}
well_formed() { # well_formed DESC: ${tmp}/out parses as XML
    if command -v python3 > /dev/null 2>&1; then
        if python3 -c 'import sys, xml.dom.minidom as m; m.parse(sys.argv[1])' "${tmp}/out" 2> "${tmp}/xmlerr"; then
            pass "$1"
        else
            fail "$1"
            sed 's/^/     | /' "${tmp}/xmlerr" >&2
        fi
    elif command -v plutil > /dev/null 2>&1; then
        if plutil -lint "${tmp}/out" > /dev/null; then pass "$1"; else fail "$1"; fi
    else
        echo "skip $1 (no python3 or plutil)"
    fi
}

# Leading zeros are decimal, not octal: 08 used to abort, 010 meant 8.
printf 'NAME=svc\nIMAGE=img\nSTOP_TIMEOUT=08\n' > "${conf}/svc.conf"
expect "container-launchd STOP_TIMEOUT=08" 0 -- cl svc plist
has_int "  ... ExitTimeOut is 8 + 15" ExitTimeOut 23
printf 'NAME=svc\nIMAGE=img\nSTOP_TIMEOUT=010\n' > "${conf}/svc.conf"
expect "container-launchd STOP_TIMEOUT=010" 0 -- cl svc plist
has_int "  ... ExitTimeOut is 10 + 15" ExitTimeOut 25
printf 'NAME=svc\nIMAGE=img\nSTOP_TIMEOUT=1e3\n' > "${conf}/svc.conf"
expect "container-launchd rejects STOP_TIMEOUT=1e3" 1 -- cl svc plist

# A NAME or LABEL with a double hyphen must still render well-formed XML.
printf 'NAME=game--1\nIMAGE=img\n' > "${conf}/svc.conf"
expect "container-launchd plist for NAME=game--1" 0 -- cl svc plist
well_formed "  ... is well-formed XML"
printf 'NAME=x\nIMAGE=img\nLABEL="a&b<c>#\\\\1 -->"\n' > "${conf}/svc.conf"
expect "container-launchd plist for LABEL with & < > # \\ -->" 0 -- cl svc plist
well_formed "  ... is well-formed XML"
has "  ... and keeps the label" "<string>a&amp;b&lt;c&gt;#\\1 --&gt;</string>"

printf 'NAME=svc\nIMAGE=img\nLABEL=svc__PATH__\n' > "${conf}/svc.conf"
expect "container-launchd plist for LABEL containing a template token" 0 -- cl svc plist
has "  ... keeps the literal token" "<string>svc__PATH__</string>"

# A relative CONFIG path with CDPATH exported (cd prints the directory).
printf 'NAME=svc\nIMAGE=img\n' > "${tmp}/cfg dir/svc.conf"
expect "container-launchd relative CONFIG with CDPATH set" 0 -- \
    in_dir "${tmp}" env CDPATH=.: HOME="${home}" "${BASH}" "${ROOT}/macos/container-launchd" "cfg dir/svc.conf" plist
has "  ... CONFIG is one absolute path" "<string>${tmp}/cfg dir/svc.conf</string>"

# A CONFIG path containing a newline, or a relative CONFIG in a cwd ending in
# a newline, must be rejected instead of having $(... && pwd) strip the newline
# and source the wrong config file.
mkdir -p "${tmp}/cfg-nl" "${tmp}/cfg-nl"$'\n'
printf 'NAME=wrong\nIMAGE=img\n' > "${tmp}/cfg-nl/svc.conf"
printf 'NAME=right\nIMAGE=img\n' > "${tmp}/cfg-nl"$'\n'"/svc.conf"
expect "container-launchd rejects CONFIG path ending in a newline directory" 1 -- \
    env HOME="${home}" "${BASH}" "${ROOT}/macos/container-launchd" "${tmp}/cfg-nl"$'\n'"/svc.conf" plist
has "  ... and says why" "config path must not contain a newline"
expect "container-launchd rejects relative CONFIG when cwd ends in a newline" 1 -- \
    in_dir "${tmp}/cfg-nl"$'\n' env HOME="${home}" "${BASH}" "${ROOT}/macos/container-launchd" svc.conf plist
has "  ... and says why" "config path must not contain a newline"

# A LOG_DIR containing a newline must be rejected instead of crashing sed in
# render_plist() with an unescaped newline in the substitution replacement.
printf 'NAME=svc\nIMAGE=img\nLOG_DIR="%s/log\ndir"\n' "${home}" > "${conf}/svc-nl-log.conf"
expect "container-launchd rejects LOG_DIR containing a newline" 1 -- cl svc-nl-log plist
has "  ... and says why" "LOG_DIR must not contain a newline"

# A SCRIPT_PATH containing a newline (in its parent directory or trailing in
# its own filename) must be rejected instead of stripping the newline or
# crashing sed in render_plist().
printf 'NAME=svc\nIMAGE=img\n' > "${conf}/svc-nl-script.conf"
mkdir -p "${tmp}/script-nl"$'\n' "${tmp}/script-nl-file"
cp "${ROOT}/macos/container-launchd" "${tmp}/script-nl"$'\n'"/container-launchd"
cp "${ROOT}/macos/container-launchd.plist.in" "${tmp}/script-nl"$'\n'"/container-launchd.plist.in"
expect "container-launchd rejects SCRIPT_PATH in a newline directory" 1 -- \
    env HOME="${home}" CONTAINER_LAUNCHD_AGENTS_DIR="${home}/la" \
    "${BASH}" "${tmp}/script-nl"$'\n'"/container-launchd" svc-nl-script plist
has "  ... and says why" "script path must not contain a newline"
cp "${ROOT}/macos/container-launchd" "${tmp}/script-nl-file/container-launchd"$'\n'
cp "${ROOT}/macos/container-launchd.plist.in" "${tmp}/script-nl-file/container-launchd.plist.in"
expect "container-launchd rejects SCRIPT_PATH ending in a newline" 1 -- \
    env HOME="${home}" CONTAINER_LAUNCHD_AGENTS_DIR="${home}/la" \
    "${BASH}" "${tmp}/script-nl-file/container-launchd"$'\n' svc-nl-script plist
has "  ... and says why" "script path must not contain a newline"

# serve with a stub `container`: a 9 MiB log is rotated at LOG_MAX_MB=08
# (an arithmetic error before, so never rotated) and kept at 010 (read as
# octal 8 before), and the run command lines are built from the config.
cp "${ROOT}/macos/container-launchd.plist.in" "${tmp}/"
sed "s|^export PATH=.*|export PATH=\"${stub}:\${PATH}\"|" "${ROOT}/macos/container-launchd" > "${tmp}/container-launchd"
printf '#!/bin/sh\necho "stub: container $*"\n' > "${stub}/container"
chmod +x "${stub}/container"
for mb in 08 010; do
    logs="${home}/logs ${mb}"
    mkdir -p "${logs}"
    printf 'NAME=svc\nIMAGE=img\nLOG_MAX_MB=%s\nLOG_DIR="%s"\nMOUNTS=(vol:/data "%s/abs path:/x")\nVOLUME_OWNER=1000:1000\n' \
        "${mb}" "${logs}" "${home}" > "${conf}/svc.conf"
    head -c $((9 * 1024 * 1024)) /dev/zero > "${logs}/svc.log"
    expect "container-launchd serve, LOG_MAX_MB=${mb}" 0 -- \
        env HOME="${home}" "${BASH}" "${tmp}/container-launchd" svc serve
    size=$(wc -c < "${logs}/svc.log")
    size="${size//[^0-9]/}"
    rotated=no
    [[ -f "${logs}/svc.log.1" && "${size}" -lt 1000 ]] && rotated=yes
    if [[ "${mb}" == 08 ]]; then
        check "  ... rotated the 9 MiB log" [ "${rotated}" = yes ]
    else
        check "  ... kept the 9 MiB log" [ "${rotated}" = no ]
    fi
    has "  ... chowns only the named volume" "stub: container run --rm -u 0 -v vol:/v --entrypoint sh img"
    has "  ... runs the service" "stub: container run --name svc --rm --memory 1G --cpus 2 --volume vol:/data --volume ${home}/abs path:/x img"
done

# When serve's own stdout/stderr are open on LOG without O_APPEND (e.g.
# redirected with `> LOG 2>&1` after prior output), rotate_log must reopen
# them in append mode so writes land at offset 0 instead of creating a sparse
# NUL hole at the old offset. On macOS, /dev/stdout and /dev/stderr are devfs
# nodes so `[ /dev/stdout -ef LOG ]` is always false.
rot_logs="${home}/logs-reopen"
mkdir -p "${rot_logs}"
# shellcheck disable=SC2016 # $* expands inside the stub
printf '%s\n' '#!/bin/sh' 'echo "stub: container $*"' 'echo "stub: container err" >&2' > "${stub}/container"
chmod +x "${stub}/container"
printf 'NAME=svc\nIMAGE=img\nLOG_MAX_MB=1\nLOG_DIR="%s"\n' "${rot_logs}" > "${conf}/svc.conf"
rot_rc=0
{
    head -c $((2 * 1024 * 1024)) /dev/zero | tr '\0' 'A'
    env HOME="${home}" "${BASH}" "${tmp}/container-launchd" svc serve
} > "${rot_logs}/svc.log" 2>&1 || rot_rc=$?
check "container-launchd serve rotates when stdout/stderr point to LOG" [ "${rot_rc}" -eq 0 ]
rot_size=$(wc -c < "${rot_logs}/svc.log")
rot_size="${rot_size//[^0-9]/}"
if [[ "${rot_size}" -gt 0 && "${rot_size}" -lt 4096 ]]; then
    pass "  ... reopens stdout/stderr at offset 0 (no sparse NUL hole)"
else
    fail "  ... reopens stdout/stderr at offset 0 (no sparse NUL hole): size=${rot_size}"
fi
cp "${rot_logs}/svc.log" "${tmp}/out"
has "  ... logs rotation to the reopened stdout" "rotated ${rot_logs}/svc.log"
has "  ... logs container stderr to the reopened stderr" "stub: container err"
check "  ... saved the previous log to .1" [ -f "${rot_logs}/svc.log.1" ]
printf '#!/bin/sh\necho "stub: container $*"\n' > "${stub}/container"
chmod +x "${stub}/container"

# VOLUME_OWNER=uid:gid must chown when the group differs even if the user
# already matches (e.g. VOLUME_OWNER=0:1000 on a fresh root-owned volume, or
# after changing the configured group).
vdir="${tmp}/volcheck"
mkdir -p "${vdir}"
my_uid=$(id -u)
my_gid=$(id -g)
other_gid=$((my_gid + 1))
# Stub `container` that executes the chown_volumes `find` expression against
# ${vdir} (replacing chown with echo) so we test the real find predicate.
# shellcheck disable=SC2016 # variables expand inside the stub
printf '%s\n' '#!/bin/sh' \
    'if [ "$1" = run ] && [ "$2" = --rm ] && [ "$3" = -u ]; then' \
    '    while [ "$#" -gt 0 ]; do' \
    '        if [ "$1" = -c ]; then' \
    '            echo "stub: find-cmd $2"' \
    '            cmd=$(printf "%s" "$2" | sed "s|find /v |find '\''${VDIR}'\'' |; s|-exec chown .*|-print|")' \
    '            sh -c "${cmd}"' \
    '            exit 0' \
    '        fi' \
    '        shift' \
    '    done' \
    'fi' \
    'echo "stub: container $*"' > "${stub}/container"
chmod +x "${stub}/container"
printf 'NAME=svc\nIMAGE=img\nMOUNTS=(vol:/data)\nVOLUME_OWNER=%s:%s\n' "${my_uid}" "${other_gid}" > "${conf}/svc.conf"
expect "container-launchd serve chown_volumes checks group when VOLUME_OWNER has :gid" 0 -- \
    env HOME="${home}" VDIR="${vdir}" "${BASH}" "${tmp}/container-launchd" svc serve
has "  ... matches directory whose user matches but group differs" "${vdir}"
printf 'NAME=svc\nIMAGE=img\nMOUNTS=(vol:/data)\nVOLUME_OWNER=%s\n' "${my_uid}" > "${conf}/svc.conf"
expect "container-launchd serve chown_volumes with user-only VOLUME_OWNER" 0 -- \
    env HOME="${home}" VDIR="${vdir}" "${BASH}" "${tmp}/container-launchd" svc serve
has "  ... checks only ! -user when no :gid is given" "stub: find-cmd find /v -maxdepth 1 ! -user '${my_uid}' -exec chown '${my_uid}' {} +"
printf '#!/bin/sh\necho "stub: container $*"\n' > "${stub}/container"
chmod +x "${stub}/container"

# A LABEL is a file name (LA_DIR/LABEL.plist, written by install, deleted
# by uninstall): one with a / is refused before anything runs.
printf '#!/bin/sh\necho "stub: launchctl $*"\n' > "${stub}/launchctl"
chmod +x "${stub}/launchctl"
mkdir -p "${home}/la"
echo precious > "${home}/evil.plist"
printf 'NAME=svc\nIMAGE=img\nLABEL=../evil\n' > "${conf}/svc.conf"
expect "container-launchd uninstall refuses LABEL=../evil" 1 -- \
    env HOME="${home}" CONTAINER_LAUNCHD_AGENTS_DIR="${home}/la" "${BASH}" "${tmp}/container-launchd" svc uninstall
has "  ... and says why" "LABEL must not contain /"
check "  ... and deletes nothing outside LA_DIR" [ -f "${home}/evil.plist" ]

# build: a relative BUILD_CONTEXT is the one in the current directory, even
# with CDPATH pointing at another directory of that name.
mkdir -p "${tmp}/work/ctx" "${tmp}/elsewhere/ctx"
# shellcheck disable=SC2016 # expanded by the stub
printf '#!/bin/sh\necho "stub: container $*"\necho "stub: cwd $(pwd -P)"\n' > "${stub}/container"
printf 'NAME=svc\nIMAGE=img\nBUILD_CONTEXT=ctx\n' > "${conf}/svc.conf"
expect "container-launchd build with CDPATH set" 0 -- \
    in_dir "${tmp}/work" env CDPATH="${tmp}/elsewhere" HOME="${home}" "${BASH}" "${tmp}/container-launchd" svc build
has "  ... builds in ./ctx" "stub: cwd ${tmp}/work/ctx"
has "  ... for the configured platform" "stub: container build --platform linux/arm64 -t img -f Containerfile ."

# status: `last exit code = 0` must print `(last exit 0)` rather than `-`
# (awk treats numeric string "0" as falsy), and a stopped container whose
# image name contains "running" must not be reported as running.
# shellcheck disable=SC2016 # expanded by the stub
printf '%s\n' '#!/bin/sh' \
    'if [ "$1" = print ]; then printf "\tstate = not running\n\tlast exit code = 0\n"; fi' \
    > "${stub}/launchctl"
# shellcheck disable=SC2016 # expanded by the stub
printf '%s\n' '#!/bin/sh' \
    'case "$1" in' \
    '    list) printf "ID\tIMAGE\tOS\tARCH\tSTATE\n%s\tlocalhost/my-running-app:latest\tlinux\tarm64\t%s\n" svc "${STUB_STATE}" ;;' \
    '    image) exit 0 ;;' \
    'esac' > "${stub}/container"
chmod +x "${stub}/launchctl" "${stub}/container"
printf 'NAME=svc\nIMAGE=localhost/my-running-app:latest\n' > "${conf}/svc.conf"
expect "container-launchd status with exit 0 and stopped image containing 'running'" 0 -- \
    env HOME="${home}" STUB_STATE=stopped "${BASH}" "${tmp}/container-launchd" svc status
has "  ... reports exit code 0" "not running (last exit 0)"
has "  ... reports stopped container as not running" "container:  svc not running"
expect "container-launchd status with running container" 0 -- \
    env HOME="${home}" STUB_STATE=running "${BASH}" "${tmp}/container-launchd" svc status
has "  ... reports running container as running" "container:  svc running"

# --- probe.sh ----------------------------------------------------------------
# Argument errors stop at the usage text, before `container` is looked for.

for args in "" "--platform" "--platform linux/arm64" "-x" "--platform linux/arm64 -x"; do
    # shellcheck disable=SC2086 # split the argument list on purpose
    expect "probe.sh usage: '${args}'" 2 -- "${BASH}" "${ROOT}/probe.sh" ${args}
done

# End-to-end probe.sh tests with a stub `container` (and on Linux without
# plutil, a python3 shim for `plutil -extract KEY raw -o - FILE`).
pstub="${tmp}/pstub"
proot="${tmp}/proot"
pcache="${tmp}/pcache"
mkdir -p "${pstub}" "${proot}/dir1/srv" "${proot}/dir2" "${proot}/workdir" "${pcache}/i386-arm64-kit"
printf '#!/bin/sh\necho nonexec\n' > "${proot}/dir1/nonexec"
chmod 0644 "${proot}/dir1/nonexec"
# Big-endian ELF32 ARM header (e_machine = 40).
printf '\177ELF\001\002\001\000\000\000\000\000\000\000\000\000\000\002\000\050' > "${proot}/armbe"
# Minimal 20-byte little-endian ELF32 i386 header (e_machine = 3).
printf '\177ELF\001\001\001\000\000\000\000\000\000\000\000\000\002\000\003\000' > "${proot}/dir2/srv"
printf '\177ELF\001\001\001\000\000\000\000\000\000\000\000\000\002\000\003\000' > "${proot}/dir2/nonexec"
printf '\177ELF\001\001\001\000\000\000\000\000\000\000\000\000\002\000\003\000' > "${proot}/dir2/localbin"
printf '\177ELF\001\001\001\000\000\000\000\000\000\000\000\000\002\000\003\000' > "${proot}/workdir/wdonly"
printf '\177ELF\001\001\001\000\000\000\000\000\000\000\000\000\002\000\003\000' > "${proot}/workdir/localbin"
chmod 0755 "${proot}/dir2/srv" "${proot}/dir2/nonexec" "${proot}/dir2/localbin" "${proot}/workdir/wdonly" "${proot}/workdir/localbin"
# shellcheck disable=SC2016 # $@ expands inside the wrapper
printf '%s\n' '#!/bin/sh' 'exec "$@"' > "${pcache}/i386-arm64-kit/busybox"
chmod 0755 "${pcache}/i386-arm64-kit/busybox"
cat > "${proot}/inspect-path.json" <<EOF
[
  {
    "variants": [
      {"config": {"os": "linux", "architecture": "arm64", "config": {"Env": ["PATH=${proot}/dir1:${proot}/dir2"]}}}
    ]
  }
]
EOF
cat > "${proot}/inspect-attestation.json" <<EOF
[
  {
    "variants": [
      {"config": {}},
      {"config": {"os": "linux", "architecture": "arm64", "config": {"Env": ["PATH=${proot}/dir2"]}}}
    ]
  }
]
EOF
cat > "${proot}/inspect-empty-path.json" <<EOF
[
  {
    "variants": [
      {"config": {"os": "linux", "architecture": "arm64", "config": {"Env": ["PATH=:${proot}/dir2"]}}}
    ]
  }
]
EOF
cat > "${pstub}/container" <<'EOF'
#!/bin/sh
if [ "$1" = image ] && [ "$2" = inspect ]; then
    cat "${PROBE_INSPECT}"
    exit 0
fi
if [ "$1" = run ]; then
    probe_dir=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -v)
                case "$2" in
                    *:/probe) probe_dir="${2%:/probe}" ;;
                    *) ;;
                esac
                shift 2
                ;;
            /probe/inner.sh)
                shift
                break
                ;;
            *) shift ;;
        esac
    done
    sed "s|^B=/probe/busybox$|B=${probe_dir}/busybox|" "${probe_dir}/inner.sh" > "${probe_dir}/inner.local.sh"
    cd "${PROBE_WORKDIR}" || exit 1
    exec /bin/sh "${probe_dir}/inner.local.sh" "$@"
fi
exit 1
EOF
chmod 0755 "${pstub}/container"
if ! command -v plutil > /dev/null 2>&1 && command -v python3 > /dev/null 2>&1; then
    cat > "${pstub}/plutil" <<'EOF'
#!/bin/sh
exec python3 -c '
import json, sys
key, path = sys.argv[2], sys.argv[6]
cur = json.load(open(path))
for part in key.split("."):
    if isinstance(cur, list) and part.isdigit() and int(part) < len(cur):
        cur = cur[int(part)]
    elif isinstance(cur, dict) and part in cur:
        cur = cur[part]
    else:
        sys.exit(1)
if isinstance(cur, dict):
    print("\n".join(cur.keys()))
elif isinstance(cur, list):
    print("\n".join(str(x) for x in cur))
else:
    print(cur)
' "$@"
EOF
    chmod 0755 "${pstub}/plutil"
fi
sed "s|^export PATH=.*|export PATH=\"${pstub}:\${PATH}\"|" "${ROOT}/probe.sh" > "${tmp}/probe.sh"
if command -v plutil > /dev/null 2>&1 || command -v python3 > /dev/null 2>&1; then
    expect "probe.sh resolves executable binaries along PATH" 0 -- \
        env XDG_CACHE_HOME="${pcache}" PROBE_INSPECT="${proot}/inspect-path.json" PROBE_WORKDIR="${proot}/workdir" \
        "${BASH}" "${tmp}/probe.sh" example:test srv nonexec wdonly "${proot}/armbe"
    has "  ... reads big-endian ELF machine IDs" "ELF32 arm      32-bit ARM"
    has "  ... skips directory in PATH to find executable srv" "srv -> ${proot}/dir2/srv"
    has "  ... skips non-executable file in PATH to find nonexec" "nonexec -> ${proot}/dir2/nonexec"
    check "  ... does not resolve bare name from WORKDIR when absent from PATH" \
        grep -Eq '^[[:space:]]+wdonly[[:space:]]+not found in image$' "${tmp}/out"

    expect "probe.sh treats an empty PATH segment as WORKDIR (.)" 0 -- \
        env XDG_CACHE_HOME="${pcache}" PROBE_INSPECT="${proot}/inspect-empty-path.json" PROBE_WORKDIR="${proot}/workdir" \
        "${BASH}" "${tmp}/probe.sh" example:test localbin
    has "  ... finds localbin in WORKDIR ahead of later PATH entries" "localbin -> ${proot}/workdir/localbin"

    sed 's/PATH=:[^"]*/PATH=/' "${proot}/inspect-empty-path.json" > "${proot}/inspect-blank-path.json"
    expect "probe.sh searches WORKDIR when PATH is explicitly empty" 0 -- \
        env XDG_CACHE_HOME="${pcache}" PROBE_INSPECT="${proot}/inspect-blank-path.json" PROBE_WORKDIR="${proot}/workdir" \
        "${BASH}" "${tmp}/probe.sh" example:test wdonly
    has "  ... resolves wdonly with PATH set to an empty string" "wdonly -> ${proot}/workdir/wdonly"

    cat > "${proot}/inspect-amd64.json" <<EOF
[{"variants": [
  {"config": {"architecture": "amd64", "config": {"Env": ["PATH=${proot}/dir2"]}}},
  {"config": {"architecture": "amd64", "config": {"Env": ["PATH=${proot}/dir1"]}}}
]}]
EOF
    expect "probe.sh selects the first amd64 variant when arm64 is absent" 0 -- \
        env XDG_CACHE_HOME="${pcache}" PROBE_INSPECT="${proot}/inspect-amd64.json" PROBE_WORKDIR="${proot}/workdir" \
        "${BASH}" "${tmp}/probe.sh" example:test srv
    has "  ... uses the first amd64 PATH" "srv -> ${proot}/dir2/srv"

    expect "probe.sh skips architecture-less variants in inspect JSON" 0 -- \
        env XDG_CACHE_HOME="${pcache}" PROBE_INSPECT="${proot}/inspect-attestation.json" PROBE_WORKDIR="${proot}/workdir" \
        "${BASH}" "${tmp}/probe.sh" example:test srv
    has "  ... probes the following linux/arm64 variant" "srv -> ${proot}/dir2/srv"
else
    echo "skip probe.sh end-to-end tests (no plutil or python3)"
fi

if [[ "${failures}" -gt 0 ]]; then
    echo "host.sh: ${failures} failure(s)" >&2
    exit 1
fi
echo "host.sh: all passed"

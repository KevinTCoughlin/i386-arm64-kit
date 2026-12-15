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

# A relative CONFIG path with CDPATH exported (cd prints the directory).
printf 'NAME=svc\nIMAGE=img\n' > "${tmp}/cfg dir/svc.conf"
expect "container-launchd relative CONFIG with CDPATH set" 0 -- \
    in_dir "${tmp}" env CDPATH=.: HOME="${home}" "${BASH}" "${ROOT}/macos/container-launchd" "cfg dir/svc.conf" plist
has "  ... CONFIG is one absolute path" "<string>${tmp}/cfg dir/svc.conf</string>"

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

if [[ "${failures}" -gt 0 ]]; then
    echo "host.sh: ${failures} failure(s)" >&2
    exit 1
fi
echo "host.sh: all passed"

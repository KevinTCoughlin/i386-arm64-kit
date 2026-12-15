# i386-arm64-kit — lint and smoke-test recipes (Apple `container` on macOS)

HADOLINT_IMAGE := "ghcr.io/hadolint/hadolint:v2.15.0-debian"
# lint only needs some container engine: podman on Linux, CONTAINER_ENGINE=docker to override
ENGINE := env("CONTAINER_ENGINE", if os() == "macos" { "container" } else { "podman" })
EXAMPLE_IMAGE := "i386-kit-example:test"

# List recipes
default:
    @just --list

# shellcheck every script, hadolint the example
lint:
    shellcheck --enable=all -x -P SCRIPTDIR image/i386-compat.sh image/install-steamcmd.sh probe.sh macos/container-launchd macos/example.conf tests/launcher-comm.sh tests/host.sh
    {{ENGINE}} run --rm -i {{HADOLINT_IMAGE}} hadolint - < examples/Containerfile

# Script regression tests on the host (no root, network or container; on macOS use the stock bash)
test-host:
    {{ if os() == "macos" { "/bin/bash" } else { "bash" } }} tests/host.sh

# Build the example for linux/arm64 and run the i386 smoke test
test:
    container build --platform linux/arm64 -t {{EXAMPLE_IMAGE}} -f examples/Containerfile .
    container run --rm {{EXAMPLE_IMAGE}}
    container run --rm -i {{EXAMPLE_IMAGE}} bash -s < tests/launcher-comm.sh
    ./probe.sh {{EXAMPLE_IMAGE}} /opt/hello/hello-i386 /opt/steamcmd/linux32/steamcmd

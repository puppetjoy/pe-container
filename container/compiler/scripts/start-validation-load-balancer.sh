#!/bin/bash
set -euo pipefail

LB_CONTAINER_NAME="${LB_CONTAINER_NAME:-compiler-pool}"
LB_HOSTNAME="${LB_HOSTNAME:-compiler-pool}"
PE_NETWORK_NAME="${PE_NETWORK_NAME:-compose_default}"
LB_IMAGE="${LB_IMAGE:-docker.io/library/haproxy:2.9-alpine}"
LB_CONFIG_DIR="${LB_CONFIG_DIR:-artifacts/runtime/validation}"
LB_CONFIG_PATH="${LB_CONFIG_DIR}/compiler-pool-haproxy.cfg"
LB_BACKENDS="${LB_BACKENDS:-pe-compiler-reference:8140,pe-compiler-reference-02:8140}"
LB_HOST_PORT="${LB_HOST_PORT:-38140}"
RECREATE="${RECREATE:-false}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"

log() {
    printf '[start-validation-load-balancer] %s\n' "$*"
}

container_exists() {
    podman container exists "${LB_CONTAINER_NAME}"
}

container_running() {
    [ "$(podman inspect -f '{{.State.Running}}' "${LB_CONTAINER_NAME}" 2>/dev/null || true)" = "true" ]
}

render_config() {
    local backend_csv="${LB_BACKENDS}"

    mkdir -p "${LB_CONFIG_DIR}"

    BACKEND_CSV="${backend_csv}" python3 - <<'PY' > "${LB_CONFIG_PATH}"
import os

backends = []
for entry in os.environ["BACKEND_CSV"].split(","):
    entry = entry.strip()
    if not entry:
        continue
    if ":" not in entry:
        raise SystemExit(f"backend must be host:port, got {entry!r}")
    host, port = entry.rsplit(":", 1)
    backends.append((host, port))

if not backends:
    raise SystemExit("at least one backend is required")

print("""global
    daemon
    maxconn 256

defaults
    mode tcp
    timeout connect 5s
    timeout client  1m
    timeout server  1m

frontend puppet_compiler_pool
    bind *:8140
    default_backend puppet_compiler_backends

backend puppet_compiler_backends
    balance roundrobin""")

for index, (host, port) in enumerate(backends, start=1):
    print(f"    server compiler_{index} {host}:{port} check")
PY
}

start_container() {
    podman run -d \
        --name "${LB_CONTAINER_NAME}" \
        --hostname "${LB_HOSTNAME}" \
        --network "${PE_NETWORK_NAME}" \
        --network-alias "${LB_HOSTNAME}" \
        -p "${LB_HOST_PORT}:8140" \
        -v "${REPO_ROOT}/${LB_CONFIG_PATH}:/usr/local/etc/haproxy/haproxy.cfg:ro" \
        "${LB_IMAGE}" >/dev/null
}

main() {
    render_config

    if container_exists; then
        if [ "${RECREATE}" = "true" ]; then
            log "Removing existing ${LB_CONTAINER_NAME}"
            podman rm -f "${LB_CONTAINER_NAME}" >/dev/null
        elif container_running; then
            log "${LB_CONTAINER_NAME} is already running"
            log "Config: ${LB_CONFIG_PATH}"
            exit 0
        else
            log "Starting existing ${LB_CONTAINER_NAME}"
            podman start "${LB_CONTAINER_NAME}" >/dev/null
            log "Config: ${LB_CONFIG_PATH}"
            exit 0
        fi
    fi

    log "Starting ${LB_CONTAINER_NAME} on network ${PE_NETWORK_NAME}"
    start_container
    log "Config: ${LB_CONFIG_PATH}"
    log "Published host port: ${LB_HOST_PORT} -> 8140"
    log "Backends: ${LB_BACKENDS}"
}

main "$@"

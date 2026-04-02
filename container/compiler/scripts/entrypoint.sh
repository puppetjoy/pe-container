#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${script_dir}/scripts/lib/state.sh"
source "${script_dir}/scripts/lib/logging.sh"

COMPILER_STATE_DIR="${COMPILER_STATE_DIR:-${PE_STATE_DIR}/compiler}"
COMPILER_READY_MARKER="${COMPILER_STATE_DIR}/.compiler-ready"

dispatch_command() {
    local command="${1:-start}"

    case "${command}" in
        start)
            startup_orchestrator
            ;;
        healthcheck)
            "${script_dir}/healthcheck-compiler.sh"
            ;;
        reset-runtime-state)
            reset_state_command
            ;;
        *)
            log_message ERROR "Unknown command: ${command}"
            log_message INFO "Valid commands: start, healthcheck, reset-runtime-state"
            return 1
            ;;
    esac
}

startup_orchestrator() {
    local state
    state="$(get_lifecycle_state)"

    log_message INFO "Compiler container startup - lifecycle state: ${state}"

    case "${state}" in
        uninitialized)
            "${script_dir}/bootstrap-compiler.sh"
            ;;
        installing)
            log_message ERROR "Compiler container found in interrupted 'installing' state"
            log_message ERROR "Please run: podman exec CONTAINER /puppet/reset-compiler-runtime-state.sh && podman restart CONTAINER"
            set_reset_required_state || true
            return 1
            ;;
        installed)
            if [ ! -f "${COMPILER_READY_MARKER}" ]; then
                log_message ERROR "Installed state exists, but compiler bootstrap summary is missing"
                set_reset_required_state || true
                return 1
            fi
            log_message INFO "Disconnected compiler reference bootstrap already completed"
            return 0
            ;;
        failed|reset-required)
            log_message ERROR "Compiler container requires operator intervention before retry"
            return 1
            ;;
        *)
            log_message ERROR "Unknown lifecycle state: ${state}"
            return 1
            ;;
    esac
}

reset_state_command() {
    log_message WARN "Resetting disconnected compiler runtime markers"
    clear_all_markers
    rm -f "${PE_VERSION_FILE}" "${PE_IMAGE_VERSION_FILE}" "${PE_BUILD_METADATA_FILE}" 2>/dev/null || true
    rm -f "${COMPILER_READY_MARKER}" "${COMPILER_STATE_DIR}/compiler-inputs.yaml" \
          "${COMPILER_STATE_DIR}/compiler-inputs.hiera.yaml" \
          "${COMPILER_STATE_DIR}/bootstrap-summary.txt" 2>/dev/null || true
    log_message INFO "Reset complete - restart the container to re-run local puppet apply bootstrap"
}

main() {
    dispatch_command "$@"
}

main "$@"

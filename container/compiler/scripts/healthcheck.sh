#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${script_dir}/scripts/lib/state.sh"
source "${script_dir}/scripts/lib/logging.sh"

COMPILER_STATE_DIR="${COMPILER_STATE_DIR:-${PE_STATE_DIR}/compiler}"
COMPILER_READY_MARKER="${COMPILER_STATE_DIR}/.compiler-ready"

main() {
    case "$(get_lifecycle_state)" in
        installing)
            log_message INFO "[Healthcheck] Compiler bootstrap in progress"
            exit 2
            ;;
        installed)
            if [ -x /opt/puppetlabs/bin/puppet ] && \
               rpm -q pe-puppetserver pe-puppetdb pe-puppetdb-termini >/dev/null 2>&1 && \
               [ -f /usr/lib/systemd/system/pe-puppetserver.service ] && \
               [ -f /usr/lib/systemd/system/pe-puppetdb.service ] && \
               [ -f /etc/puppetlabs/puppet/puppet.conf ] && \
               [ -f "${COMPILER_READY_MARKER}" ]; then
                log_message INFO "[Healthcheck] Disconnected compiler reference bootstrap complete"
                exit 0
            fi
            log_message ERROR "[Healthcheck] Installed state detected but compiler bootstrap artifacts are missing"
            exit 1
            ;;
        failed|reset-required)
            log_message ERROR "[Healthcheck] Compiler bootstrap requires intervention"
            exit 1
            ;;
        uninitialized)
            log_message INFO "[Healthcheck] Compiler reference is ready for first bootstrap"
            exit 2
            ;;
        *)
            log_message ERROR "[Healthcheck] Unknown compiler lifecycle state"
            exit 1
            ;;
    esac
}

main "$@"

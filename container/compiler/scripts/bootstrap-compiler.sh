#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${script_dir}/scripts/lib/state.sh"
source "${script_dir}/scripts/lib/logging.sh"

COMPILER_STATE_DIR="${COMPILER_STATE_DIR:-${PE_STATE_DIR}/compiler}"
COMPILER_BOOTSTRAP_DIR="${COMPILER_BOOTSTRAP_DIR:-/puppet/compiler}"
COMPILER_INPUTS_FILE="${COMPILER_STATE_DIR}/compiler-inputs.yaml"
COMPILER_HIERA_CONFIG="${COMPILER_STATE_DIR}/compiler-inputs.hiera.yaml"
COMPILER_READY_MARKER="${COMPILER_STATE_DIR}/.compiler-ready"
COMPILER_SUMMARY_FILE="${COMPILER_STATE_DIR}/bootstrap-summary.txt"
COMPILER_FQDN="${COMPILER_FQDN:-}"
COMPILER_CERTNAME="${COMPILER_CERTNAME:-}"
COMPILER_ENVIRONMENT="${COMPILER_ENVIRONMENT:-production}"
COMPILER_ROLE="${COMPILER_ROLE:-reference}"
PE_PRIMARY_HOST="${PE_PRIMARY_HOST:-pe-primary}"
PE_PRIMARY_PORT="${PE_PRIMARY_PORT:-8140}"
PE_CONSOLE_URL="${PE_CONSOLE_URL:-https://${PE_PRIMARY_HOST}:443}"
PE_PACKAGE_REPO_URL="${PE_PACKAGE_REPO_URL:-https://${PE_PRIMARY_HOST}:${PE_PRIMARY_PORT}/packages/current/el-9-x86_64.repo}"
PE_PACKAGE_REPO_FILE="${PE_PACKAGE_REPO_FILE:-/etc/yum.repos.d/pe-primary-compiler.repo}"
PE_COMPILER_PACKAGE_LIST="${PE_COMPILER_PACKAGE_LIST:-pe-puppet-enterprise-release pe-java17 pe-bouncy-castle-jars pe-license pe-puppetserver pe-puppetdb pe-puppetdb-termini pe-modules pe-tasks pe-backup-tools}"

yaml_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

derive_identity_defaults() {
    local detected_fqdn

    detected_fqdn="$(hostname -f 2>/dev/null || hostname)"

    if [ -z "${COMPILER_FQDN}" ]; then
        COMPILER_FQDN="${detected_fqdn}"
    fi

    if [ -z "${COMPILER_CERTNAME}" ]; then
        COMPILER_CERTNAME="${COMPILER_FQDN}"
    fi
}

preflight_validation() {
    log_bootstrap_step "compiler_preflight_validation" "starting"

    if ! systemctl status >/dev/null 2>&1; then
        log_message ERROR "Compiler reference image requires systemd as PID 1"
        log_bootstrap_step "compiler_preflight_validation" "failure"
        return 1
    fi

    derive_identity_defaults

    if [ -z "${COMPILER_FQDN}" ] || [ -z "${COMPILER_CERTNAME}" ] || [ -z "${PE_PRIMARY_HOST}" ]; then
        log_message ERROR "COMPILER_FQDN/COMPILER_CERTNAME/PE_PRIMARY_HOST must resolve to non-empty values"
        log_bootstrap_step "compiler_preflight_validation" "failure"
        return 1
    fi

    if ! curl -skI "${PE_PACKAGE_REPO_URL}" >/dev/null 2>&1; then
        log_message ERROR "PE package repo is not reachable at ${PE_PACKAGE_REPO_URL}"
        log_bootstrap_step "compiler_preflight_validation" "failure"
        return 1
    fi

    log_bootstrap_step "compiler_preflight_validation" "success"
}

prepare_runtime_paths() {
    log_bootstrap_step "prepare_compiler_runtime_paths" "starting"
    mkdir -p "${COMPILER_STATE_DIR}" /etc/puppetlabs/puppet /etc/puppetlabs/facter/facts.d /var/log/puppetlabs || {
        log_bootstrap_step "prepare_compiler_runtime_paths" "failure"
        return 1
    }
    log_bootstrap_step "prepare_compiler_runtime_paths" "success"
}

render_runtime_inputs() {
    log_bootstrap_step "render_compiler_runtime_inputs" "starting"

    cat > "${COMPILER_INPUTS_FILE}" <<EOF
pe_container_compiler::compiler_fqdn: "$(yaml_escape "${COMPILER_FQDN}")"
pe_container_compiler::compiler_certname: "$(yaml_escape "${COMPILER_CERTNAME}")"
pe_container_compiler::compiler_environment: "$(yaml_escape "${COMPILER_ENVIRONMENT}")"
pe_container_compiler::compiler_role: "$(yaml_escape "${COMPILER_ROLE}")"
pe_container_compiler::compiler_state_dir: "$(yaml_escape "${COMPILER_STATE_DIR}")"
pe_container_compiler::pe_primary_host: "$(yaml_escape "${PE_PRIMARY_HOST}")"
pe_container_compiler::pe_primary_port: ${PE_PRIMARY_PORT}
pe_container_compiler::pe_console_url: "$(yaml_escape "${PE_CONSOLE_URL}")"
pe_container_compiler::pe_package_repo_url: "$(yaml_escape "${PE_PACKAGE_REPO_URL}")"
EOF

    cat > "${COMPILER_HIERA_CONFIG}" <<EOF
version: 5
defaults:
  datadir: ${COMPILER_STATE_DIR}
  data_hash: yaml_data
hierarchy:
  - name: runtime
    path: compiler-inputs.yaml
  - name: defaults
    datadir: ${COMPILER_BOOTSTRAP_DIR}/puppet/data
    path: common.yaml
EOF

    log_bootstrap_step "render_compiler_runtime_inputs" "success"
}

install_pe_puppet_agent() {
    log_bootstrap_step "install_pe_puppet_agent" "starting"

    if [ -x /opt/puppetlabs/bin/puppet ]; then
        log_message INFO "PE puppet-agent already installed; skipping package installation"
        log_bootstrap_step "install_pe_puppet_agent" "success"
        return 0
    fi

    mkdir -p "$(dirname "${PE_PACKAGE_REPO_FILE}")" || {
        log_bootstrap_step "install_pe_puppet_agent" "failure"
        return 1
    }

    curl -sk "${PE_PACKAGE_REPO_URL}" -o "${PE_PACKAGE_REPO_FILE}" || {
        log_message ERROR "Failed to fetch PE package repo file from ${PE_PACKAGE_REPO_URL}"
        log_bootstrap_step "install_pe_puppet_agent" "failure"
        return 1
    }

    if grep -q '^proxy=\$PROXY$' "${PE_PACKAGE_REPO_FILE}"; then
        sed -i 's/^proxy=\$PROXY$/proxy=_none_/' "${PE_PACKAGE_REPO_FILE}" || {
            log_message ERROR "Failed to sanitize PE package repo proxy configuration"
            log_bootstrap_step "install_pe_puppet_agent" "failure"
            return 1
        }
    fi

    dnf install -y puppet-agent || {
        log_message ERROR "Failed to install puppet-agent from PE package repo"
        log_bootstrap_step "install_pe_puppet_agent" "failure"
        return 1
    }

    if [ ! -x /opt/puppetlabs/bin/puppet ]; then
        log_message ERROR "puppet-agent installation completed without /opt/puppetlabs/bin/puppet"
        log_bootstrap_step "install_pe_puppet_agent" "failure"
        return 1
    fi

    log_bootstrap_step "install_pe_puppet_agent" "success"
}

install_pe_compiler_packages() {
    log_bootstrap_step "install_pe_compiler_packages" "starting"

    if rpm -q pe-puppetserver pe-puppetdb pe-puppetdb-termini >/dev/null 2>&1; then
        log_message INFO "Core PE compiler packages already installed; skipping package installation"
        log_bootstrap_step "install_pe_compiler_packages" "success"
        return 0
    fi

    dnf install -y ${PE_COMPILER_PACKAGE_LIST} || {
        log_message ERROR "Failed installing core PE compiler packages from primary package repo"
        log_bootstrap_step "install_pe_compiler_packages" "failure"
        return 1
    }

    if ! rpm -q pe-puppetserver pe-puppetdb pe-puppetdb-termini >/dev/null 2>&1; then
        log_message ERROR "Core PE compiler package installation completed without pe-puppetserver/pe-puppetdb/pe-puppetdb-termini"
        log_bootstrap_step "install_pe_compiler_packages" "failure"
        return 1
    fi

    log_bootstrap_step "install_pe_compiler_packages" "success"
}

run_local_puppet_apply() {
    local rc

    log_bootstrap_step "local_puppet_apply" "starting"

    set +e
    /opt/puppetlabs/bin/puppet apply \
        --detailed-exitcodes \
        --modulepath "${COMPILER_BOOTSTRAP_DIR}/puppet/modules" \
        --hiera_config "${COMPILER_HIERA_CONFIG}" \
        "${COMPILER_BOOTSTRAP_DIR}/puppet/manifests/bootstrap.pp"
    rc=$?
    set -e

    case "${rc}" in
        0|2)
            log_bootstrap_step "local_puppet_apply" "success"
            return 0
            ;;
        *)
            log_message ERROR "puppet apply failed with exit code ${rc}"
            log_bootstrap_step "local_puppet_apply" "failure"
            return 1
            ;;
    esac
}

persist_completion() {
    local image_version

    log_bootstrap_step "persist_compiler_completion" "starting"
    image_version="${COMPILER_IMAGE_VERSION:-dev}"

    persist_installed_version "${image_version}" || {
        log_bootstrap_step "persist_compiler_completion" "failure"
        return 1
    }

    persist_image_version "${image_version}" || {
        log_bootstrap_step "persist_compiler_completion" "failure"
        return 1
    }

    cat > "${COMPILER_SUMMARY_FILE}" <<EOF
compiler_fqdn=${COMPILER_FQDN}
compiler_certname=${COMPILER_CERTNAME}
compiler_environment=${COMPILER_ENVIRONMENT}
compiler_role=${COMPILER_ROLE}
pe_primary_host=${PE_PRIMARY_HOST}
pe_primary_port=${PE_PRIMARY_PORT}
pe_package_repo_url=${PE_PACKAGE_REPO_URL}
pe_compiler_package_list=${PE_COMPILER_PACKAGE_LIST}
bootstrap_completed_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

    touch "${COMPILER_READY_MARKER}" || {
        log_bootstrap_step "persist_compiler_completion" "failure"
        return 1
    }

    set_installed_state || {
        log_bootstrap_step "persist_compiler_completion" "failure"
        return 1
    }

    log_bootstrap_step "persist_compiler_completion" "success"
}

handle_bootstrap_failure() {
    local step="$1"
    local message="$2"

    log_message ERROR "Compiler bootstrap failed during ${step}: ${message}"
    set_failed_state || true
}

main() {
    if ! preflight_validation; then
        handle_bootstrap_failure "compiler_preflight_validation" "preflight validation failed"
        return 1
    fi

    if ! set_installing_state; then
        handle_bootstrap_failure "set_installing_state" "could not persist lifecycle marker"
        return 1
    fi

    if ! prepare_runtime_paths; then
        handle_bootstrap_failure "prepare_compiler_runtime_paths" "could not prepare runtime directories"
        return 1
    fi

    if ! render_runtime_inputs; then
        handle_bootstrap_failure "render_compiler_runtime_inputs" "could not render compiler runtime inputs"
        return 1
    fi

    if ! install_pe_puppet_agent; then
        handle_bootstrap_failure "install_pe_puppet_agent" "could not install PE puppet-agent from primary package repo"
        return 1
    fi

    if ! install_pe_compiler_packages; then
        handle_bootstrap_failure "install_pe_compiler_packages" "could not install core PE compiler packages from primary package repo"
        return 1
    fi

    if ! run_local_puppet_apply; then
        handle_bootstrap_failure "local_puppet_apply" "compiler bootstrap manifest failed"
        return 1
    fi

    if ! persist_completion; then
        handle_bootstrap_failure "persist_compiler_completion" "could not persist compiler state"
        return 1
    fi

    log_message INFO "Disconnected compiler reference bootstrap completed"
}

main "$@"

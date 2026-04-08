#!/bin/bash
set -euo pipefail

VALIDATION_AGENT_CONTAINER_NAME="${VALIDATION_AGENT_CONTAINER_NAME:-pe-validation-agent-systemd}"
VALIDATION_AGENT_HOSTNAME="${VALIDATION_AGENT_HOSTNAME:-pe-validation-agent-systemd}"
VALIDATION_AGENT_CERTNAME="${VALIDATION_AGENT_CERTNAME:-${VALIDATION_AGENT_HOSTNAME}}"
VALIDATION_AGENT_IMAGE="${VALIDATION_AGENT_IMAGE:-docker.io/library/almalinux:9}"
VALIDATION_AGENT_ENVIRONMENT="${VALIDATION_AGENT_ENVIRONMENT:-production}"
PE_NETWORK_NAME="${PE_NETWORK_NAME:-compose_default}"
PE_PRIMARY_CONTAINER_NAME="${PE_PRIMARY_CONTAINER_NAME:-pe-primary}"
PE_PRIMARY_HOST="${PE_PRIMARY_HOST:-pe-primary}"
PE_PRIMARY_PORT="${PE_PRIMARY_PORT:-8140}"
VALIDATION_SERVER="${VALIDATION_SERVER:-compiler-pool}"
VALIDATION_SERVER_LIST="${VALIDATION_SERVER_LIST:-compiler-pool:8140}"
VALIDATION_PACKAGE_REPO_URL="${VALIDATION_PACKAGE_REPO_URL:-https://${PE_PRIMARY_HOST}:${PE_PRIMARY_PORT}/packages/current/el-9-x86_64.repo}"
VALIDATION_PACKAGE_REPO_FILE="${VALIDATION_PACKAGE_REPO_FILE:-/etc/yum.repos.d/pe-primary-validation.repo}"
RUN_AGENT="${RUN_AGENT:-true}"
RECREATE="${RECREATE:-false}"

log() {
    printf '[prepare-validation-agent] %s\n' "$*"
}

agent_exists() {
    podman container exists "${VALIDATION_AGENT_CONTAINER_NAME}"
}

agent_running() {
    [ "$(podman inspect -f '{{.State.Running}}' "${VALIDATION_AGENT_CONTAINER_NAME}" 2>/dev/null || true)" = "true" ]
}

agent_exec() {
    podman exec "${VALIDATION_AGENT_CONTAINER_NAME}" "$@"
}

agent_exec_stdin() {
    podman exec -i "${VALIDATION_AGENT_CONTAINER_NAME}" "$@"
}

primary_exec() {
    podman exec "${PE_PRIMARY_CONTAINER_NAME}" "$@"
}

require_primary() {
    podman exec "${PE_PRIMARY_CONTAINER_NAME}" true >/dev/null 2>&1 || {
        printf 'ERROR: primary container %s is not reachable\n' "${PE_PRIMARY_CONTAINER_NAME}" >&2
        exit 1
    }
}

ensure_agent_container() {
    if agent_exists; then
        if [ "${RECREATE}" = "true" ]; then
            log "Removing existing ${VALIDATION_AGENT_CONTAINER_NAME}"
            podman rm -f "${VALIDATION_AGENT_CONTAINER_NAME}" >/dev/null
        elif agent_running; then
            log "${VALIDATION_AGENT_CONTAINER_NAME} is already running"
            return 0
        else
            log "Starting existing ${VALIDATION_AGENT_CONTAINER_NAME}"
            podman start "${VALIDATION_AGENT_CONTAINER_NAME}" >/dev/null
            return 0
        fi
    fi

    log "Starting systemd validation agent container ${VALIDATION_AGENT_CONTAINER_NAME}"
    podman run -d \
        --name "${VALIDATION_AGENT_CONTAINER_NAME}" \
        --hostname "${VALIDATION_AGENT_HOSTNAME}" \
        --network "${PE_NETWORK_NAME}" \
        --systemd=always \
        --tmpfs /run \
        --tmpfs /run/lock \
        --tmpfs /tmp \
        "${VALIDATION_AGENT_IMAGE}" \
        /usr/sbin/init >/dev/null
}

install_validation_agent_packages() {
    log "Installing validation agent packages from ${VALIDATION_PACKAGE_REPO_URL}"
    agent_exec_stdin env REPO_URL="${VALIDATION_PACKAGE_REPO_URL}" REPO_FILE="${VALIDATION_PACKAGE_REPO_FILE}" bash -s <<'EOF'
set -euo pipefail
mkdir -p "$(dirname "${REPO_FILE}")"
curl -sk "${REPO_URL}" -o "${REPO_FILE}"
if grep -Fqx 'proxy=$PROXY' "${REPO_FILE}"; then
    sed -i 's/^proxy=\$PROXY$/proxy=_none_/' "${REPO_FILE}"
fi
if grep -q '^sslverify=' "${REPO_FILE}"; then
    sed -i 's/^sslverify=.*/sslverify=0/' "${REPO_FILE}"
else
    printf '%s\n' 'sslverify=0' >> "${REPO_FILE}"
fi
dnf install -y procps-ng puppet-agent
EOF
    agent_exec test -x /opt/puppetlabs/bin/puppet
}

configure_puppet() {
    log "Configuring puppet.conf for ${VALIDATION_AGENT_CERTNAME}"
    agent_exec_stdin env CERTNAME="${VALIDATION_AGENT_CERTNAME}" SERVER="${VALIDATION_SERVER}" SERVER_LIST="${VALIDATION_SERVER_LIST}" CA_SERVER="${PE_PRIMARY_HOST}" ENVIRONMENT="${VALIDATION_AGENT_ENVIRONMENT}" bash -s <<'EOF'
set -euo pipefail
mkdir -p /etc/puppetlabs/puppet
cat > /etc/puppetlabs/puppet/puppet.conf <<CONF
[main]
certname = ${CERTNAME}
server = ${SERVER}
server_list = ${SERVER_LIST}
ca_server = ${CA_SERVER}
environment = ${ENVIRONMENT}
usecacheonfailure = false
runinterval = 30m

[agent]
pluginsync = true
report = true
CONF
EOF
}

primary_has_signed_cert() {
    primary_exec bash -lc "/opt/puppetlabs/bin/puppetserver ca list --all | awk '
      /^Requested Certificates:/ {section=\"requested\"; next}
      /^Signed Certificates:/ {section=\"signed\"; next}
      section == \"signed\" && \$1 == \"${VALIDATION_AGENT_CERTNAME}\" {found=1}
      END {exit(found ? 0 : 1)}
    '"
}

primary_has_pending_request() {
    primary_exec bash -lc "/opt/puppetlabs/bin/puppetserver ca list --all | awk '
      /^Requested Certificates:/ {section=\"requested\"; next}
      /^Signed Certificates:/ {section=\"signed\"; next}
      section == \"requested\" && \$1 == \"${VALIDATION_AGENT_CERTNAME}\" {found=1}
      END {exit(found ? 0 : 1)}
    '"
}

agent_has_valid_cert() {
    agent_exec bash -lc "/opt/puppetlabs/bin/puppet ssl verify >/dev/null 2>&1"
}

agent_has_private_key() {
    agent_exec bash -lc "test -f '/etc/puppetlabs/puppet/ssl/private_keys/${VALIDATION_AGENT_CERTNAME}.pem'"
}

clean_agent_identity() {
    log "Cleaning validation agent SSL state for ${VALIDATION_AGENT_CERTNAME}"
    agent_exec /opt/puppetlabs/bin/puppet ssl clean --localca >/dev/null 2>&1 || true
    primary_exec bash -lc "/opt/puppetlabs/bin/puppetserver ca clean --certname '${VALIDATION_AGENT_CERTNAME}' >/dev/null 2>&1 || true"
}

bootstrap_ssl() {
    if agent_has_valid_cert; then
        log "Validation agent already has a valid certificate"
        return 0
    fi

    if ! agent_has_private_key; then
        clean_agent_identity
    fi

    if ! primary_has_pending_request && ! primary_has_signed_cert; then
        log "Submitting CSR for ${VALIDATION_AGENT_CERTNAME}"
        agent_exec /opt/puppetlabs/bin/puppet ssl submit_request
    fi

    if ! primary_has_signed_cert; then
        log "Signing ${VALIDATION_AGENT_CERTNAME} on ${PE_PRIMARY_CONTAINER_NAME}"
        primary_exec /opt/puppetlabs/bin/puppetserver ca sign --certname "${VALIDATION_AGENT_CERTNAME}"
    fi

    log "Downloading signed certificate for ${VALIDATION_AGENT_CERTNAME}"
    agent_exec /opt/puppetlabs/bin/puppet ssl download_cert
    agent_exec /opt/puppetlabs/bin/puppet ssl verify
}

run_agent_once() {
    local rc

    log "Running puppet agent against ${VALIDATION_SERVER}"
    set +e
    agent_exec /opt/puppetlabs/bin/puppet agent -t --verbose
    rc=$?
    set -e

    if [ "${rc}" -ne 0 ] && [ "${rc}" -ne 2 ]; then
        return "${rc}"
    fi
}

show_result() {
    log "Validation agent ready"
    log "Container: ${VALIDATION_AGENT_CONTAINER_NAME}"
    log "Certname: ${VALIDATION_AGENT_CERTNAME}"
    log "Server: ${VALIDATION_SERVER}"
    log "Server list: ${VALIDATION_SERVER_LIST}"
}

main() {
    require_primary
    ensure_agent_container
    install_validation_agent_packages
    configure_puppet
    bootstrap_ssl

    if [ "${RUN_AGENT}" = "true" ]; then
        run_agent_once
    fi

    show_result
}

main "$@"

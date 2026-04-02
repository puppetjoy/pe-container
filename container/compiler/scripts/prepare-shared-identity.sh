#!/bin/bash
set -euo pipefail

PRIMARY_CONTAINER_NAME="${PRIMARY_CONTAINER_NAME:-pe-primary}"
COMPILER_CONTAINER_NAME="${COMPILER_CONTAINER_NAME:-pe-compiler-reference}"
PE_PRIMARY_HOST="${PE_PRIMARY_HOST:-pe-primary}"
COMPILER_CERTNAME="${COMPILER_CERTNAME:-compiler-pool}"
COMPILER_DNS_ALT_NAMES="${COMPILER_DNS_ALT_NAMES:-}"
FORCE_RENEW="${FORCE_RENEW:-false}"

log() {
    printf '[prepare-shared-identity] %s\n' "$*"
}

require_container() {
    local name="$1"
    podman exec "${name}" true >/dev/null 2>&1 || {
        printf 'ERROR: container %s is not reachable via podman exec\n' "${name}" >&2
        exit 1
    }
}

compiler_exec() {
    podman exec "${COMPILER_CONTAINER_NAME}" "$@"
}

primary_exec() {
    podman exec "${PRIMARY_CONTAINER_NAME}" "$@"
}

primary_has_signed_cert() {
    primary_exec bash -lc "/opt/puppetlabs/bin/puppetserver ca list --all | awk '
      /^Requested Certificates:/ {section=\"requested\"; next}
      /^Signed Certificates:/ {section=\"signed\"; next}
      section == \"signed\" && \$1 == \"${COMPILER_CERTNAME}\" {found=1}
      END {exit(found ? 0 : 1)}
    '"
}

primary_has_pending_request() {
    primary_exec bash -lc "/opt/puppetlabs/bin/puppetserver ca list --all | awk '
      /^Requested Certificates:/ {section=\"requested\"; next}
      /^Signed Certificates:/ {section=\"signed\"; next}
      section == \"requested\" && \$1 == \"${COMPILER_CERTNAME}\" {found=1}
      END {exit(found ? 0 : 1)}
    '"
}

compiler_has_valid_cert() {
    compiler_exec bash -lc "/opt/puppetlabs/bin/puppet ssl verify >/dev/null 2>&1"
}

write_compiler_identity_config() {
    log "Writing shared compiler CSR attributes for ${COMPILER_CERTNAME}"
    compiler_exec bash -lc "
      mkdir -p /etc/puppetlabs/puppet /etc/puppetlabs/puppet/ssl
      cat > /etc/puppetlabs/puppet/csr_attributes.yaml <<'EOF'
---
extension_requests:
  pp_auth_role: pe_compiler
EOF
      /opt/puppetlabs/bin/puppet config set certname '${COMPILER_CERTNAME}' --section main
      /opt/puppetlabs/bin/puppet config set server '${PE_PRIMARY_HOST}' --section main
      /opt/puppetlabs/bin/puppet config set ca_server '${PE_PRIMARY_HOST}' --section main
      /opt/puppetlabs/bin/puppet config set certname '${COMPILER_CERTNAME}' --section agent
      /opt/puppetlabs/bin/puppet config set server '${PE_PRIMARY_HOST}' --section agent
      /opt/puppetlabs/bin/puppet config set ca_server '${PE_PRIMARY_HOST}' --section agent
    "

    if [ -n "${COMPILER_DNS_ALT_NAMES}" ]; then
        log "Setting dns_alt_names=${COMPILER_DNS_ALT_NAMES}"
        compiler_exec /opt/puppetlabs/bin/puppet config set dns_alt_names "${COMPILER_DNS_ALT_NAMES}" --section main
    else
        compiler_exec /opt/puppetlabs/bin/puppet config delete dns_alt_names --section main >/dev/null 2>&1 || true
    fi
}

clean_compiler_identity() {
    log "Cleaning existing SSL material for ${COMPILER_CERTNAME}"
    compiler_exec /opt/puppetlabs/bin/puppet ssl clean --localca || true
    primary_exec bash -lc "/opt/puppetlabs/bin/puppetserver ca clean --certname '${COMPILER_CERTNAME}' >/dev/null 2>&1 || true"
}

submit_or_refresh_request() {
    if primary_has_pending_request; then
        log "A pending CSR for ${COMPILER_CERTNAME} already exists; skipping resubmission"
        return 0
    fi

    log "Submitting CSR for ${COMPILER_CERTNAME}"
    compiler_exec /opt/puppetlabs/bin/puppet ssl submit_request
}

sign_request() {
    if primary_has_signed_cert; then
        log "Primary already has a signed cert for ${COMPILER_CERTNAME}; skipping sign"
        return 0
    fi

    if ! primary_has_pending_request; then
        printf 'ERROR: no pending CSR for %s was found on the primary\n' "${COMPILER_CERTNAME}" >&2
        exit 1
    fi

    log "Signing ${COMPILER_CERTNAME} on the PE primary"
    primary_exec /opt/puppetlabs/bin/puppetserver ca sign --certname "${COMPILER_CERTNAME}"
}

download_and_verify() {
    log "Downloading signed cert for ${COMPILER_CERTNAME}"
    compiler_exec /opt/puppetlabs/bin/puppet ssl download_cert
    compiler_exec /opt/puppetlabs/bin/puppet ssl verify
}

show_result() {
    log "Shared compiler identity is ready"
    compiler_exec bash -lc "openssl x509 -in /etc/puppetlabs/puppet/ssl/certs/${COMPILER_CERTNAME}.pem -noout -subject -issuer -ext subjectAltName -ext 1.3.6.1.4.1.34380.1.1.13 2>/dev/null || openssl x509 -in /etc/puppetlabs/puppet/ssl/certs/${COMPILER_CERTNAME}.pem -noout -subject -issuer"
}

main() {
    require_container "${PRIMARY_CONTAINER_NAME}"
    require_container "${COMPILER_CONTAINER_NAME}"

    if [ "${FORCE_RENEW}" = "true" ]; then
        clean_compiler_identity
    fi

    if compiler_has_valid_cert; then
        log "Compiler already has a valid shared certificate"
        show_result
        exit 0
    fi

    write_compiler_identity_config
    submit_or_refresh_request
    sign_request
    download_and_verify
    show_result
}

main "$@"

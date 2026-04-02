#!/bin/bash
set -euo pipefail

PRIMARY_CONTAINER_NAME="${PRIMARY_CONTAINER_NAME:-pe-primary}"
COMPILER_CERTNAME="${COMPILER_CERTNAME:-compiler-pool}"
PG_IDENT_PATH="${PG_IDENT_PATH:-/opt/puppetlabs/server/data/postgresql/14/data/pg_ident.conf}"

log() {
    printf '[prepare-primary-puppetdb-access] %s\n' "$*"
}

require_primary() {
    podman exec "${PRIMARY_CONTAINER_NAME}" true >/dev/null 2>&1 || {
        printf 'ERROR: container %s is not reachable via podman exec\n' "${PRIMARY_CONTAINER_NAME}" >&2
        exit 1
    }
}

primary_exec() {
    podman exec "${PRIMARY_CONTAINER_NAME}" "$@"
}

map_line() {
    local map_name="$1"
    local db_user="$2"
    printf '%s %s %s' "${map_name}" "${COMPILER_CERTNAME}" "${db_user}"
}

ensure_map_line() {
    local map_name="$1"
    local db_user="$2"
    local line

    line="$(map_line "${map_name}" "${db_user}")"

    if primary_exec sh -lc "grep -Fqx '${line}' '${PG_IDENT_PATH}'"; then
        return 1
    fi

    primary_exec sh -lc "printf '%s\n' '${line}' >> '${PG_IDENT_PATH}'"
    return 0
}

reload_postgres() {
    primary_exec sh -lc "su - pe-postgres -s /bin/bash -c \"/opt/puppetlabs/server/bin/psql -d pe-puppetdb -c 'select pg_reload_conf();'\" >/dev/null"
}

show_result() {
    primary_exec sh -lc "grep -n '${COMPILER_CERTNAME}' '${PG_IDENT_PATH}'"
}

main() {
    local changed=0

    require_primary

    log "Ensuring Postgres cert-auth mappings exist for ${COMPILER_CERTNAME}"

    ensure_map_line 'pe-puppetdb-pe-puppetdb-map' 'pe-puppetdb' && changed=1 || true
    ensure_map_line 'pe-puppetdb-pe-puppetdb-migrator-map' 'pe-puppetdb-migrator' && changed=1 || true
    ensure_map_line 'pe-puppetdb-pe-puppetdb-read-map' 'pe-puppetdb-read' && changed=1 || true

    if [ "${changed}" -eq 1 ]; then
        log "Reloading primary PostgreSQL configuration"
        reload_postgres
    else
        log "Primary PostgreSQL mappings already present"
    fi

    show_result
}

main "$@"

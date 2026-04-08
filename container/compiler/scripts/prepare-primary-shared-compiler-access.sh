#!/bin/bash
set -euo pipefail

PRIMARY_CONTAINER_NAME="${PRIMARY_CONTAINER_NAME:-pe-primary}"
PRIMARY_PE_CONF_PATH="${PRIMARY_PE_CONF_PATH:-/etc/puppetlabs/enterprise/conf.d/pe.conf}"
PRIMARY_AUTH_CONF_PATH="${PRIMARY_AUTH_CONF_PATH:-/etc/puppetlabs/orchestration-services/conf.d/auth.conf}"
PRIMARY_PUPPETSERVER_AUTH_CONF_PATH="${PRIMARY_PUPPETSERVER_AUTH_CONF_PATH:-/etc/puppetlabs/puppetserver/conf.d/auth.conf}"
PRIMARY_PUPPETDB_CERT_ALLOWLIST_PATH="${PRIMARY_PUPPETDB_CERT_ALLOWLIST_PATH:-/etc/puppetlabs/puppetdb/certificate-allowlist}"
PRIMARY_CONSOLE_CERT_ALLOWLIST_PATH="${PRIMARY_CONSOLE_CERT_ALLOWLIST_PATH:-/etc/puppetlabs/console-services/rbac-certificate-allowlist}"
PRIMARY_LEGACY_CODE_ENV_PATH="${PRIMARY_LEGACY_CODE_ENV_PATH:-/etc/puppetlabs/code/environments/production}"
PRIMARY_CERTNAME="${PRIMARY_CERTNAME:-pe-primary}"
COMPILER_CERTNAMES="${COMPILER_CERTNAMES:-compiler-pool}"
PUPPETDB_LOOKUP_KEY="${PUPPETDB_LOOKUP_KEY:-puppet_enterprise::profile::database::private_temp_puppetdb_hosts}"
LEGACY_PCP_LOOKUP_KEY="${LEGACY_PCP_LOOKUP_KEY:-pe_container_primary_support::shared_compiler_pcp_brokers}"
PCP_RULE_NAME="${PCP_RULE_NAME:-pe-container shared compiler pcp brokers}"
PCP_RULE_SORT_ORDER="${PCP_RULE_SORT_ORDER:-450}"
FILE_SYNC_API_RULE_NAME="${FILE_SYNC_API_RULE_NAME:-pe-container shared compiler file sync api}"
FILE_SYNC_REPO_RULE_NAME="${FILE_SYNC_REPO_RULE_NAME:-pe-container shared compiler file sync repo}"
FILE_SYNC_RULE_SORT_ORDER="${FILE_SYNC_RULE_SORT_ORDER:-450}"
RUN_PRIMARY_PUPPET="${RUN_PRIMARY_PUPPET:-true}"

log() {
    printf '[prepare-primary-shared-compiler-access] %s\n' "$*"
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

compiler_certnames_json() {
    local csv="${COMPILER_CERTNAMES}"
    CSV="${csv}" python3 - <<'PY'
import json
import os

values = [value.strip() for value in os.environ["CSV"].split(",") if value.strip()]
print(json.dumps(values))
PY
}

auth_allow_certnames_json() {
    local csv

    csv="${PRIMARY_CERTNAME}"
    if [ -n "${COMPILER_CERTNAMES}" ]; then
        csv="${csv},${COMPILER_CERTNAMES}"
    fi

    CSV="${csv}" python3 - <<'PY'
import json
import os

seen = []
for value in os.environ["CSV"].split(","):
    value = value.strip()
    if value and value not in seen:
        seen.append(value)

print(json.dumps(seen))
PY
}

set_pe_conf_array_key() {
    local key="$1"
    local json_value="$2"

    primary_exec /bin/bash -lc "
      python3 - <<'PY'
from pathlib import Path

path = Path('${PRIMARY_PE_CONF_PATH}')
key = '\"${key}\"'
line = f'{key} = ${json_value}\\n'

content = path.read_text() if path.exists() else ''
lines = [existing for existing in content.splitlines() if not existing.startswith(key + ' =')]
lines.append(line.rstrip('\\n'))
path.write_text('\\n'.join(lines) + '\\n')
PY
    "
}

remove_pe_conf_key() {
    local key="$1"

    primary_exec /bin/bash -lc "
      python3 - <<'PY'
from pathlib import Path

path = Path('${PRIMARY_PE_CONF_PATH}')
key = '\"${key}\"'

if not path.exists():
    raise SystemExit(0)

lines = [existing for existing in path.read_text().splitlines() if not existing.startswith(key + ' =')]
path.write_text('\\n'.join(lines) + ('\\n' if lines else ''))
PY
    "
}

cleanup_legacy_code_environment_artifacts() {
    log "Removing stale local code-environment artifacts from earlier compiler access experiments"
    primary_exec /bin/bash -lc "
      python3 - <<'PY'
from pathlib import Path
import shutil

base = Path('${PRIMARY_LEGACY_CODE_ENV_PATH}')
site_pp = base / 'manifests' / 'site.pp'
module_dir = base / 'modules' / 'pe_container_primary_support'
begin = '# BEGIN pe-container shared compiler access\\n'
end = '# END pe-container shared compiler access\\n'

if site_pp.exists():
    content = site_pp.read_text()
    if begin in content and end in content:
        start = content.index(begin)
        finish = content.index(end, start) + len(end)
        content = content[:start] + content[finish:]
        site_pp.write_text(content)

if module_dir.exists():
    shutil.rmtree(module_dir)
PY
    "
}

run_primary_puppet_agent() {
    log "Running puppet agent on the primary to apply shared compiler access changes"
    set +e
    primary_exec /opt/puppetlabs/bin/puppet agent -t
    rc=$?
    set -e

    if [ "${rc}" -ne 0 ] && [ "${rc}" -ne 2 ]; then
        return "${rc}"
    fi
}

patch_orchestrator_auth_conf() {
    local allow_certnames_json

    allow_certnames_json="$(auth_allow_certnames_json)"
    log "Patching primary orchestrator auth to allow shared compiler PCP brokers: ${PRIMARY_CERTNAME}, ${COMPILER_CERTNAMES}"

    primary_exec /bin/bash -lc "
      python3 - <<'PY'
from pathlib import Path
import json

path = Path('${PRIMARY_AUTH_CONF_PATH}')
rule_name = '${PCP_RULE_NAME}'
sort_order = int('${PCP_RULE_SORT_ORDER}')
allow = json.loads('''${allow_certnames_json}''')

lines = path.read_text().splitlines()

def find_object_bounds_for_name(target_name):
    name_index = None
    for idx, line in enumerate(lines):
        if f'\"name\": \"{target_name}\"' in line:
            name_index = idx
            break
    if name_index is None:
        return None

    start = name_index
    while start >= 0 and lines[start].strip() != '{':
        start -= 1
    if start < 0:
        raise RuntimeError(f'failed to locate start of auth rule object for {target_name}')

    depth = 0
    end = start
    while end < len(lines):
        depth += lines[end].count('{')
        depth -= lines[end].count('}')
        if depth == 0:
            return start, end
        end += 1
    raise RuntimeError(f'failed to locate end of auth rule object for {target_name}')

rule_lines = [
    '      {',
    '          \"allow\": [',
]
for index, certname in enumerate(allow):
    suffix = ',' if index < len(allow) - 1 else ''
    rule_lines.append(f'              \"{certname}\"{suffix}')
rule_lines.extend([
    '          ],',
    '          \"match-request\": {',
    '              \"path\": \"/server\",',
    '              \"query-params\": {},',
    '              \"type\": \"path\"',
    '          },',
    f'          \"name\": \"{rule_name}\",',
    f'          \"sort-order\": {sort_order}',
    '      }',
])

custom_bounds = find_object_bounds_for_name(rule_name)
if custom_bounds:
    start, end = custom_bounds
    lines[start:end + 1] = rule_lines
else:
    dispatch_bounds = find_object_bounds_for_name('dispatch: allow pcp-brokers')
    if dispatch_bounds is None:
        raise RuntimeError('failed to locate dispatch: allow pcp-brokers rule in auth.conf')
    start, _ = dispatch_bounds
    lines[start:start] = rule_lines + ['  ,']

path.write_text('\\n'.join(lines) + '\\n')
PY
    "
}

patch_auth_conf_rule() {
    local auth_path="$1"
    local target_rule_name="$2"
    local custom_rule_name="$3"
    local sort_order="$4"
    local match_path="$5"
    local allow_certnames_json

    allow_certnames_json="$(auth_allow_certnames_json)"
    primary_exec /bin/bash -lc "
      python3 - <<'PY'
from pathlib import Path
import json

path = Path('${auth_path}')
target_rule_name = '${target_rule_name}'
rule_name = '${custom_rule_name}'
sort_order = int('${sort_order}')
match_path = '${match_path}'
allow = json.loads('''${allow_certnames_json}''')

lines = path.read_text().splitlines()

def find_object_bounds_for_name(target_name):
    name_index = None
    for idx, line in enumerate(lines):
        if f'\"name\": \"{target_name}\"' in line:
            name_index = idx
            break
    if name_index is None:
        return None

    start = name_index
    while start >= 0 and lines[start].strip() != '{':
        start -= 1
    if start < 0:
        raise RuntimeError(f'failed to locate start of auth rule object for {target_name}')

    depth = 0
    end = start
    while end < len(lines):
        depth += lines[end].count('{')
        depth -= lines[end].count('}')
        if depth == 0:
            return start, end
        end += 1
    raise RuntimeError(f'failed to locate end of auth rule object for {target_name}')

rule_lines = [
    '        {',
    '            \"allow\": [',
]
for index, certname in enumerate(allow):
    suffix = ',' if index < len(allow) - 1 else ''
    rule_lines.append(f'                \"{certname}\"{suffix}')
rule_lines.extend([
    '            ],',
    '            \"match-request\": {',
    f'                \"path\": \"{match_path}\",',
    '                \"query-params\": {},',
    '                \"type\": \"path\"',
    '            },',
    f'            \"name\": \"{rule_name}\",',
    f'            \"sort-order\": {sort_order}',
    '        }',
])

custom_bounds = find_object_bounds_for_name(rule_name)
if custom_bounds:
    start, end = custom_bounds
    lines[start:end + 1] = rule_lines
else:
    target_bounds = find_object_bounds_for_name(target_rule_name)
    if target_bounds is None:
        raise RuntimeError(f'failed to locate target auth rule {target_rule_name}')
    start, _ = target_bounds
    lines[start:start] = rule_lines + ['    ,']

path.write_text('\\n'.join(lines) + '\\n')
PY
    "
}

patch_puppetserver_auth_conf() {
    log "Patching primary puppetserver auth for shared compiler file sync access: ${COMPILER_CERTNAMES}"
    patch_auth_conf_rule \
        "${PRIMARY_PUPPETSERVER_AUTH_CONF_PATH}" \
        "puppetlabs file sync api" \
        "${FILE_SYNC_API_RULE_NAME}" \
        "${FILE_SYNC_RULE_SORT_ORDER}" \
        "/file-sync/v1/"
    patch_auth_conf_rule \
        "${PRIMARY_PUPPETSERVER_AUTH_CONF_PATH}" \
        "puppetlabs file sync repo" \
        "${FILE_SYNC_REPO_RULE_NAME}" \
        "${FILE_SYNC_RULE_SORT_ORDER}" \
        "/file-sync-git/"
}

ensure_puppetdb_certificate_allowlist_entries() {
    local certname

    log "Ensuring primary PuppetDB certificate allowlist includes: ${COMPILER_CERTNAMES}"
    IFS=',' read -r -a certnames <<< "${COMPILER_CERTNAMES}"
    for certname in "${certnames[@]}"; do
        certname="$(printf '%s' "${certname}" | xargs)"
        [ -n "${certname}" ] || continue
        primary_exec /bin/bash -lc "
          grep -Fqx '${certname}' '${PRIMARY_PUPPETDB_CERT_ALLOWLIST_PATH}' || printf '%s\n' '${certname}' >> '${PRIMARY_PUPPETDB_CERT_ALLOWLIST_PATH}'
        "
    done
}

ensure_console_certificate_allowlist_entries() {
    local certname

    log "Ensuring primary console-services certificate allowlist includes: ${COMPILER_CERTNAMES}"
    IFS=',' read -r -a certnames <<< "${COMPILER_CERTNAMES}"
    for certname in "${certnames[@]}"; do
        certname="$(printf '%s' "${certname}" | xargs)"
        [ -n "${certname}" ] || continue
        primary_exec /bin/bash -lc "
          grep -Fqx '${certname}' '${PRIMARY_CONSOLE_CERT_ALLOWLIST_PATH}' || printf '%s\n' '${certname}' >> '${PRIMARY_CONSOLE_CERT_ALLOWLIST_PATH}'
        "
    done
}

reload_orchestrator_service() {
    log "Reloading pe-orchestration-services to pick up auth.conf changes"
    if ! primary_exec systemctl reload pe-orchestration-services; then
        primary_exec systemctl restart pe-orchestration-services
    fi
}

reload_puppetserver_service() {
    log "Reloading pe-puppetserver to pick up file sync auth changes"
    if ! primary_exec systemctl reload pe-puppetserver; then
        primary_exec systemctl restart pe-puppetserver
    fi
}

reload_puppetdb_service() {
    log "Reloading pe-puppetdb to pick up certificate allowlist changes"
    if ! primary_exec systemctl reload pe-puppetdb; then
        primary_exec systemctl restart pe-puppetdb
    fi
}

reload_console_services() {
    log "Reloading pe-console-services to pick up certificate allowlist changes"
    if ! primary_exec systemctl reload pe-console-services; then
        primary_exec systemctl restart pe-console-services
    fi
}

show_results() {
    log "Current primary /server authorization rules"
    primary_exec /bin/bash -lc "
      python3 - <<'PY'
import json
from pathlib import Path

path = Path('/etc/puppetlabs/orchestration-services/conf.d/auth.conf')
text = path.read_text()
for marker in ['${PCP_RULE_NAME}', 'dispatch: allow pcp-brokers']:
    if marker in text:
        start = text.index(marker)
        print(text[max(0, start - 160): start + 260])
        print('---')
PY
    "

    log "Current PostgreSQL ident entries for shared compiler certnames"
    primary_exec /bin/bash -lc "
      grep -n '${COMPILER_CERTNAMES%%,*}' /opt/puppetlabs/server/data/postgresql/14/data/pg_ident.conf || true
    "

    log "Current primary PuppetDB certificate allowlist"
    primary_exec /bin/bash -lc "
      cat '${PRIMARY_PUPPETDB_CERT_ALLOWLIST_PATH}'
    "

    log "Current primary console-services certificate allowlist"
    primary_exec /bin/bash -lc "
      cat '${PRIMARY_CONSOLE_CERT_ALLOWLIST_PATH}'
    "
}

main() {
    require_primary
    cleanup_legacy_code_environment_artifacts
    remove_pe_conf_key "${LEGACY_PCP_LOOKUP_KEY}"
    set_pe_conf_array_key "${PUPPETDB_LOOKUP_KEY}" "$(compiler_certnames_json)"

    if [ "${RUN_PRIMARY_PUPPET}" = "true" ]; then
        run_primary_puppet_agent
    fi

    patch_orchestrator_auth_conf
    patch_puppetserver_auth_conf
    ensure_puppetdb_certificate_allowlist_entries
    ensure_console_certificate_allowlist_entries
    reload_orchestrator_service
    reload_puppetserver_service
    reload_puppetdb_service
    reload_console_services
    show_results
}

main "$@"

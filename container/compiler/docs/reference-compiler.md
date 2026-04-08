# Disconnected Compiler Reference Container

This is the first implementation slice of the compiler-container plan.

It does three things:

- builds a separate compiler reference image
- installs `puppet-agent` from the PE primary package repo at first boot
- installs the core PE compiler RPM set from the PE primary package repo at first boot
- bootstraps that container locally with `puppet apply`
- keeps compiler runtime inputs and generated state under project-local `artifacts/`

It does **not** yet do the hard PE-specific work:

- routing real agent compile traffic through a load balancer
- proving filesync/code-distribution behavior under compiler-pool replicas
- recreating a fresh compiler container from persisted state

## Build

```bash
CONTAINER_ENGINE=podman \
make build-compiler-reference COMPILER_IMAGE_VERSION=0.1.0
```

## Runtime

Create local runtime directories:

```bash
mkdir -p artifacts/runtime/pe-compiler-reference/{etc,logs,state,ssl}
```

Start the reference compiler on the same network as the PE primary:

```bash
COMPILER_IMAGE_VERSION=0.1.0 \
COMPILER_FQDN=pe-compiler-01 \
PE_PRIMARY_HOST=pe-primary \
podman-compose -f container/compose/docker-compose.pe-compiler-reference.podman-rootless.yml up -d --no-build
```

The compose profile expects the PE primary network to already exist. The current rootless Podman primary workflow creates `compose_default`, so that is the default network name in the reference compiler profile. Override `PE_NETWORK_NAME` if your compose project uses a different network name.

By default, the compiler profile now assumes a shared logical compiler identity:

- `COMPILER_CERTNAME=compiler-pool`
- shared SSL storage at `artifacts/runtime/pe-compiler-reference/ssl`

Prepare that shared identity once from a running reference compiler container:

```bash
container/compiler/scripts/prepare-shared-identity.sh
```

That helper:

1. writes `csr_attributes.yaml` with `pp_auth_role: pe_compiler`
2. sets `certname=compiler-pool`
3. submits a CSR from the compiler container
4. signs it on the PE primary
5. downloads the signed cert into the shared SSL directory

Prepare one-time primary shared-compiler access on the PE primary:

```bash
container/compiler/scripts/prepare-primary-shared-compiler-access.sh
```

That helper does three things:

- adds `compiler-pool` to the primary PostgreSQL certificate allowlist used by PuppetDB through the primary's `pe.conf`
- patches `/etc/puppetlabs/orchestration-services/conf.d/auth.conf` locally so the orchestrator accepts `compiler-pool` on the PCP broker `/server` endpoint
- patches the primary's local service allowlists for shared compiler traffic:
  - `/etc/puppetlabs/puppetserver/conf.d/auth.conf` for file-sync API and repo access
  - `/etc/puppetlabs/puppetdb/certificate-allowlist` for PuppetDB HTTPS sync access
  - `/etc/puppetlabs/console-services/rbac-certificate-allowlist` for classifier access

After it updates `pe.conf`, it runs `puppet agent -t` on `pe-primary` so the PostgreSQL config reflects the shared compiler identity. It then reloads `pe-orchestration-services`, `pe-puppetserver`, `pe-puppetdb`, and `pe-console-services` to pick up the local shared-compiler auth changes.

It also removes stale local `/etc/puppetlabs/code/...` artifacts from an earlier experiment; it does not write anything into the Code Manager/filesync environment path.

The resulting PostgreSQL access covers:

- `pe-puppetdb`
- `pe-puppetdb-migrator`
- `pe-puppetdb-read`

Once the shared SSL directory exists and the primary PostgreSQL access helper has been run, future compiler replicas should each have their own `COMPILER_ETC_PATH`, `COMPILER_LOGS_PATH`, and `COMPILER_STATE_PATH`, while sharing the same `COMPILER_SHARED_SSL_PATH`.

This shared-pool model has been validated with two concurrent compiler containers:

- `pe-compiler-reference` on host port `18140`
- `pe-compiler-reference-02` on host port `28140`

Each replica had separate `etc`, `logs`, and `state` mounts while reusing the same `compiler-pool` SSL directory.

Example second replica launch:

```bash
mkdir -p artifacts/runtime/pe-compiler-reference-02/{etc,logs,state}

COMPILER_IMAGE_VERSION=0.1.0 \
COMPILER_CONTAINER_NAME=pe-compiler-reference-02 \
COMPILER_HOSTNAME=pe-compiler-02 \
COMPILER_FQDN=pe-compiler-02 \
COMPILER_HOST_PUPPET_PORT=28140 \
COMPILER_ETC_PATH=$PWD/artifacts/runtime/pe-compiler-reference-02/etc \
COMPILER_LOGS_PATH=$PWD/artifacts/runtime/pe-compiler-reference-02/logs \
COMPILER_STATE_PATH=$PWD/artifacts/runtime/pe-compiler-reference-02/state \
COMPILER_SHARED_SSL_PATH=$PWD/artifacts/runtime/pe-compiler-reference/ssl \
podman-compose -p pe-compiler-reference-02 \
  -f container/compose/docker-compose.pe-compiler-reference.podman-rootless.yml \
  up -d --no-build
```

## What Bootstrap Does

At first boot the compiler reference container:

1. validates that systemd is present and that the PE package repo is reachable
2. derives `COMPILER_FQDN` / `COMPILER_CERTNAME`
3. installs `puppet-agent` from `https://pe-primary:8140/packages/current/el-9-x86_64.repo` by default
4. installs the core PE compiler packages from that same PE package repo
5. seeds `/opt/puppetlabs/server/pe_build` so PE profiles can compile locally
6. writes runtime Hiera data into `/puppet/state/compiler/`
7. runs local `puppet apply --certname compiler-pool` against PE's installed modules plus the local wrapper module
8. enables and restarts `pe-puppetdb` and `pe-puppetserver`
9. persists a bootstrap summary and marks the container installed

The local module now renders:

- `/etc/puppetlabs/puppet/puppet.conf`
- `/etc/puppetlabs/facter/facts.d/disconnected_compiler.txt`
- `/puppet/state/compiler/reference-bootstrap.txt`
- local PE compiler profile declarations through `puppet_enterprise::profile::master` and `puppet_enterprise::profile::puppetdb`

That moves the reference compiler past the pure scaffold stage: it now applies PE's own master and PuppetDB profiles locally with the shared `compiler-pool` certname, and it relies on separate one-time primary preparation for shared-identity PCP broker and PuppetDB database access. It still does not yet solve compiler code distribution.

The default compiler package set is:

- `pe-puppet-enterprise-release`
- `pe-java17`
- `pe-bouncy-castle-jars`
- `pe-license`
- `pe-puppetserver`
- `pe-puppetdb`
- `pe-puppetdb-termini`
- `pe-modules`
- `pe-tasks`
- `pe-backup-tools`

If your primary is reachable on a different name or package endpoint, override `PE_PRIMARY_HOST`, `PE_PRIMARY_PORT`, or `PE_PACKAGE_REPO_URL` in the compose environment.
If you need to experiment with a narrower or broader package surface, override `PE_COMPILER_PACKAGE_LIST`.

## Health And Inspection

```bash
podman exec pe-compiler-reference /puppet/healthcheck-compiler.sh
podman exec pe-compiler-reference journalctl -u pe-compiler-bootstrap.service --no-pager
podman exec pe-compiler-reference cat /puppet/state/compiler/bootstrap-summary.txt
```

## Current Boundary

If this container becomes healthy, it means the local disconnected bootstrap harness, shared compiler-pool identity, and PE profile convergence are working.
It does **not** yet mean the container is a fully functional PE compiler behind a load balancer serving real agent compile traffic.

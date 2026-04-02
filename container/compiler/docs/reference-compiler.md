# Disconnected Compiler Reference Container

This is the first implementation slice of the compiler-container plan.

It does three things:

- builds a separate compiler reference image
- installs `puppet-agent` from the PE primary package repo at first boot
- installs the core PE compiler RPM set from the PE primary package repo at first boot
- bootstraps that container locally with `puppet apply`
- keeps compiler runtime inputs and generated state under project-local `artifacts/`

It does **not** yet do the hard PE-specific work:

- requesting/signing compiler certificates
- registering the compiler with PE services
- enabling compile traffic through PE
- recreating a fresh compiler container from persisted state

## Build

```bash
CONTAINER_ENGINE=podman \
make build-compiler-reference COMPILER_IMAGE_VERSION=0.1.0
```

## Runtime

Create local runtime directories:

```bash
mkdir -p artifacts/runtime/pe-compiler-reference/{etc,logs,state}
```

Start the reference compiler on the same network as the PE primary:

```bash
COMPILER_IMAGE_VERSION=0.1.0 \
COMPILER_FQDN=pe-compiler-01 \
PE_PRIMARY_HOST=pe-primary \
podman-compose -f container/compose/docker-compose.pe-compiler-reference.podman-rootless.yml up -d --no-build
```

The compose profile expects the PE primary network to already exist. The current rootless Podman primary workflow creates `compose_default`, so that is the default network name in the reference compiler profile. Override `PE_NETWORK_NAME` if your compose project uses a different network name.

## What Bootstrap Does

At first boot the compiler reference container:

1. validates that systemd and `puppet-agent` are present
2. derives `COMPILER_FQDN` / `COMPILER_CERTNAME`
3. verifies that the PE primary package repo is reachable
4. installs `puppet-agent` from `https://pe-primary:8140/packages/current/el-9-x86_64.repo` by default
5. installs the core PE compiler packages from that same PE package repo
6. writes runtime Hiera data into `/puppet/state/compiler/`
7. runs local `puppet apply` against the module in `container/compiler/puppet/modules/`
8. persists a bootstrap summary and marks the container installed

The local module currently renders:

- `/etc/puppetlabs/puppet/puppet.conf`
- `/etc/puppetlabs/facter/facts.d/disconnected_compiler.txt`
- `/puppet/state/compiler/reference-bootstrap.txt`

That gives us a stable local convergence contract before we start layering in PE-specific compiler integration.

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

If this container becomes healthy, it means the local disconnected bootstrap harness is working.
It does **not** yet mean the container is a functional PE compiler.

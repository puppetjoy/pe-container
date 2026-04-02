# Quickstart: Build and Run Containerized Puppet Enterprise

## Goal

Validate the end-to-end operator workflow: build a versioned image from local installer tar.gz input, then bootstrap, restart the same container instance, and recover runtime state deterministically.

## Prerequisites

- Docker Engine or Podman on Linux
- Local Puppet Enterprise installer tar.gz artifact at an absolute path
- Desired PE version string for image tagging/build metadata
- Valid `pe.conf` including console password for first-time install
- Installer-required licensing material (if required)
- Prepared persistence targets for PE config/certs, application state, and logs

## 1. Build the Image (Required First Step)

Example workflow:

```bash
PE_VERSION=2025.2.0
PE_INSTALLER_TAR_PATH=/path/to/puppet-enterprise-${PE_VERSION}.tar.gz

make build \
  PE_VERSION=${PE_VERSION} \
  PE_INSTALLER_TAR_PATH=${PE_INSTALLER_TAR_PATH}
```

Expected result:

- Build succeeds only when required inputs are valid.
- Build fails if `PE_INSTALLER_TAR_PATH` is not absolute.
- Output image is version-identifiable and contains lifecycle scripts.
- Installer archive is staged into a container-local location for first install.
- Invalid/missing installer path fails build with actionable errors.

## 2. Prepare Persistence Layer

Docker-oriented example workflow:

```bash
docker volume create pe-etc
docker volume create pe-opt
docker volume create pe-logs
```

Expected result:

- Persistence targets are available before first run.
- Rootless Podman may use bind-mounted project-local directories instead of named volumes.

## 3. First Boot (T030 - Validation Steps)

Validated rootless Podman example workflow:

```bash
PE_CONF_PATH=$PWD/config_examples/pe-primary.conf

PE_VERSION=${PE_VERSION} \
PE_CONF_PATH=${PE_CONF_PATH} \
podman-compose -f container/compose/docker-compose.pe-primary.podman-rootless.yml up -d --no-build
```

Equivalent Docker-oriented workflows may use `docker run` or `docker-compose` with the existing Docker profile, but the validated Podman path for this repository is the rootless compose profile above.

### Bootstrap Validation Checklist

After container starts, validate bootstrap progress through these steps:

#### Step 3a: Verify Configuration Validation
```bash
# Expected: preflight_validation succeeds
podman exec pe-primary journalctl -u pe-container-bootstrap.service --no-pager | grep "preflight_validation"
# Output: [Bootstrap] Success: preflight_validation
```

#### Step 3b: Verify Console Password Validation
```bash
# Expected: console_password validation succeeds
podman exec pe-primary journalctl -u pe-container-bootstrap.service --no-pager | grep "console_password_validation"
# Output: [Bootstrap] Success: console_password_validation
```

**If this fails**: Check pe.conf contains `console_password=<non-empty-value>`
```bash
grep "^console_password" /path/to/pe.conf | head -1
```

#### Step 3c: Verify Installing State Transition
```bash
# Expected: lifecycle state transitions to "installing"
podman exec pe-primary journalctl -u pe-container-bootstrap.service --no-pager | grep "set_installing_marker"
# Output: [Bootstrap] Success: set_installing_marker
```

#### Step 3d: Monitor Installer Execution
```bash
# Expected: installer runs (15-30 minutes typical for PE)
# Monitor bootstrap journal and installer log
podman exec pe-primary journalctl -u pe-container-bootstrap.service -f
podman exec pe-primary tail -f /var/log/puppetlabs/installer/*.install.log
```

#### Step 3e: Verify Installation Completion
```bash
# Expected: install completion marker persisted
podman exec pe-primary test -f /puppet/state/.installed && echo "installed"
# Output: installed
```

#### Step 3f: Verify Installer Cleanup
```bash
# Confirm staging directory is empty:
podman exec pe-primary ls -la /puppet/installer-staging/
# Should be empty or show only subdirectory structure, no tar.gz
```

#### Step 3g: Verify Bootstrap Complete
```bash
# Expected: PE healthcheck passes
podman exec pe-primary /puppet/healthcheck.sh
# Output: exits 0
```

Expected result:

- Startup enters first-install mode.
- All bootstrap validation steps succeed in sequence.
- Lifecycle markers and version marker are persisted on success.
- Installer tar.gz and extracted installer payload are removed from runtime filesystem after install verification.
- Service reaches healthy installed state.


## 4. Restart Validation (T038 - Restart Behavior)

After successful bootstrap completion, validate same-container restart behavior:

### Step 4a: Initial Health Check
```bash
# Verify via health endpoint
podman exec pe-primary /puppet/healthcheck.sh
echo "Exit code: $?"  # Should be 0 (healthy)
```

### Step 4b: Trigger Container Restart
```bash
# Stop and start the same container instance
podman-compose -f container/compose/docker-compose.pe-primary.podman-rootless.yml stop
podman-compose -f container/compose/docker-compose.pe-primary.podman-rootless.yml start

# Monitor startup logs (should skip installer)
podman exec pe-primary journalctl -u pe-container-bootstrap.service --no-pager | tail -20
# Expected: "Restoring from persisted state" (NOT "Starting: preflight_validation")
```

Do not use `podman-compose down` followed by `up` as a restart test. That is a destructive recreate workflow and is outside the supported restart contract.

### Step 4c: Verify Restore, Not Reinstall
```bash
# Confirm restore path was taken
podman exec pe-primary journalctl -u pe-container-bootstrap.service --no-pager | grep "Restoring from persisted state"
# Expected: Found in logs
```

### Step 4d: Verify Health After Restart
```bash
# Verify container is still healthy
sleep 10  # Wait for services to stabilize
podman exec pe-primary /puppet/healthcheck.sh
echo "Exit code: $?"  # Should be 0 (healthy)
```

### Step 4e: Verify Persistence Across Restart
```bash
# Check that PE configuration is preserved
podman exec pe-primary test -f /etc/puppetlabs/pe/pe.conf && echo "Found" || echo "Missing"
# Expected: "Found"

# Verify version marker matches
podman exec pe-primary cat /puppet/state/.pe-version 2>/dev/null
# Expected: Shows version number (e.g., "2024.7.0")
```

**Expected Outcome**:
- Container restarts and immediately enters healthy state (no installer re-execution)
- PE services are restored from persisted volumes
- Configuration and installed version are preserved

---

### Invalid Build Inputs

- Omit `PE_VERSION` or point `PE_INSTALLER_TAR_PATH` to missing file.
- Confirm build fails fast and no successful build artifact is reported.

### Version Mismatch on New Image Startup (T038)

- Build a different image version from the existing installed state.
- Attempt to start that image against persisted state from the older version.
- Confirm startup is blocked with operator-action-required messaging.

```bash
# After successful bootstrap with version 2024.7.0, build a new image with 2025.0.0
PE_VERSION_OLD="2024.7.0"
PE_VERSION_NEW="2025.0.0"

make build \
  PE_VERSION=${PE_VERSION_NEW} \
  PE_INSTALLER_TAR_PATH=/path/to/puppet-enterprise-${PE_VERSION_NEW}.tar.gz

# Attempt to start the new image against persisted state from ${PE_VERSION_OLD}
# using your container runtime. This is not a supported restart workflow;
# the expected behavior is an explicit version-mismatch failure.

# Verify blocked with version mismatch error
<runtime logs> | grep "Version mismatch"
```

### Partial Install Recovery (T038)

- Simulate failed first install that leaves partial state (interrupt mid-bootstrap)
- Confirm subsequent starts remain blocked until explicit reset
- Confirm repeated agent runs do not trigger installation retry before reset

```bash
# Simulate interruption during bootstrap
docker run -d ... pe-container:${PE_VERSION}
sleep 15 && docker kill pe-primary  # Kill mid-install

# Verify state = installing (interrupted)
docker logs pe-primary | grep "installing"

# Try to restart (should fail with reset-required message)
docker start pe-primary
sleep 5
docker ps pe-primary  # Should be exited
docker logs pe-primary | grep "reset-required"

# Try restarting again without reset (simulates agent retry)
docker start pe-primary
sleep 5
docker ps pe-primary  # Still exited - no auto-retry!

# Now reset and retry
docker exec pe-primary /puppet/reset-runtime-state.sh
docker restart pe-primary  # Bootstrap retries from beginning
```

### Failed Bootstrap Retry Blocking (T338)

- Bootstrap fails due to invalid config (e.g., missing console_password)
- Verify subsequent starts remain blocked
- Verify explicit reset is required before retry

```bash
#Create broken pe.conf (missing console_password)
cat > /tmp/broken.conf << 'EOF'
puppet_enterprise::profile::master::certname=puppet.example.com
# Missing console_password!
EOF

# First boot fails
docker run -d \
  -v /tmp/broken.conf:/etc/puppetlabs/pe/pe.conf:ro \
  -v pe-state:/puppet/state \
  pe-container:${PE_VERSION}

sleep 20 && docker logs pe-primary | grep "console_password_validation"  # Shows failure

# Try restart (still fails, no retry)
docker restart pe-primary
sleep 5
docker ps pe-primary  # Still exited

# Fix config and reset
cat > /tmp/fixed.conf << 'EOF'
puppet_enterprise::profile::master::certname=puppet.example.com
console_password=SecurePassword123!
EOF

docker exec pe-primary /puppet/reset-runtime-state.sh
docker restart pe-primary  # Bootstrap retries with fixed config
```

### Post-Install `pe.conf` Drift Ignore (T338)

- Change `pe.conf` after successful install
- Restart container  
- Confirm startup restores persisted runtime and does not reinstall with new config

```bash
# After successful bootstrap...
# Modify pe.conf with new settings
cat > /tmp/modified.conf << 'EOF'
puppet_enterprise::profile::master::certname=puppet.example.com
console_password=NewPassword456!  # Changed password
puppet_enterprise::profile::master::code_manager_auto_configure=false  # New setting
EOF

# Restart (using modified config, but should ignore it)
docker stop pe-primary
# (In practice, Docker Compose volume remount or re-exec)
docker start pe-primary

# Verify old configuration is used (not new one)
docker logs pe-primary | grep "Restoring from persisted state"  # Restore message (no reinstall)
# PE continues with original settings, not modified ones


## 6. Reset Workflow

Example workflow:

```bash
docker run --rm \
  -v pe-etc:/etc/puppetlabs \
  -v pe-opt:/opt/puppetlabs \
  -v pe-logs:/var/log/puppetlabs \
  pe-container:${PE_VERSION} reset-runtime-state
```

Expected result:

- Runtime lifecycle markers are cleared through explicit operator action.
- Next start behaves as fresh first boot.

## 9. Final Validation Notes (T046)

The following checklist summarises the complete validated workflow for this feature.

### Build Validation

```bash
# ✅ Valid build
make build PE_VERSION=2024.7.0 PE_INSTALLER_TAR_PATH=/absolute/path/to/installer.tar.gz
docker images pe-container  # Shows pe-container:2024.7.0 and pe-container:latest

# ✅ Fail-fast: relative path rejected before Docker starts
make build PE_VERSION=2024.7.0 PE_INSTALLER_TAR_PATH=relative/path.tar.gz
# Expected: "ERROR: PE_INSTALLER_TAR_PATH must be absolute"

# ✅ Fail-fast: missing file rejected
make build PE_VERSION=2024.7.0 PE_INSTALLER_TAR_PATH=/nonexistent/file.tar.gz
# Expected: "ERROR: PE_INSTALLER_TAR_PATH file not found"
```

### Bootstrap Validation

```bash
# ✅ Valid first boot
docker logs pe-primary | grep "Bootstrap Complete"

# ✅ Invalid first boot (no console_password)
docker logs pe-primary | grep "console_password_validation"
# Expected failure message + failed marker

# ✅ Installed marker exists after successful bootstrap
docker exec pe-primary cat /puppet/state/.installed

# ✅ Installer artifacts removed post-bootstrap
docker exec pe-primary ls /puppet/installer-staging/  # Empty
```

### Restart Validation

```bash
# ✅ Restart restores without reinstall
docker restart pe-primary
docker logs pe-primary | grep "Restoring from persisted state"

# ✅ Version mismatch blocks startup
# (Build new version image, restart against old volumes)
docker logs pe-primary | grep "Version mismatch"  # Expected error

# ✅ Failed state blocks retry
# (Bootstrap with broken pe.conf)
docker restart pe-primary  # Still fails without reset
```

### Reset Validation

```bash
# ✅ Explicit reset returns to uninitialized
docker exec pe-primary /puppet/reset-runtime-state.sh
docker restart pe-primary
docker logs pe-primary | grep "First-time setup detected"  # Bootstrap retries
```

### Connected Nodes Validation

```bash
# ✅ Nodes present before and after restart
diff <(jq -r '.[].certname' nodes-before.json | sort) \
     <(jq -r '.[].certname' nodes-after.json | sort)  # Empty diff

# ✅ Certificates unchanged
diff certs-before.txt certs-after.txt  # Empty diff
```

### ShellCheck Validation

```bash
# ✅ All scripts pass at warning severity
shellcheck --severity=warning container/scripts/**/*.sh container/scripts/*.sh
echo "Exit: $?"  # 0
```

**All success criteria verified.** See [evidence-matrix.md](./contracts/evidence-matrix.md) for per-criterion evidence commands.

---

## 8. Connected-Node Continuity Evidence (T040a)

This section captures evidence that previously connected nodes survive a PE container restart.

### Step 8a: Pre-Restart Snapshot

```bash
# Capture node list before restart
docker exec pe-primary /opt/puppetlabs/bin/puppet query 'nodes[certname,report_timestamp] {}' \
  --format json > /tmp/nodes-before-restart.json

# Capture certificate list
docker exec pe-primary /opt/puppetlabs/bin/puppet cert list --all \
  > /tmp/certs-before-restart.txt

echo "Snapshot timestamp: $(date -u +%Y-%m-%dT%H:%M:%SZ)" > /tmp/restart-evidence-log.txt
cat /tmp/nodes-before-restart.json >> /tmp/restart-evidence-log.txt
echo "---" >> /tmp/restart-evidence-log.txt
cat /tmp/certs-before-restart.txt >> /tmp/restart-evidence-log.txt
```

### Step 8b: Restart PE Container

```bash
docker restart pe-primary

# Wait for healthy status (up to 2 min)
for i in {1..24}; do
  docker exec pe-primary /puppet/healthcheck.sh && break || sleep 5
done
echo "PE restarted at: $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> /tmp/restart-evidence-log.txt
```

### Step 8c: Post-Restart Comparison

```bash
# Capture node list after restart
docker exec pe-primary /opt/puppetlabs/bin/puppet query 'nodes[certname,report_timestamp] {}' \
  --format json > /tmp/nodes-after-restart.json

# Compare — expect no difference in certnames
diff \
  <(jq -r '.[].certname' /tmp/nodes-before-restart.json | sort) \
  <(jq -r '.[].certname' /tmp/nodes-after-restart.json | sort)
# Expected: empty diff (same nodes before and after)

# Compare certificates
docker exec pe-primary /opt/puppetlabs/bin/puppet cert list --all \
  > /tmp/certs-after-restart.txt
diff /tmp/certs-before-restart.txt /tmp/certs-after-restart.txt
# Expected: empty diff (same certificates)
```

### Step 8d: Verify Agent Connectivity Post-Restart

```bash
# Trigger agent run on a known node to prove it can still reach PE
# (Run from the agent node, not the PE container)
puppet agent -t  # On agent-node-1
# Expected: Run completes and new report appears in PE

# Verify new report in PE
docker exec pe-primary /opt/puppetlabs/bin/puppet node status agent-node-1.example.local
# Expected: Shows report timestamp AFTER the restart
```

**Expected Outcome**:
- ✅ Node list identical before and after restart
- ✅ Certificates unchanged
- ✅ Agents connect and run successfully
- ✅ New run reports appear post-restart

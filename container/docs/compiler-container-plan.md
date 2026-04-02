# Compiler Container Plan

## Purpose

This document captures the design plan for a containerized PE compiler feature.
It is intentionally separate from the current PE primary-container scope.

## Problem Statement

PE compilers are not just "extra Puppet Servers".
In the supported PE workflow, a compiler starts life as a managed infrastructure node and is provisioned from the primary.

That is not the target for this feature.

The feature goal is to build a compiler container that interoperates with the PE primary while remaining operationally disconnected from PE infrastructure management. In practice, that means:

- fast to launch
- safe to destroy
- minimally coupled to the primary
- not dependent on a full reprovision cycle for every start
- not listed as PE infrastructure
- not managed as a Puppet agent node
- initialized locally with `puppet apply`

## PE Reality We Must Respect

Based on PE documentation and the current primary install:

- The primary server is still the control plane.
- A compiler contains Puppet Server, catalog compilation, and file sync components.
- The primary still owns certificates, inventory, orchestration state, and code distribution.

That means a disconnected compiler container is still not a standalone artifact.
It will remain logically attached to the PE primary for trust, code, and service integration even if it is not represented as a managed infrastructure node.

## Definition Of "Loosely Coupled"

For this feature, "loosely coupled" should mean:

- launching a compiler does not require rerunning the full PE installer
- launching a compiler does not require rerunning `puppet infrastructure provision compiler`
- the compiler has its own local runtime state and identity
- the primary-side integration needed for certs, classification, and file sync is small and automatable
- teardown requires bounded cleanup on the primary, not a long manual decommissioning process
- the compiler does not need to appear in the PE infrastructure list
- the compiler does not run a long-lived Puppet agent to converge itself

It does **not** mean:

- the compiler can exist without the primary
- the compiler can ignore PE trust and service integration requirements
- the compiler can be cloned blindly without handling identity and certificates

## Primary Technical Decision

Do **not** model the compiler container as a PE Infrastructure Agent.
Do **not** rely on `puppet infrastructure provision compiler` as the steady-state mechanism.

Instead:

- treat the compiler as a locally managed appliance
- render and apply compiler configuration inside the container with `puppet apply`
- integrate with the PE primary only at the edges required for trust, code, and service participation

This is a deliberate departure from the standard PE compiler provisioning workflow.

## Recommended Strategy

Use a three-phase approach.

### Phase 1: Build A Disconnected Reference Compiler

First, we need one compiler container that can initialize itself locally with `puppet apply` and then interoperate with the primary as a compiler.
This is still a discovery phase, but the discovery target is the minimum disconnected compiler, not the PE-managed workflow.

#### Objective

Produce a working compiler container that:

- does not register itself as PE infrastructure
- does not run a long-lived Puppet agent for self-management
- converges itself with `puppet apply`
- becomes usable for catalog compilation against the PE primary

#### Implementation Shape

- Create a compiler image based on EL9.
- Include:
  - systemd
  - puppet-agent
  - runtime utilities needed for compiler services
- Join the same container network as the primary.
- Give the compiler a stable FQDN and certname.
- Add a local Puppet environment used only for compiler bootstrap.
- Run `puppet apply` inside the container to install and configure compiler services.

#### What To Capture

- packages and services actually required for compiler behavior
- users and groups required by those services
- systemd units and enablement
- config that must be rendered from runtime inputs
- cert and identity material that must remain unique per compiler
- the minimum primary-side trust and service integration required
- what can be managed entirely by local `puppet apply`

#### Deliverable

A reference disconnected compiler container that can start, converge, and interoperate with the primary without appearing as PE-managed infrastructure.

### Phase 2: Separate Generic Compiler Bits From Identity-Specific Bits

Once the reference compiler exists, split its state into:

- image-bakeable state
- per-compiler persistent state
- primary-owned integration state

#### Likely Bakeable

- installed compiler packages
- generic service wiring
- stable directory layout
- common system users/groups
- generic runtime helpers

#### Likely Per-Compiler

- certificates and private keys
- certname/FQDN-specific config
- local filesync/code cache
- any runtime-generated IDs tied to one compiler instance

#### Likely Primary-Owned

- CA state
- compiler trust material
- code-manager/filesync awareness of the compiler
- any service-registration state PE requires for compile traffic

#### Deliverable

A compiler image that already contains the expensive installed compiler software and service layout, so first boot only performs identity-specific rendering and final PE integration.

### Phase 3: Build The On-Demand Compiler Runtime

After Phase 2, implement the real feature:

- launch a new compiler container from a prepared compiler image
- inject its FQDN/certname at runtime
- mount compiler-local persisted state
- run local `puppet apply`
- perform only the minimum PE integration flow
- start compiler services

#### Desired Runtime Flow

1. Container starts with supplied `COMPILER_FQDN`.
2. If local compiler state exists, restore it and start services.
3. If no local state exists:
   - render compiler configuration from runtime inputs
   - obtain/sign certs or inject trust material
   - run local `puppet apply`
   - perform only the minimum PE-side compiler enablement needed
   - initialize local runtime state
4. Start compiler services.
5. Expose health and readiness checks.

#### Target Outcome

Launching a new compiler should look closer to "register and start" than "install and provision a new node from zero".

## Automation Module Boundary

Compiler-container automation should live in its own Puppet module, not in the control repo currently used for Code Manager demonstrations and client-node code.

That module location is still an open design decision:

- it may live inside this repository if we want the container feature and its bootstrap code versioned together
- it may live in a separate repository if we want cleaner reuse and a harder boundary between product code and automation code

The important constraint is:

- `../pe-container-control-repo` should remain focused on managed node code and Code Manager behavior
- compiler bootstrap automation should be developed and versioned separately

Not recommended for the first iteration:

- running the full control repo as if the compiler were a normally managed agent node
- depending on PE console classification as the primary source of compiler configuration
- coupling compiler launch to infrastructure-node lifecycle in the primary
- placing compiler-container automation in the existing control repo

## Proposed Repository Work

### In This Repo

- add `container/docs/compiler-container-plan.md`
- add a compiler bootstrap/runbook
- add a compiler compose profile for the reference topology
- add a compiler container image or image variant
- add helper scripts to:
  - initialize a disconnected compiler
  - inspect/capture compiler state
  - perform explicit PE-side registration/cleanup steps

### In The Compiler Automation Module

- add compiler bootstrap manifests for `puppet apply`
- add any profiles/classes needed for disconnected compiler runtime
- add templates/data handling for compiler-specific config rendering

## Operational Model To Target

### Launch

- operator chooses a compiler FQDN
- container starts on the PE network
- container applies its local compiler profile with `puppet apply`
- compiler performs only the PE integration needed to participate in compile traffic
- compiler becomes healthy and available for catalog compilation

### Restart

- same-container `stop` / `start` must work first
- recreate-from-image plus compiler state is a later milestone

### Teardown

- stop container
- remove compiler-local state if desired
- run explicit cleanup on the primary for cert/inventory/classification as needed

We should design cleanup as an explicit helper, not an implicit side effect of container deletion.

## Open Questions

- What is the minimum PE-side state that must exist before a disconnected compiler can start successfully?
- Which compiler files are truly identity-bound and cannot be baked into an image?
- Which parts of standard compiler provisioning can be replaced with local `puppet apply` plus API/certificate operations?
- What is the smallest safe teardown operation on the primary?
- How should agents be routed to compilers in containerized topologies: direct `server_list`, load balancer, or another pattern?
- Should the compiler automation module live in this repository or in a separate repository?

## Recommended Next Steps

1. Define the minimum compiler runtime inputs:
   - compiler FQDN / certname
   - primary hostname
   - trust/cert inputs
   - code/filesync inputs
2. Create a reference compiler container image with a local Puppet bootstrap environment.
3. Implement a first-pass compiler profile applied with `puppet apply`.
4. Capture the resulting compiler filesystem, service state, and primary-side integration points.
5. Use that evidence to define:
   - image contents
   - runtime-mounted state
   - lightweight PE integration flow
6. Only after that, optimize launch and teardown ergonomics.

## Success Criteria For The Planning Phase

- We can launch one disconnected compiler container without making it a PE-managed infrastructure node.
- We can converge that compiler locally with `puppet apply`.
- We can identify which parts of compiler state belong in:
  - the image
  - local persisted state
  - the primary
- We have a credible path to make compiler launch fast while preserving the PE integration it still requires.

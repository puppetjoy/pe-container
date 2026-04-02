.PHONY: help build build-compiler-reference run reset-state healthcheck

# PE Container Build and Runtime Helpers
# Usage: make build PE_VERSION=2024.1 PE_INSTALLER_TAR_PATH=/path/to/installer.tar.gz

CONTAINER_ENGINE ?= docker
PE_VERSION ?= 
PE_INSTALLER_TAR_PATH ?= 
PE_INSTALLER_CONTEXT_PATH ?= container/assets/pe-installer/installer.tar.gz
CONTAINER_NAME ?= pe-primary
IMAGE_NAME ?= pe-container
IMAGE_REF ?= $(IMAGE_NAME):$(PE_VERSION)
COMPILER_IMAGE_NAME ?= pe-compiler-reference
COMPILER_IMAGE_VERSION ?= dev

help:
	@echo "Puppet Enterprise Container Commands"
	@echo ""
	@echo "Container engine: $(if $(CONTAINER_ENGINE),$(CONTAINER_ENGINE),<not found>)"
	@echo ""
	@echo "Build targets:"
	@echo "  make build PE_VERSION=<version> PE_INSTALLER_TAR_PATH=<absolute/path/to/installer.tar.gz>"
	@echo "  make build-compiler-reference COMPILER_IMAGE_VERSION=<version>"
	@echo ""
	@echo "Runtime targets:"
	@echo "  make run CONTAINER_NAME=<name> IMAGE_NAME=<image> PE_VERSION=<version>"
	@echo "  make reset-state CONTAINER_NAME=<name>"
	@echo "  make healthcheck CONTAINER_NAME=<name>"
	@echo ""
	@echo "Podman rootless compose profile: container/compose/docker-compose.pe-primary.podman-rootless.yml"
	@echo "Compiler reference profile: container/compose/docker-compose.pe-compiler-reference.podman-rootless.yml"
	@echo ""

build:
	@if [ -z "$(CONTAINER_ENGINE)" ]; then \
		echo "ERROR: No supported container engine found (expected podman or docker)"; \
		exit 1; \
	fi
	@if [ -z "$(PE_VERSION)" ] || [ -z "$(PE_INSTALLER_TAR_PATH)" ]; then \
		echo "ERROR: PE_VERSION and PE_INSTALLER_TAR_PATH are required"; \
		echo "Usage: make build PE_VERSION=<version> PE_INSTALLER_TAR_PATH=<path>"; \
		exit 1; \
	fi
	@echo "[Build] Validating PE_VERSION and PE_INSTALLER_TAR_PATH..."
	@if [ ! -f "$(PE_INSTALLER_TAR_PATH)" ]; then \
		echo "ERROR: Installer file not found: $(PE_INSTALLER_TAR_PATH)"; \
		exit 1; \
	fi
	@if ! tar -tzf "$(PE_INSTALLER_TAR_PATH)" > /dev/null 2>&1; then \
		echo "ERROR: PE_INSTALLER_TAR_PATH is not a valid tar.gz archive: $(PE_INSTALLER_TAR_PATH)"; \
		exit 1; \
	fi
	@case "$(PE_INSTALLER_TAR_PATH)" in \
		/*) ;; \
		*) echo "ERROR: PE_INSTALLER_TAR_PATH must be an absolute path (start with /): $(PE_INSTALLER_TAR_PATH)"; exit 1 ;; \
	esac
	@mkdir -p "$(dir $(PE_INSTALLER_CONTEXT_PATH))"
	@echo "[Build] Staging installer into OCI build context: $(PE_INSTALLER_CONTEXT_PATH)"
	@cp -f "$(PE_INSTALLER_TAR_PATH)" "$(PE_INSTALLER_CONTEXT_PATH)"
	@echo "[Build] Starting $(CONTAINER_ENGINE) build with PE_VERSION=$(PE_VERSION)..."
	@set -e; \
	"$(CONTAINER_ENGINE)" build \
		--build-arg PE_VERSION="$(PE_VERSION)" \
		--build-arg PE_INSTALLER_TAR_PATH="$(PE_INSTALLER_TAR_PATH)" \
		--build-arg PE_INSTALLER_TAR_CONTEXT_PATH="$(PE_INSTALLER_CONTEXT_PATH)" \
		--tag "$(IMAGE_NAME):$(PE_VERSION)" \
		--tag "$(IMAGE_NAME):latest" \
		--file container/Dockerfile \
		.; \
	status=$$?; \
	rm -f "$(PE_INSTALLER_CONTEXT_PATH)"; \
	if [ $$status -eq 0 ]; then \
		echo "[Build] SUCCESS: Image tagged as $(IMAGE_NAME):$(PE_VERSION)"; \
	else \
		echo "[Build] FAILED"; \
		exit $$status; \
	fi

build-compiler-reference:
	@if [ -z "$(CONTAINER_ENGINE)" ]; then \
		echo "ERROR: No supported container engine found (expected podman or docker)"; \
		exit 1; \
	fi
	@echo "[Build] Starting $(CONTAINER_ENGINE) build for compiler reference image ($(COMPILER_IMAGE_NAME):$(COMPILER_IMAGE_VERSION))..."
	@"$(CONTAINER_ENGINE)" build \
		--build-arg COMPILER_IMAGE_VERSION="$(COMPILER_IMAGE_VERSION)" \
		--tag "$(COMPILER_IMAGE_NAME):$(COMPILER_IMAGE_VERSION)" \
		--tag "$(COMPILER_IMAGE_NAME):latest" \
		--file container/compiler/Dockerfile \
		.

run:
	@if [ -z "$(CONTAINER_ENGINE)" ]; then \
		echo "ERROR: No supported container engine found (expected podman or docker)"; \
		exit 1; \
	fi
	@if [ -z "$(PE_VERSION)" ]; then \
		echo "ERROR: PE_VERSION is required"; \
		exit 1; \
	fi
	"$(CONTAINER_ENGINE)" run \
		--name "$(CONTAINER_NAME)" \
		--detach \
		--volume pe-config:/etc/puppetlabs \
		--volume pe-data:/opt/puppetlabs \
		--volume pe-logs:/var/log/puppetlabs \
		"$(IMAGE_REF)"

reset-state:
	@if [ -z "$(CONTAINER_ENGINE)" ]; then \
		echo "ERROR: No supported container engine found (expected podman or docker)"; \
		exit 1; \
	fi
	"$(CONTAINER_ENGINE)" exec "$(CONTAINER_NAME)" /puppet/reset-runtime-state.sh

healthcheck:
	@if [ -z "$(CONTAINER_ENGINE)" ]; then \
		echo "ERROR: No supported container engine found (expected podman or docker)"; \
		exit 1; \
	fi
	"$(CONTAINER_ENGINE)" exec "$(CONTAINER_NAME)" /puppet/healthcheck.sh

# TODO: Additional targets for compose stack management

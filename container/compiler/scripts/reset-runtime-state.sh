#!/bin/bash
set -euo pipefail

exec /puppet/compiler-entrypoint.sh reset-runtime-state

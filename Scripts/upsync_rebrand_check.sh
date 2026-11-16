#!/usr/bin/env bash
# AppBrandingTests reports offending locale values and Swift/JS/TS literals.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/test_environment.sh
make test-fast FILTER=AppBrandingTests

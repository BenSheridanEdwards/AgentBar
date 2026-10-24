#!/usr/bin/env bash

# Opt-in, warning-only declarative-style lint for plugin TypeScript (eslint.config.mjs).
# Not run by Scripts/lint.sh, `make check`, or CI. Extra arguments are passed to ESLint,
# e.g. `--format json`.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ESLINT_DIR="${ROOT_DIR}/.build/lint-tools/eslint"

ESLINT_VERSION="10.13.0"
TYPESCRIPT_ESLINT_PARSER_VERSION="8.72.0"
# @typescript-eslint/parser requires the JavaScript TypeScript API (<6.1); the gating tsc stays on TypeScript 7.
TYPESCRIPT_VERSION="6.0.3"

log() { printf '%s\n' "$*" >&2; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

command -v node >/dev/null 2>&1 || fail "Node.js is required to run ESLint."
command -v npm >/dev/null 2>&1 || fail "npm is required to install ESLint."

installed_version() {
  node -p "require('$1/package.json').version" 2>/dev/null || true
}

eslint_installed() {
  [[ "$(installed_version "${ESLINT_DIR}/node_modules/eslint")" == "${ESLINT_VERSION}" ]] \
    && [[ "$(installed_version "${ESLINT_DIR}/node_modules/@typescript-eslint/parser")" \
      == "${TYPESCRIPT_ESLINT_PARSER_VERSION}" ]] \
    && [[ "$(installed_version "${ESLINT_DIR}/node_modules/typescript")" == "${TYPESCRIPT_VERSION}" ]]
}

if ! eslint_installed; then
  log "==> Installing ESLint ${ESLINT_VERSION} into ${ESLINT_DIR}"
  rm -rf "$ESLINT_DIR"
  mkdir -p "$ESLINT_DIR"
  printf '{ "private": true }\n' > "${ESLINT_DIR}/package.json"
  npm install --prefix "$ESLINT_DIR" --save-exact --ignore-scripts --no-audit --no-fund --loglevel=error \
    "eslint@${ESLINT_VERSION}" \
    "@typescript-eslint/parser@${TYPESCRIPT_ESLINT_PARSER_VERSION}" \
    "typescript@${TYPESCRIPT_VERSION}" >&2
fi

cd "$ROOT_DIR"
exec node "${ESLINT_DIR}/node_modules/eslint/bin/eslint.js" \
  --config "${ROOT_DIR}/eslint.config.mjs" \
  --no-warn-ignored \
  "$@" \
  "Sources/CodexBarCore/Resources/Plugins/*.ts"

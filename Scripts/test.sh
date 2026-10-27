#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GROUP_SIZE="${CODEXBAR_TEST_GROUP_SIZE:-12}"
SUITE_TIMEOUT="${CODEXBAR_TEST_SUITE_TIMEOUT:-180}"
RETRY_NON_TIMEOUT_FAILURES="${CODEXBAR_TEST_RETRY_NON_TIMEOUT_FAILURES:-1}"

cd "${ROOT_DIR}"

source "${ROOT_DIR}/Scripts/test_environment.sh"

ARGS=(
  --group-size "${GROUP_SIZE}"
  --timeout "${SUITE_TIMEOUT}"
)

case "${RETRY_NON_TIMEOUT_FAILURES}" in
  0) ARGS+=(--no-retry-non-timeout-failures) ;;
  1) ;;
  *)
    echo "CODEXBAR_TEST_RETRY_NON_TIMEOUT_FAILURES must be 0 or 1" >&2
    exit 2
    ;;
esac

if [[ -n "${CODEXBAR_TEST_SHARD_INDEX:-}" || -n "${CODEXBAR_TEST_SHARD_COUNT:-}" ]]; then
  ARGS+=(
    --shard-index "${CODEXBAR_TEST_SHARD_INDEX:?CODEXBAR_TEST_SHARD_COUNT requires CODEXBAR_TEST_SHARD_INDEX}"
    --shard-count "${CODEXBAR_TEST_SHARD_COUNT:?CODEXBAR_TEST_SHARD_INDEX requires CODEXBAR_TEST_SHARD_COUNT}"
  )
fi

WATCH_PID=""
RUNNER_PID=""
stop_runner() {
  trap '' INT TERM
  if [[ -n "${RUNNER_PID}" ]]; then
    kill -INT "${RUNNER_PID}" 2>/dev/null || true
    wait "${RUNNER_PID}" || true
  fi
  exit "$1"
}
stop_dock_watch() {
  local status=$?
  trap - EXIT
  if [[ -n "${WATCH_PID}" ]]; then
    kill -TERM "${WATCH_PID}" 2>/dev/null || true
    wait "${WATCH_PID}" || status=1
    python3 "${ROOT_DIR}/Scripts/dock_visibility_watch.py" --check "${WATCH_OUT}" || status=1
    rm -f "${WATCH_OUT}"
    rmdir "${WATCH_DIR}" 2>/dev/null || true
  fi
  exit "${status}"
}
trap stop_dock_watch EXIT
trap 'stop_runner 130' INT
trap 'stop_runner 143' TERM

if [[ "$(uname -s)" == Darwin && "${AGENTBAR_ALLOW_DOCK_TEST_UI:-}" != 1 ]]; then
  WATCH_DIR="$(mktemp -d -t agentbar-dock-watch)"
  WATCH_OUT="${WATCH_DIR}/foreground.jsonl"
  python3 "${ROOT_DIR}/Scripts/dock_visibility_watch.py" --root-pid "$$" --out "${WATCH_OUT}" &
  WATCH_PID=$!
  # Do not let a fast test become part of the watcher's initial Foreground baseline.
  while [[ ! -f "${WATCH_OUT}" ]]; do
    if ! kill -0 "${WATCH_PID}" 2>/dev/null; then
      echo "Dock visibility watcher failed before capturing its baseline." >&2
      exit 1
    fi
    sleep 0.05
  done
fi

status=0
python3 "${ROOT_DIR}/Scripts/ci_swift_test_by_suite.py" "${ARGS[@]}" "$@" &
RUNNER_PID=$!
wait "${RUNNER_PID}" || status=$?
exit "${status}"

#!/usr/bin/env bash

set -euo pipefail

lint_result="${1:-}"
changes_result="${2:-}"
macos_tests_required="${3:-}"
macos_test_result="${4:-}"
macos_tests_deferred="${5:-}"
linux_musl_build_required="${6:-}"
linux_musl_build_result="${7:-}"
linux_build_result="${8-<missing>}"
linux_build_required="${9-<missing>}"
hosted_linux_ci="${10-true}"

if [[ "$lint_result" != "success" ]]; then
  printf 'lint job finished with %s\n' "${lint_result:-<empty>}" >&2
  exit 1
fi

if [[ "$changes_result" != "success" ]]; then
  printf 'changes job finished with %s\n' "${changes_result:-<empty>}" >&2
  exit 1
fi

# A missing variable is disabled, matching the workflow's explicit 'true' check.
# Omitted arguments retain the original contract for existing callers.
if [[ "$hosted_linux_ci" != true ]]; then
  warning='Linux CLI builds not run: hosted runners disabled (billing)'
  printf 'WARNING: %s\n' "$warning"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '\n> **Warning:** %s\n' "$warning" >> "$GITHUB_STEP_SUMMARY"
  fi
  if [[ "$linux_build_result" != skipped || "$linux_musl_build_result" != skipped ]]; then
    printf 'Hosted Linux CI disabled but jobs did not skip: glibc=%s musl=%s\n' \
      "$linux_build_result" "$linux_musl_build_result" >&2
    exit 1
  fi
  for required in "$linux_build_required" "$linux_musl_build_required"; do
    if [[ "$required" != true && "$required" != false ]]; then
      printf 'Invalid Linux path gate while hosted CI disabled: %s\n' "$required" >&2
      exit 1
    fi
  done
  printf 'Linux glibc and musl CLI jobs skipped because hosted Linux CI is disabled.\n'
else
  case "${linux_build_required}:${linux_build_result}" in
    true:success)
      printf 'Linux glibc CLI matrix passed.\n'
      ;;
    false:skipped)
      printf 'Linux glibc CLI matrix skipped by its path gate.\n'
      ;;
    *)
      printf 'Linux glibc build gate/result mismatch: required=%s result=%s\n' \
        "${linux_build_required:-<empty>}" "${linux_build_result:-<empty>}" >&2
      exit 1
      ;;
  esac
fi

case "${macos_tests_required}:${macos_tests_deferred}:${macos_test_result}" in
  true:false:success)
    printf 'Lint and macOS Swift test shards passed.\n'
    ;;
  false:false:skipped)
    printf 'Lint passed; macOS Swift tests skipped by the macOS test gate.\n'
    ;;
  true:true:skipped)
    printf 'macOS Swift tests are required but deferred; aggregate CI remains incomplete\n' >&2
    exit 1
    ;;
  *)
    printf 'macOS test gate/result mismatch: required=%s deferred=%s result=%s\n' \
      "${macos_tests_required:-<empty>}" "${macos_tests_deferred:-<empty>}" \
      "${macos_test_result:-<empty>}" >&2
    exit 1
    ;;
esac

if [[ "$hosted_linux_ci" == true ]]; then
  case "${linux_musl_build_required}:${linux_musl_build_result}" in
    true:success)
      printf 'Linux musl CLI build passed.\n'
      ;;
    false:skipped)
      printf 'Linux musl CLI build skipped by its path gate.\n'
      ;;
    *)
      printf 'Linux musl build gate/result mismatch: required=%s result=%s\n' \
        "${linux_musl_build_required:-<empty>}" "${linux_musl_build_result:-<empty>}" >&2
      exit 1
      ;;
  esac
fi

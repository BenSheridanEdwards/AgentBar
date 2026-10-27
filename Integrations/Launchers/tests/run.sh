#!/bin/bash
# Behavioural tests: every provider and Agent Bar call goes to a temporary fake.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SUITE=$(mktemp -d "${TMPDIR:?}/agentbar-launchers.XXXXXX")
# Only synthetic files are created here; never touch the caller's account stores.
cleanup() { find "$SUITE" -depth -delete; }
trap cleanup EXIT
FAILURES=0
TESTS=0

fail() { printf '  %s\n' "$*" >&2; return 1; }
contains() { grep -F -- "$2" "$1" >/dev/null || fail "Missing '$2' in $(basename "$1")"; }
absent() { [[ ! -s "$1" ]] || fail "Unexpected calls in $(basename "$1")"; }
status_is() { [[ "$ACTUAL" == "$1" ]] || fail "Expected exit $1, got $ACTUAL: $(cat "$CASE/stderr")"; }
count_is() {
    local count=0
    [[ ! -f "$1" ]] || count=$(wc -l < "$1" | tr -d ' ')
    [[ "$count" == "$2" ]] || fail "Expected $2 calls, got $count in $(basename "$1")"
}

setup() {
    CASE="$SUITE/$TESTS"
    mkdir -p "$CASE/bin" "$CASE/home with space" "$CASE/other home"
    export CASE TEST_HOME="$CASE/home with space"
    export PATH="$ROOT/shims:$CASE/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    export MODE=stay CHILD_CODE=0 GUARD_CODE=0 GUARD_ACCOUNT=yes LIVE_CLAUDE=yes
    export AB_HEARTBEAT_SECONDS=1
    unset CODEX_HOME CLAUDE_CONFIG_DIR AGENTBAR_STEP_ACCOUNT AGENTBAR_STEP_AGENT AGENTBAR_STEP_PROVIDER
    cat > "$CASE/bin/agentbar" <<'FAKE'
#!/bin/bash
printf '%s\n' "$*" >> "$CASE/agentbar.calls"
case "$1 $2" in
    'agents heartbeat')
        if [[ ! -f "$CASE/registered" ]]; then exit 64; fi
        printf '%s\n' "$PPID" >> "$CASE/heartbeat.parents"
        exit 0 ;;
    'agents register') touch "$CASE/registered"; exit 0 ;;
    'accounts recommend')
        provider=codex
        key=codex-main
        action=stay
        [[ "$MODE" != claude* ]] || { provider=claude; key=claude-main; }
        [[ "$MODE" != wait ]] || action=wait
        [[ "$MODE" != no-account ]] || key=''
        [[ "$MODE" != malformed ]] || { printf 'invalid json\n'; exit 0; }
        if [[ "$MODE" == handoff* && -s "$CASE/child.calls" ]]; then key=codex-next; fi
        printf '{"recommendedNext":{"action":"%s","provider":"%s","accountKey":"%s","waitUntil":"2026-10-28T10:00:00Z"},"fallbackChain":[]}\n' "$action" "$provider" "$key"
        ;;
    'accounts switch')
        [[ "$MODE" != switch-fails ]] || exit 69
        case "$MODE" in
            empty) exit 0 ;;
            missing-env) printf 'export UNRELATED=value\n' ;;
            missing-dir) printf "export CODEX_HOME='%s/missing'\n" "$CASE" ;;
            relative) printf "export CODEX_HOME='relative'\n" ;;
            claude*) printf 'unsafe Claude switch called\n' >&2; exit 1 ;;
            *) printf "export CODEX_HOME='%s'\n" "$TEST_HOME" ;;
        esac ;;
    'accounts list')
        printf '{"accounts":[{"accountKey":"claude-main","provider":"claude","isActive":%s}]}\n' "$([[ "$LIVE_CLAUDE" == yes ]] && printf true || printf false)"
        ;;
    'guard --help')
        [[ "$GUARD_ACCOUNT" != broken ]] || exit 69
        [[ "$GUARD_ACCOUNT" != yes ]] || printf '  --account <key>\n'
        ;;
    guard*) exit "$GUARD_CODE" ;;
    *) exit 64 ;;
esac
FAKE
    cat > "$CASE/bin/codex" <<'FAKE'
#!/bin/bash
printf '%s|%s|%s|%s|%s\n' "${CODEX_HOME-}" "${AGENTBAR_STEP_ACCOUNT-}" "${AGENTBAR_STEP_AGENT-}" "${CLAUDE_CONFIG_DIR-}" "$*" >> "$CASE/child.calls"
if [[ "$MODE" == heartbeat || "$MODE" == signal ]]; then
    printf '%s\n' "$$" > "$CASE/child.pid"
    sleep 2
fi
if [[ "$MODE" == handoff-once && $(wc -l < "$CASE/child.calls") == 1 ]]; then exit 76; fi
exit "$CHILD_CODE"
FAKE
    cp "$CASE/bin/codex" "$CASE/bin/claude"
    chmod +x "$CASE/bin/agentbar" "$CASE/bin/codex" "$CASE/bin/claude"
}

step() {
    local shell=${STEP_SHELL:-/bin/bash}
    "$shell" -c '. "$1/ab.sh"; shift; ab_step --agent bot-test --role executor --task "task with spaces" -- "$@"' step "$ROOT" "$@" > "$CASE/stdout" 2> "$CASE/stderr"
    ACTUAL=$?
}
no_child() { absent "$CASE/child.calls"; }

stay_uses_emitted_home() {
    step codex exec 'a prompt with spaces'
    status_is 0 && contains "$CASE/child.calls" "$TEST_HOME|codex-main|bot-test||exec a prompt with spaces" &&
        contains "$CASE/agentbar.calls" 'agents register --id bot-test' &&
        contains "$CASE/agentbar.calls" 'accounts recommend --agent bot-test --role executor --json' &&
        contains "$CASE/agentbar.calls" 'guard --account codex-main --min-remaining 15'
}
existing_agent_is_not_registered_again() {
    touch "$CASE/registered"
    step codex exec prompt
    status_is 0 && ! grep -q 'agents register' "$CASE/agentbar.calls"
}
empty_switch_refuses_inherited_home() {
    export MODE=empty CODEX_HOME="$TEST_HOME"
    step codex exec prompt
    status_is 78 && no_child && contains "$CASE/stderr" CODEX_HOME
}
missing_env_refuses_inherited_home() {
    export MODE=missing-env CODEX_HOME="$TEST_HOME"
    step codex exec prompt
    status_is 78 && no_child
}
missing_directory_refuses() { export MODE=missing-dir; step codex exec prompt; status_is 78 && no_child; }
relative_home_refuses() { export MODE=relative; step codex exec prompt; status_is 78 && no_child; }
wait_reports_account_and_reset() {
    export MODE=wait
    step codex exec prompt
    status_is 77 && no_child && contains "$CASE/stderr" codex-main && contains "$CASE/stderr" '2026-10-28T10:00:00Z'
}
no_account_waits() { export MODE=no-account; step codex exec prompt; status_is 77 && no_child; }
malformed_recommendation_refuses() { export MODE=malformed; step codex exec prompt; status_is 78 && no_child; }
guard_low_waits() { export GUARD_CODE=1; step codex exec prompt; status_is 77 && no_child; }
guard_unknown_waits() { export GUARD_CODE=69; step codex exec prompt; status_is 77 && no_child; }
old_guard_uses_recommendation() {
    export GUARD_ACCOUNT=no
    step codex exec prompt
    status_is 0 && ! grep -q 'guard --account' "$CASE/agentbar.calls" && contains "$CASE/stderr" 'guard --account'
}
broken_guard_help_refuses() { export GUARD_ACCOUNT=broken; step codex exec prompt; status_is 78 && no_child; }
switch_failure_refuses() { export MODE=switch-fails; step codex exec prompt; status_is 78 && no_child; }
child_code_is_preserved() { export CHILD_CODE=42; step codex exec prompt; status_is 42; }
floor_handoff_recommends_again() {
    export MODE=handoff-once
    step codex exec prompt
    status_is 0 && count_is "$CASE/child.calls" 2 && contains "$CASE/child.calls" '|codex-next|bot-test|'
}
floor_handoff_caps_at_three() {
    export MODE=handoff-always CHILD_CODE=76
    step codex exec prompt
    status_is 76 && count_is "$CASE/child.calls" 4 && contains "$CASE/stderr" '3 handoffs'
}
heartbeat_stops_after_child() {
    export MODE=heartbeat CHILD_CODE=42
    step codex exec prompt
    status_is 42 || return
    [[ $(wc -l < "$CASE/heartbeat.parents") -ge 3 ]] || return 1
    while read -r pid; do
        # The initial synchronous heartbeat's parent may be the launch shell.
        kill -0 "$pid" 2>/dev/null && return 1
    done < "$CASE/heartbeat.parents"
}
claude_other_login_refuses_without_switch() {
    export MODE=claude LIVE_CLAUDE=no
    step claude -p prompt
    status_is 78 && no_child && contains "$CASE/stderr" 'live Claude account' &&
        ! grep -q 'accounts switch' "$CASE/agentbar.calls"
}
claude_live_runs_without_switch() {
    export MODE=claude
    step claude -p prompt
    status_is 0 && contains "$CASE/child.calls" '|claude-main|bot-test|' &&
        ! grep -q 'accounts switch' "$CASE/agentbar.calls"
}
claude_inherited_config_refuses() {
    export MODE=claude CLAUDE_CONFIG_DIR="$CASE/other home"
    step claude -p prompt
    status_is 78 && no_child
}
provider_mismatch_refuses() { export MODE=claude; step codex exec prompt; status_is 78 && no_child; }
zsh_sourcing_works() { STEP_SHELL=/bin/zsh; stay_uses_emitted_home; }
sourcing_preserves_callers_environment_and_traps() {
    export CODEX_HOME="$CASE/other home"
    /bin/bash -eu -c '
        . "$1/ab.sh"
        trap ": caller" EXIT
        before=$(trap -p EXIT)
        ab_step --agent bot-test --role executor --task test -- codex exec prompt
        [[ "$CODEX_HOME" == "$CASE/other home" && "$(trap -p EXIT)" == "$before" ]]
    ' step "$ROOT" > "$CASE/stdout" 2> "$CASE/stderr"
    ACTUAL=$?
    status_is 0
}
shim_refuses_without_marker() {
    codex exec prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 78 && no_child && contains "$CASE/stderr" ab_step
}
claude_shim_refuses_without_marker() {
    claude -p prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 78 && no_child && contains "$CASE/stderr" ab_step
}
shim_requires_existing_home() {
    export AGENTBAR_STEP_ACCOUNT=codex-main AGENTBAR_STEP_AGENT=bot-test CODEX_HOME="$CASE/missing"
    codex exec prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 78 && no_child
}
shim_finds_next_real_binary() {
    export AGENTBAR_STEP_ACCOUNT=codex-main AGENTBAR_STEP_AGENT=bot-test CODEX_HOME="$TEST_HOME"
    export PATH="$CASE/bin:$ROOT/shims:$ROOT/shims:/usr/bin:/bin"
    "$ROOT/shims/codex" exec 'two words' > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 0 && count_is "$CASE/child.calls" 1 && contains "$CASE/child.calls" 'exec two words'
}
claude_shim_passes_with_marker() {
    export AGENTBAR_STEP_ACCOUNT=claude-main AGENTBAR_STEP_AGENT=bot-test
    "$ROOT/shims/claude" -p prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 0 && count_is "$CASE/child.calls" 1
}
shim_missing_binary_refuses() {
    export AGENTBAR_STEP_ACCOUNT=codex-main AGENTBAR_STEP_AGENT=bot-test CODEX_HOME="$TEST_HOME"
    PATH="$ROOT/shims:/usr/bin:/bin" "$ROOT/shims/codex" exec prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 78 && no_child
}
checker_flags_bare_launches() {
    mkdir "$CASE/fixtures"
    cat > "$CASE/fixtures/bare.sh" <<'FIXTURE'
#!/bin/sh
codex exec 'prompt'
claude -p 'prompt'
codex 'prompt'
opencode run 'prompt'
ab_step --agent bot --role executor --task t -- true; codex exec 'unsafe'
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/fixtures" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 1 && count_is "$CASE/stdout" 5 && contains "$CASE/stdout" 'bare.sh:2:'
}
checker_accepts_wrapped_launches() {
    mkdir "$CASE/fixtures"
    cat > "$CASE/fixtures/safe.sh" <<'FIXTURE'
#!/bin/sh
# codex exec 'example'
ab_step --agent bot --role executor --task t -- codex exec 'prompt'
ab_step --agent bot --role planner --task t -- \
    claude -p 'prompt'
codex --version
printf '%s\n' 'codex exec documentation'
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/fixtures" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 0 && absent "$CASE/stdout"
}

run() {
    TESTS=$((TESTS + 1))
    if (setup; "$1"); then printf 'PASS %s\n' "$1"; else
        printf 'FAIL %s\n' "$1"
        FAILURES=$((FAILURES + 1))
    fi
}
for test in stay_uses_emitted_home existing_agent_is_not_registered_again \
    empty_switch_refuses_inherited_home missing_env_refuses_inherited_home missing_directory_refuses relative_home_refuses \
    wait_reports_account_and_reset no_account_waits malformed_recommendation_refuses guard_low_waits guard_unknown_waits \
    old_guard_uses_recommendation broken_guard_help_refuses switch_failure_refuses child_code_is_preserved \
    floor_handoff_recommends_again floor_handoff_caps_at_three heartbeat_stops_after_child \
    claude_other_login_refuses_without_switch claude_live_runs_without_switch claude_inherited_config_refuses \
    provider_mismatch_refuses zsh_sourcing_works sourcing_preserves_callers_environment_and_traps \
    shim_refuses_without_marker claude_shim_refuses_without_marker shim_requires_existing_home \
    shim_finds_next_real_binary claude_shim_passes_with_marker shim_missing_binary_refuses \
    checker_flags_bare_launches checker_accepts_wrapped_launches; do
    run "$test"
done
printf '%s tests, %s failures\n' "$TESTS" "$FAILURES"
[[ "$FAILURES" == 0 ]]

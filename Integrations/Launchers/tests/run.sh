#!/bin/bash
# Behavioural tests: every provider and Agent Bar call goes to a temporary fake.
set -u
# Keep synthetic account permissions stable under the caller's umask.
umask 022
unset BASH_ENV ENV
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
    mkdir -p "$CASE/bin" "$CASE/home with space" "$CASE/other home" "$CASE/zsh"
    export ZDOTDIR="$CASE/zsh"
    export HOME="$CASE/synthetic-home"
    mkdir -p "$HOME"
    export AB_OPENCODE_HOMES="$CASE/opencode homes" TEST_ACCOUNT=opencodego OPENCODE_REMAINING=5
    unset OPENCODE_API_KEY ZEN_API_KEY OPENCODE_DB XDG_DATA_HOME
    export CASE TEST_HOME="$CASE/home with space"
    export PATH="$ROOT/shims:$CASE/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    export INITIAL_HEARTBEAT_CODE=auto REGISTERED_ORIGIN=other-owner AGENTS_LIST_MODE=valid
    export MODE=stay CHILD_CODE=0 GUARD_CODE=0 GUARD_ACCOUNT=yes LIVE_CLAUDE=yes
    export AB_HEARTBEAT_SECONDS=1 TEST_FLOOR=15 TEST_PROVIDER=codex TEST_TASK="task with spaces"
    unset CODEX_HOME CLAUDE_CONFIG_DIR AGENTBAR_STEP_ACCOUNT AGENTBAR_STEP_AGENT AGENTBAR_STEP_PROVIDER
    cat > "$CASE/bin/agentbar" <<'FAKE'
#!/bin/bash
if [[ "${TEST_SIMULATED_SWITCH-no}" == yes ]]; then
    printf '%s\n' "$*" >> "$CASE/global-switch.calls"
else
    printf '%s\n' "$*" >> "$CASE/agentbar.calls"
fi
case "$1 $2" in
    'agents heartbeat')
        if [[ "$INITIAL_HEARTBEAT_CODE" != auto ]]; then exit "$INITIAL_HEARTBEAT_CODE"; fi
        if [[ ! -f "$CASE/registered" ]]; then exit 1; fi
        printf '%s\n' "$PPID" >> "$CASE/heartbeat.parents"
        if [[ "$MODE" == heartbeat-flaky && ! -f "$CASE/heartbeat.failed" ]]; then
            touch "$CASE/heartbeat.failed"
            exit 69
        fi
        exit 0 ;;
    'agents register') touch "$CASE/registered"; exit 0 ;;
    'agents list')
        [[ "$AGENTS_LIST_MODE" != broken ]] || exit 69
        [[ "$AGENTS_LIST_MODE" != malformed ]] || { printf 'invalid json\n'; exit 0; }
        printf '{"schemaVersion":1,"machine":"test-mac","agents":[{"id":"other-agent","origin":"launcher"},{"id":"bot-test","origin":"%s","stale":false}]}\n' "$REGISTERED_ORIGIN"
        ;;
    'agents unregister')
        # Observed cleanup order: neither child nor background heartbeat may survive release.
        if [[ -f "$CASE/signal.ready" ]]; then
            if kill -0 "$(cat "$CASE/child.pid")" 2>/dev/null ||
                kill -0 "$(tail -1 "$CASE/heartbeat.parents")" 2>/dev/null; then
                touch "$CASE/released-too-soon"
            fi
        fi
        unlink "$CASE/registered"
        printf '{"registered":true}\n'
        ;;
    'accounts recommend')
        if [[ "$MODE" == opencode-concurrent ]]; then
            touch "$CASE/recommend.$TEST_ACCOUNT"
            ready=no
            for ((attempt = 0; attempt < 100; attempt++)); do
                if [[ -f "$CASE/recommend.opencodego" && -f "$CASE/recommend.opencodego-2" ]]; then ready=yes; break; fi
                sleep 0.05
            done
            [[ "$ready" == yes ]] || exit 69
        fi
        provider=codex
        key=codex-main
        action=stay
        [[ "$MODE" != claude* ]] || { provider=claude; key=claude-main; }
        reset=null
        [[ "$MODE" != wait* && "$MODE" != guard-reset ]] || reset='"2026-10-28T10:00:00Z"'
        [[ "$MODE" != wait* ]] || action=wait
        [[ "$MODE" != opencode* ]] || { provider=opencodego; key=$TEST_ACCOUNT; reset='"2026-11-03T10:00:00Z"'; }
        [[ "$MODE" != malformed ]] || { printf 'invalid json\n'; exit 0; }
        if [[ "$MODE" == handoff* && -s "$CASE/child.calls" ]]; then key=codex-next; fi
        provider="\"$provider\""; key="\"$key\""
        [[ "$MODE" != no-account && "$MODE" != wait-no-account ]] || { key=null; provider=null; }
        # RecommendationDocument / Recommendation wire shape, including nullable fields.
        printf '{"schemaVersion":1,"machine":"test-mac","role":"executor","roleDefaulted":false,"recommendedNext":{"action":"%s","provider":%s,"accountKey":%s,"preferenceRank":null,"urgency":"none","reason":"current-preferred","detail":"Synthetic recommendation","waitUntil":%s,"handoffRequired":false},"fallbackChain":[],"warnings":[]}\n' "$action" "$provider" "$key" "$reset"
        ;;
    'accounts switch')
        if [[ "${TEST_SIMULATED_SWITCH-no}" == yes ]]; then
            printf '{"opencode-go":{"key":"GLOBAL_AFTER_SENTINEL"}}\n' > "$HOME/.local/share/opencode/auth.json"
            printf '%s\n' opencodego-2 > "$CASE/global-active"
            exit 0
        fi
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
        if [[ "$MODE" == opencode-global-race ]]; then
            printf '{"accounts":[{"accountKey":"%s","isActive":true}]}\n' "$(/bin/cat "$CASE/global-active")"
            exit 0
        fi
        prefix=
        [[ "$MODE" != claude-null-key ]] || prefix='{"accountKey":null,"accountId":"unmapped","provider":"claude","label":"Unmapped","isActive":false,"credentialState":"ok","canSwitchTo":false,"status":null,"expiresAt":null,"note":null},'
        [[ "$MODE" != claude-missing-key ]] || prefix='{"isActive":false},'
        printf '{"schemaVersion":1,"machine":"test-mac","accounts":[%s{"accountKey":"claude-main","accountId":"main","provider":"claude","label":"Main","isActive":%s,"credentialState":"ok","canSwitchTo":true,"status":null,"expiresAt":null,"note":null}]}\n' "$prefix" "$([[ "$LIVE_CLAUDE" == yes ]] && printf true || printf false)"
        ;;
    'guard --help')
        [[ "$GUARD_ACCOUNT" != broken ]] || exit 69
        [[ "$GUARD_ACCOUNT" != yes ]] || printf '  --account <key>\n'
        ;;
    guard*)
        # PR #34 requires an explicit provider, accepts zero, and independently blocks exhaustion.
        [[ "$*" == *"--provider "* ]] || exit 64
        if [[ "$MODE" == opencode* ]]; then
            [[ "$*" == *"--min-remaining 0"* ]] || exit 1
            [[ "$OPENCODE_REMAINING" != 0 ]] || exit 1
        fi
        if [[ "$MODE" == opencode-global-race ]]; then
            # Another actor switches the global login after selection and before exec.
            TEST_SIMULATED_SWITCH=yes "$0" accounts switch --provider opencodego --target opencodego-2 || exit 69
            "$0" accounts list --provider opencodego --json > "$CASE/active-after.json"
        fi
        exit "$GUARD_CODE" ;;
    *) exit 64 ;;
esac
FAKE
    cat > "$CASE/bin/codex" <<'FAKE'
#!/bin/bash
printf '%s|%s|%s|%s|%s\n' "${CODEX_HOME-}" "${AGENTBAR_STEP_ACCOUNT-}" "${AGENTBAR_STEP_AGENT-}" "${CLAUDE_CONFIG_DIR-}" "$*" >> "$CASE/child.calls"
printf '%s\0' "$@" > "$CASE/child.argv"
if [[ "$MODE" == stdin ]]; then cat > "$CASE/child.stdin"; fi
if [[ "$MODE" == heartbeat* || "$MODE" == signal* ]]; then
    printf '%s\n' "$$" > "$CASE/child.pid"
    printf '%s\n' "$PPID" > "$CASE/step.pid"
    ready=no
    for ((attempt = 0; attempt < 100; attempt++)); do
        if [[ -f "$CASE/heartbeat.parents" && $(wc -l < "$CASE/heartbeat.parents") -ge 3 ]]; then
            ready=yes; break
        fi
        sleep 0.1
    done
    [[ "$ready" == yes ]] || exit 90
    if [[ "$MODE" == signal* ]]; then
        sleep 30 &
        sleeper=$!
        trap 'kill "$sleeper" 2>/dev/null; wait "$sleeper" 2>/dev/null; exit 143' TERM
        touch "$CASE/signal.ready"
        wait "$sleeper"
    fi
fi
if [[ "$MODE" == handoff-once && $(wc -l < "$CASE/child.calls") -eq 1 ]]; then exit 76; fi
exit "$CHILD_CODE"
FAKE
    cp "$CASE/bin/codex" "$CASE/bin/claude"
    cat > "$CASE/bin/opencode" <<'FAKE'
#!/bin/bash
printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "${XDG_DATA_HOME-}" "${AGENTBAR_STEP_ACCOUNT-}" "${AGENTBAR_STEP_AGENT-}" "${AGENTBAR_STEP_PROVIDER-}" "${OPENCODE_API_KEY-unset}" "${ZEN_API_KEY-unset}" "${OPENCODE_DB-unset}" "${CODEX_HOME-unset}" "${CLAUDE_CONFIG_DIR-unset}" "$*" "${OPENCODE_API_KEY+set}" >> "$CASE/opencode.calls"
exit "$CHILD_CODE"
FAKE
    chmod +x "$CASE/bin/opencode"
    chmod +x "$CASE/bin/agentbar" "$CASE/bin/codex" "$CASE/bin/claude"
}

step() {
    local shell=${STEP_SHELL:-/bin/bash}
    "$shell" -c '. "$1/ab.sh"; shift; if [ "$TEST_PROVIDER" = infer ]; then
        ab_step --agent bot-test --role "${TEST_ROLE:-executor}" --task "$TEST_TASK" --min-remaining "$TEST_FLOOR" -- "$@"
    else
        ab_step --agent bot-test --provider "$TEST_PROVIDER" --role "${TEST_ROLE:-executor}" --task "$TEST_TASK" --min-remaining "$TEST_FLOOR" -- "$@"
    fi' step "$ROOT" "$@" > "$CASE/stdout" 2> "$CASE/stderr"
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
    status_is 0 && ! grep -q 'agents register' "$CASE/agentbar.calls" &&
        ! grep -q 'agents unregister' "$CASE/agentbar.calls" && [[ -f "$CASE/registered" ]]
}
registration_released() {
    [[ $(grep -c '^agents unregister --agent bot-test$' "$CASE/agentbar.calls") == 1 ]] &&
        [[ ! -f "$CASE/registered" ]] && absent "$CASE/stdout" || fail 'Registration not released exactly once'
}
registered_once() {
    [[ $(grep -c '^agents register ' "$CASE/agentbar.calls") == 1 ]] &&
        contains "$CASE/agentbar.calls" '--origin launcher' &&
        grep -Eq -- '--pid [0-9]+$' "$CASE/agentbar.calls" || fail 'Expected one launcher registration with PID'
}
self_registered_releases_after_success() {
    step codex exec prompt
    status_is 0 && registered_once && registration_released
}
self_registered_releases_after_child_error() {
    export CHILD_CODE=42
    step codex exec prompt
    status_is 42 && registered_once && registration_released
}
self_registered_releases_after_handoff_cap() {
    export CHILD_CODE=76 MODE=handoff-always
    step codex exec prompt
    status_is 76 && count_is "$CASE/child.calls" 4 && registered_once && registration_released
}
self_registered_releases_after_wait() {
    export MODE=wait
    step codex exec prompt
    status_is 77 && no_child && registered_once && registration_released
}
self_registered_releases_after_refusal() {
    export MODE=switch-fails
    step codex exec prompt
    status_is 78 && no_child && registered_once && registration_released
}
launcher_leftover_is_adopted_and_released() {
    touch "$CASE/registered"
    export REGISTERED_ORIGIN=launcher
    step codex exec prompt
    status_is 0 && ! grep -q '^agents register ' "$CASE/agentbar.calls" &&
        contains "$CASE/agentbar.calls" 'agents list --include-stale --json' && registration_released
}
unverifiable_existing_agent_is_not_adopted() {
    touch "$CASE/registered"
    for list_mode in broken malformed; do
        export AGENTS_LIST_MODE=$list_mode
        step codex exec prompt
        status_is 0 && ! grep -q '^agents register\|^agents unregister' "$CASE/agentbar.calls" &&
            [[ -f "$CASE/registered" ]] || return 1
    done
}
heartbeat_unavailable_refuses_duplicate_registration() {
    for code in 75 69 64; do
        export INITIAL_HEARTBEAT_CODE=$code
        step codex exec prompt
        status_is 78 && no_child &&
            contains "$CASE/stderr" "ab_step: agent registry unavailable (heartbeat exit $code); not registering a duplicate" &&
            ! grep -q '^agents register\|^agents unregister' "$CASE/agentbar.calls" || return 1
    done
}
sh_releases_registration() { STEP_SHELL=/bin/sh; self_registered_releases_after_success; }
zsh_releases_registration() { STEP_SHELL=/bin/zsh; self_registered_releases_after_success; }

empty_switch_refuses_inherited_home() {
    export MODE=empty CODEX_HOME="$TEST_HOME"
    step codex exec prompt
    status_is 78 && no_child && contains "$CASE/stderr" CODEX_HOME &&
        contains "$CASE/stderr" 'needs agentbar with PR #34' && registration_released
}
missing_env_refuses_inherited_home() {
    export MODE=missing-env CODEX_HOME="$TEST_HOME"
    step codex exec prompt
    status_is 78 && no_child && contains "$CASE/stderr" 'needs agentbar with PR #34' && registration_released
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
guard_low_waits() {
    export GUARD_CODE=1
    step codex exec prompt
    status_is 77 && no_child && contains "$CASE/stderr" 'codex-main resets at unknown (no reset reported)'
}
guard_unknown_waits() { export GUARD_CODE=69; step codex exec prompt; status_is 77 && no_child; }
old_guard_refuses_before_registration() {
    export GUARD_ACCOUNT=no
    step codex exec prompt
    status_is 78 && no_child && count_is "$CASE/agentbar.calls" 1 &&
        contains "$CASE/agentbar.calls" 'guard --help' && [[ ! -f "$CASE/registered" ]] &&
        contains "$CASE/stderr" "ab_step: installed agentbar lacks 'guard --account'; needs agentbar with PR #34 (switch always exports CODEX_HOME, guard --account); install pending."
}
broken_guard_help_refuses() {
    export GUARD_ACCOUNT=broken
    step codex exec prompt
    status_is 78 && no_child && count_is "$CASE/agentbar.calls" 1 && [[ ! -f "$CASE/registered" ]]
}
guard_capability_is_probed_first() {
    step codex exec prompt
    status_is 0 && [[ $(head -1 "$CASE/agentbar.calls") == 'guard --help' ]]
}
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
        kill -0 "$pid" 2>/dev/null && { ps -p "$pid" -o pid=,ppid=,stat=,comm= >&2; fail "Heartbeat parent still alive: $pid"; return 1; }
    done < "$CASE/heartbeat.parents"
    return 0
}
claude_other_login_refuses_without_switch() {
    export MODE=claude TEST_PROVIDER=claude LIVE_CLAUDE=no
    step claude -p prompt
    status_is 78 && no_child && contains "$CASE/stderr" 'live Claude account' &&
        ! grep -q 'accounts switch' "$CASE/agentbar.calls"
}
claude_live_runs_without_switch() {
    export MODE=claude TEST_PROVIDER=claude
    step claude -p prompt
    status_is 0 && contains "$CASE/child.calls" '|claude-main|bot-test|' &&
        ! grep -q 'accounts switch' "$CASE/agentbar.calls"
}
claude_inherited_config_refuses() {
    export MODE=claude TEST_PROVIDER=claude CLAUDE_CONFIG_DIR="$CASE/other home"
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
        ab_step --agent bot-test --provider codex --role executor --task test -- codex exec prompt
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
    mkdir "$CASE/before"
    printf '#!/bin/sh\nexit 94\n' > "$CASE/before/codex"
    chmod +x "$CASE/before/codex"
    export PATH="$CASE/before:$ROOT/shims:$ROOT/shims:$CASE/bin:/usr/bin:/bin"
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
ab_step --agent bot --role executor --task "$(printf info)" -- codex exec prompt
codex --version
printf '%s\n' 'codex exec documentation'
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/fixtures" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 0 && absent "$CASE/stdout"
}

argv_and_stdin_reach_child() {
    export MODE=stdin
    printf 'input for the child\n' > "$CASE/input"
    printf '%s\0' exec 'prompt with spaces' '' 'a;b' > "$CASE/expected.argv"
    step codex exec 'prompt with spaces' '' 'a;b' < "$CASE/input"
    status_is 0 && cmp -s "$CASE/input" "$CASE/child.stdin" && cmp -s "$CASE/expected.argv" "$CASE/child.argv"
}
heartbeat_retries_after_transient_failure() {
    export MODE=heartbeat-flaky
    step codex exec prompt
    status_is 0 && [[ -f "$CASE/heartbeat.failed" ]]
}
heartbeat_stops_on_term() {
    export MODE=signal
    (step codex exec prompt; printf '%s\n' "$ACTUAL" > "$CASE/actual") &
    runner=$!
    ready=no
    for ((attempt = 0; attempt < 200; attempt++)); do
        if [[ -f "$CASE/signal.ready" ]]; then ready=yes; break; fi
        sleep 0.1
    done
    if [[ "$ready" != yes ]]; then
        wait "$runner"
        fail 'Signal fixture did not become ready'; return 1
    fi
    kill -TERM "$(cat "$CASE/step.pid")"
    wait "$runner"
    ACTUAL=$(cat "$CASE/actual")
    status_is 143 || return
    while read -r pid; do kill -0 "$pid" 2>/dev/null && { ps -p "$pid" -o pid=,ppid=,stat=,comm= >&2; fail "Heartbeat parent still alive: $pid"; return 1; }; done < "$CASE/heartbeat.parents"
    ! kill -0 "$(cat "$CASE/child.pid")" 2>/dev/null || { fail "Child still alive after TERM"; return 1; }
    registration_released && [[ ! -e "$CASE/released-too-soon" ]]
}
switching_pins_recommended_account() {
    step codex exec prompt
    status_is 0 && contains "$CASE/agentbar.calls" 'accounts switch --agent bot-test --target codex-main' &&
        contains "$CASE/agentbar.calls" '--scope agent --apply --format sh'
}

raised_floor_is_checked() {
    export TEST_FLOOR=25
    step codex exec prompt
    status_is 0 && contains "$CASE/agentbar.calls" 'guard --account codex-main --min-remaining 25'
}
oversize_floor_refuses() {
    export TEST_FLOOR=9999999999999999999999999999999
    step codex exec prompt
    status_is 78 && no_child
}
zero_heartbeat_interval_refuses() {
    export AB_HEARTBEAT_SECONDS=00
    step codex exec prompt
    status_is 78 && no_child
}
sh_sourcing_works() { STEP_SHELL=/bin/sh; stay_uses_emitted_home; }
zsh_heartbeat_stops_after_child() { STEP_SHELL=/bin/zsh; heartbeat_stops_after_child; }

checker_flags_command_substitutions() {
    mkdir "$CASE/fixtures"
    cat > "$CASE/fixtures/substitutions.sh" <<'FIXTURE'
#!/bin/sh
result="$(codex exec "$prompt")"
result=`claude -p 'prompt'`
ab_step --agent bot --role executor --task "$(codex exec 'unsafe')" -- codex exec prompt
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/fixtures" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 1 && count_is "$CASE/stdout" 3
}
checker_ignores_literal_substitutions() {
    mkdir "$CASE/fixtures"
    cat > "$CASE/fixtures/literals.sh" <<'FIXTURE'
#!/bin/sh
printf '%s\n' '$(codex exec example)'
printf '%s\n' "\$(codex exec example)"
printf '%s\n' '`claude -p example`'
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/fixtures" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 0 && absent "$CASE/stdout"
}


wait_with_null_account_reports_reset() {
    export MODE=wait-no-account
    step codex exec prompt
    status_is 77 && no_child && contains "$CASE/stderr" 'no eligible account; next reset at 2026-10-28T10:00:00Z'
}
no_account_with_null_reset_reports_unknown() {
    export MODE=no-account
    step codex exec prompt
    status_is 77 && no_child && contains "$CASE/stderr" 'no eligible account; next reset at unknown (no reset reported)'
}
claude_list_skips_null_key() {
    export MODE=claude-null-key TEST_PROVIDER=claude
    step claude -p prompt
    status_is 0 && count_is "$CASE/child.calls" 1
}
claude_list_skips_missing_key() {
    export MODE=claude-missing-key TEST_PROVIDER=claude
    step claude -p prompt
    status_is 0 && count_is "$CASE/child.calls" 1
}
claude_clears_inherited_codex_home() {
    export MODE=claude TEST_PROVIDER=claude CODEX_HOME="$TEST_HOME"
    step claude -p prompt
    status_is 0 && contains "$CASE/child.calls" '|claude-main|bot-test||-p prompt' &&
        ! grep -Fq "$TEST_HOME" "$CASE/child.calls"
}
wrapped_provider_mismatch_refuses_without_shims() {
    export MODE=claude
    export PATH="$CASE/bin:/usr/bin:/bin"
    step env codex exec prompt
    status_is 78 && no_child && contains "$CASE/stderr" 'provider'
}
claude_wrapper_cannot_run_codex() {
    export MODE=claude TEST_PROVIDER=claude CODEX_HOME="$TEST_HOME"
    step env codex exec prompt
    status_is 78 && no_child && contains "$CASE/stderr" ab_step
}
claude_fallback_rechecks_recommendation() {
    export MODE=claude
    step codex exec prompt
    status_is 78 && no_child || return
    export TEST_PROVIDER=claude
    step claude -p prompt
    status_is 0 && count_is "$CASE/child.calls" 1 &&
        [[ $(grep -c 'accounts recommend' "$CASE/agentbar.calls") == 2 ]]
}
missing_provider_refuses() {
    export TEST_PROVIDER=infer
    step python3 x.py
    status_is 78 && no_child && absent "$CASE/agentbar.calls" &&
        contains "$CASE/stderr" "ab_step: could not infer the provider from 'python3'; pass --provider codex|claude"
}
inferred_codex_runs() {
    export TEST_PROVIDER=infer
    step codex exec prompt
    status_is 0 && contains "$CASE/child.calls" "$TEST_HOME|codex-main|bot-test|"
}
inferred_claude_runs() {
    export TEST_PROVIDER=infer MODE=claude
    step claude -p prompt
    status_is 0 && contains "$CASE/child.calls" '|claude-main|bot-test|'
}
inferred_wrapped_codex_runs() {
    export TEST_PROVIDER=infer
    step env FOO=1 nice -n 5 codex exec prompt
    status_is 0 && contains "$CASE/child.calls" "$TEST_HOME|codex-main|bot-test|"
}
inferred_env_separator_assignments_runs() {
    export TEST_PROVIDER=infer
    step env -u IGNORED -- FOO=1 nice -n 5 codex exec prompt
    status_is 0 && contains "$CASE/child.calls" "$TEST_HOME|codex-main|bot-test|"
}
inferred_common_wrapper_options() {
    export TEST_PROVIDER=infer MODE=wait
    for wrapper in env nice nohup timeout gtimeout caffeinate stdbuf; do
        case "$wrapper" in
            env) step /usr/bin/env -u IGNORED -C "$CASE" FOO=1 codex exec prompt ;;
            nice) step nice --adjustment=5 codex exec prompt ;;
            nohup) step nohup -- codex exec prompt ;;
            timeout|gtimeout) step "$wrapper" -k 5 -s TERM -- 60 codex exec prompt ;;
            caffeinate) step caffeinate -di -t 60 -w 123 codex exec prompt ;;
            stdbuf) step stdbuf -oL -e 0 -- codex exec prompt ;;
        esac
        status_is 77 && no_child || return 1
    done
}
inferred_opencode_runs() {
    opencode_setup
    export TEST_PROVIDER=infer
    step env FOO=1 opencode run prompt
    opencode_ran
}
explicit_inferred_conflict_refuses() {
    export TEST_PROVIDER=claude MODE=claude
    step env FOO=1 nice -n 5 codex exec prompt
    status_is 78 && no_child && absent "$CASE/agentbar.calls" &&
        contains "$CASE/stderr" 'command does not match the declared provider'
}
explicit_provider_allows_custom_wrapper() {
    printf '#!/bin/sh\nexec codex "$@"\n' > "$CASE/bin/custom-wrapper"
    chmod +x "$CASE/bin/custom-wrapper"
    step custom-wrapper exec prompt
    status_is 0 && count_is "$CASE/child.calls" 1
}
sh_inferred_wrapper_runs() { STEP_SHELL=/bin/sh; inferred_wrapped_codex_runs; }
zsh_inferred_wrapper_runs() { STEP_SHELL=/bin/zsh; inferred_wrapped_codex_runs; }
empty_task_refuses() {
    export TEST_TASK=
    step codex exec prompt
    status_is 78 && no_child && absent "$CASE/agentbar.calls" && contains "$CASE/stderr" '--task'
}
guard_argument_errors_refuse() {
    for code in 64 2; do
        export GUARD_CODE=$code
        step codex exec prompt
        status_is 78 && no_child && contains "$CASE/stderr" 'guard rejected arguments' || return 1
    done
}
guard_wait_reports_reset() {
    export MODE=guard-reset GUARD_CODE=1
    step codex exec prompt
    status_is 77 && no_child && contains "$CASE/stderr" 'codex-main resets at 2026-10-28T10:00:00Z'
}
opencode_setup() {
    export MODE=opencode TEST_PROVIDER=opencodego
    provision_opencode opencodego
}
provision_opencode() {
    local home="$AB_OPENCODE_HOMES/$1"
    mkdir -p "$home/opencode"
    printf '{"opencode-go":{"type":"api","key":"AUTH_SENTINEL_NEVER_PRINT"}}\n' > "$home/opencode/auth.json"
    chmod 600 "$home/opencode/auth.json"
    printf '%s\n' "$1" > "$home/agentbar-account"
}
no_opencode_switch() { [[ -f "$CASE/agentbar.calls" ]] && ! grep -q '^accounts switch' "$CASE/agentbar.calls"; }
no_auth_output() { ! grep -q 'AUTH_SENTINEL_NEVER_PRINT' "$CASE/stdout" "$CASE/stderr"; }
opencode_ran() {
    status_is 0 && count_is "$CASE/opencode.calls" 1 &&
        contains "$CASE/opencode.calls" "$AB_OPENCODE_HOMES/$TEST_ACCOUNT|$TEST_ACCOUNT|bot-test|opencodego|unset|unset|unset|unset|unset|run prompt|" &&
        contains "$CASE/agentbar.calls" "guard --account $TEST_ACCOUNT --min-remaining 0 --provider opencodego" &&
        no_opencode_switch && no_auth_output
}
opencode_uses_private_home() {
    opencode_setup
    step opencode run prompt
    opencode_ran
}
opencode_alias_runs() {
    opencode_setup
    export TEST_PROVIDER=opencode
    step opencode run prompt
    opencode_ran
}
opencode_default_home_runs() {
    opencode_setup
    export AB_OPENCODE_HOMES="$HOME/.local/share/agentbar-launchers/opencode"
    provision_opencode opencodego
    unset AB_OPENCODE_HOMES
    step opencode run prompt
    AB_OPENCODE_HOMES="$HOME/.local/share/agentbar-launchers/opencode" opencode_ran
}
opencode_mismatch_names_recommended_provider() {
    opencode_setup
    export TEST_PROVIDER=codex
    step codex exec prompt
    status_is 78 && no_child && contains "$CASE/stderr" 'recommended provider opencodego' && no_opencode_switch
}
sh_opencode_runs() { STEP_SHELL=/bin/sh; opencode_uses_private_home; }
zsh_opencode_runs() { STEP_SHELL=/bin/zsh; opencode_uses_private_home; }
provider_query() {
    /bin/sh -c '. "$1/ab.sh"; ab_provider --agent bot-test --role executor' query "$ROOT" > "$CASE/stdout" 2> "$CASE/stderr"
    ACTUAL=$?
}
role_aliases_reach_recommendation_and_registration() {
    for role in plan build review verify experiment planner executor reviewer; do
        export TEST_ROLE=$role
        /bin/sh -c '. "$1/ab.sh"; ab_provider --agent bot-test --role "$2"' query "$ROOT" "$role" \
            > "$CASE/stdout" 2> "$CASE/stderr" || return 1
        step codex exec prompt
        status_is 0 && contains "$CASE/agentbar.calls" "--role $role" || return 1
    done
    unset TEST_ROLE
}
provider_query_is_read_only() {
    for mode in stay claude opencode; do
        export MODE=$mode
        : > "$CASE/agentbar.calls"
        provider_query
        status_is 0 && count_is "$CASE/agentbar.calls" 1 &&
            contains "$CASE/agentbar.calls" 'accounts recommend --agent bot-test --role executor --json' || return 1
        case "$mode" in stay) expected=codex ;; claude) expected=claude ;; *) expected=opencodego ;; esac
        [[ $(cat "$CASE/stdout") == "$expected" ]] || return 1
    done
}
provider_query_wait_reports_reset() {
    export MODE=wait
    provider_query
    status_is 77 && absent "$CASE/stdout" && count_is "$CASE/agentbar.calls" 1 &&
        contains "$CASE/stderr" 'codex-main resets at 2026-10-28T10:00:00Z'
}
provider_query_no_account_waits() {
    export MODE=no-account
    provider_query
    status_is 77 && absent "$CASE/stdout" && count_is "$CASE/agentbar.calls" 1
}
provider_query_invalid_json_refuses() {
    export MODE=malformed
    provider_query
    status_is 78 && absent "$CASE/stdout"
}
opencode_shim_refuses_without_marker() {
    opencode run prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 78 && absent "$CASE/opencode.calls" && contains "$CASE/stderr" ab_step
}
opencode_shim_passes_to_next_binary() {
    opencode_setup
    export AGENTBAR_STEP_ACCOUNT=opencodego AGENTBAR_STEP_AGENT=bot-test AGENTBAR_STEP_PROVIDER=opencodego
    export XDG_DATA_HOME="$AB_OPENCODE_HOMES/opencodego" PATH="$ROOT/shims:$ROOT/shims:$PATH"
    opencode run 'two words' > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 0 && count_is "$CASE/opencode.calls" 1 && contains "$CASE/opencode.calls" 'run two words'
}
opencode_shim_requires_provider_home_and_no_key() {
    opencode_setup
    export AGENTBAR_STEP_ACCOUNT=opencodego AGENTBAR_STEP_AGENT=bot-test XDG_DATA_HOME="$AB_OPENCODE_HOMES/opencodego"
    for fault in no-provider wrong-provider relative-home missing-home missing-auth key empty-key; do
        (
            export AGENTBAR_STEP_PROVIDER=opencodego
            case "$fault" in
                no-provider) unset AGENTBAR_STEP_PROVIDER ;;
                wrong-provider) export AGENTBAR_STEP_PROVIDER=codex ;;
                relative-home) export XDG_DATA_HOME=relative ;;
                missing-home) export XDG_DATA_HOME="$CASE/missing" ;;
                missing-auth) export XDG_DATA_HOME="$TEST_HOME" ;;
                key) export OPENCODE_API_KEY=synthetic-override ;;
                empty-key) export OPENCODE_API_KEY= ;;
            esac
            opencode run prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
            status_is 78 && absent "$CASE/opencode.calls" && contains "$CASE/stderr" ab_step
        ) || return 1
    done
}
opencode_provider_marker_blocks_other_shims() {
    opencode_setup
    export AGENTBAR_STEP_ACCOUNT=opencodego AGENTBAR_STEP_AGENT=bot-test AGENTBAR_STEP_PROVIDER=opencodego CODEX_HOME="$TEST_HOME"
    for binary in codex claude; do
        "$binary" prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
        status_is 78 && no_child || return 1
    done
}
opencode_concurrent_steps_keep_separate_homes() {
    opencode_setup
    provision_opencode opencodego-2
    export MODE=opencode-concurrent
    (TEST_ACCOUNT=opencodego step opencode run prompt; printf '%s\n' "$ACTUAL" > "$CASE/result.1") &
    first=$!
    (TEST_ACCOUNT=opencodego-2 step opencode run prompt; printf '%s\n' "$ACTUAL" > "$CASE/result.2") &
    second=$!
    wait "$first"; wait "$second"
    [[ $(cat "$CASE/result.1") == 0 && $(cat "$CASE/result.2") == 0 ]] &&
        count_is "$CASE/opencode.calls" 2 &&
        contains "$CASE/opencode.calls" "$AB_OPENCODE_HOMES/opencodego|opencodego|" &&
        contains "$CASE/opencode.calls" "$AB_OPENCODE_HOMES/opencodego-2|opencodego-2|" && no_opencode_switch
}
opencode_global_switch_cannot_redirect_child() {
    opencode_setup
    export MODE=opencode-global-race
    mkdir -p "$HOME/.local/share/opencode"
    printf '{"opencode-go":{"key":"GLOBAL_BEFORE_SENTINEL"}}\n' > "$HOME/.local/share/opencode/auth.json"
    printf '%s\n' opencodego > "$CASE/global-active"
    # Observe any attempt by the helper to inspect the global auth file.
    for tool in cat plutil stat; do
        printf '#!/bin/sh\nfor arg do\n  if [ "$arg" = "$HOME/.local/share/opencode/auth.json" ]; then\n    touch "$CASE/global-access"; exit 99\n  fi\ndone\nexec /usr/bin/%s "$@"\n' "$tool" > "$CASE/bin/$tool"
        # cat lives in /bin on macOS.
        if [[ "$tool" == cat ]]; then sed -i '' 's|/usr/bin/cat|/bin/cat|' "$CASE/bin/$tool"; fi
        chmod +x "$CASE/bin/$tool"
    done
    step opencode run prompt
    opencode_ran && contains "$CASE/active-after.json" 'opencodego-2' &&
        count_is "$CASE/global-switch.calls" 1 && [[ ! -e "$CASE/global-access" ]] &&
        grep -q GLOBAL_AFTER_SENTINEL "$HOME/.local/share/opencode/auth.json"
}
opencode_clears_inherited_overrides() {
    opencode_setup
    export OPENCODE_API_KEY=synthetic-override ZEN_API_KEY=synthetic-zen OPENCODE_DB="$CASE/wrong.db"
    export XDG_DATA_HOME="$CASE/other home" CODEX_HOME="$TEST_HOME" CLAUDE_CONFIG_DIR="$TEST_HOME"
    step opencode run prompt
    opencode_ran
}
opencode_refused() {
    status_is 78 && no_child && absent "$CASE/opencode.calls" && no_opencode_switch && no_auth_output
}
opencode_missing_home_explains_provisioning() {
    export MODE=opencode TEST_PROVIDER=opencodego
    step opencode run prompt
    opencode_refused && contains "$CASE/stderr" "XDG_DATA_HOME='$AB_OPENCODE_HOMES/opencodego' opencode auth login" &&
        contains "$CASE/stderr" 'OpenCode Go' && contains "$CASE/stderr" "printf '%s\\n' 'opencodego'" &&
        contains "$CASE/stderr" '/agentbar-account' && contains "$CASE/stderr" 'chmod 600'
}
opencode_missing_home_explains_directory_permissions() {
    opencode_missing_home_explains_provisioning &&
        contains "$CASE/stderr" "chmod 700 '$AB_OPENCODE_HOMES/opencodego' '$AB_OPENCODE_HOMES/opencodego/opencode'"
}
opencode_missing_auth_refuses() {
    opencode_setup
    unlink "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    step opencode run prompt
    opencode_refused
}
opencode_nonregular_auth_refuses() {
    opencode_setup
    unlink "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    mkdir "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    step opencode run prompt
    opencode_refused
}
opencode_insecure_auth_refuses() {
    opencode_setup
    for mode in 640 604 644; do
        chmod "$mode" "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
        step opencode run prompt
        opencode_refused || return 1
    done
}
# Synthetic global credentials model the login a linked private home must never use.
opencode_global_fixture() {
    mkdir -p "$HOME/.local/share/opencode"
    printf '{"opencode-go":{"key":"AUTH_SENTINEL_NEVER_PRINT"}}\n' > "$HOME/.local/share/opencode/auth.json"
    chmod 600 "$HOME/.local/share/opencode/auth.json"
    printf '%s\n' "$TEST_ACCOUNT" > "$HOME/.local/share/opencode/agentbar-account"
}
opencode_symlinked_auth_refuses() {
    opencode_setup
    opencode_global_fixture
    unlink "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    ln -s "$HOME/.local/share/opencode/auth.json" "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    # A symlink can itself have private mode bits on macOS; checking stat is insufficient.
    chmod -h 600 "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    step opencode run prompt
    opencode_refused
}
opencode_symlinked_data_dir_refuses() {
    opencode_setup
    opencode_global_fixture
    mv "$AB_OPENCODE_HOMES/opencodego/opencode" "$CASE/original-opencode"
    ln -s "$HOME/.local/share/opencode" "$AB_OPENCODE_HOMES/opencodego/opencode"
    step opencode run prompt
    opencode_refused
}
opencode_symlinked_marker_refuses() {
    opencode_setup
    opencode_global_fixture
    unlink "$AB_OPENCODE_HOMES/opencodego/agentbar-account"
    ln -s "$HOME/.local/share/opencode/agentbar-account" "$AB_OPENCODE_HOMES/opencodego/agentbar-account"
    step opencode run prompt
    opencode_refused
}
opencode_shim_symlinks_refuse() {
    opencode_setup
    opencode_global_fixture
    export AGENTBAR_STEP_ACCOUNT=opencodego AGENTBAR_STEP_AGENT=bot-test AGENTBAR_STEP_PROVIDER=opencodego
    export XDG_DATA_HOME="$AB_OPENCODE_HOMES/opencodego"
    for fault in auth data-dir; do
        if [[ "$fault" == auth ]]; then
            unlink "$XDG_DATA_HOME/opencode/auth.json"
            ln -s "$HOME/.local/share/opencode/auth.json" "$XDG_DATA_HOME/opencode/auth.json"
        else
            mv "$XDG_DATA_HOME/opencode" "$CASE/original-opencode"
            ln -s "$HOME/.local/share/opencode" "$XDG_DATA_HOME/opencode"
        fi
        opencode run prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
        status_is 78 && no_child && absent "$CASE/opencode.calls" && absent "$CASE/agentbar.calls" &&
            no_auth_output && contains "$CASE/stderr" ab_step || return 1
    done
}
opencode_writable_auth_refuses() {
    opencode_setup
    for mode in 620 602 622; do
        chmod "$mode" "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
        step opencode run prompt
        opencode_refused || return 1
    done
}
opencode_writable_marker_refuses() {
    opencode_setup
    for mode in 620 602 622 660 606 666; do
        chmod "$mode" "$AB_OPENCODE_HOMES/opencodego/agentbar-account"
        step opencode run prompt
        opencode_refused || return 1
    done
}
opencode_readable_marker_runs() {
    opencode_setup
    chmod 644 "$AB_OPENCODE_HOMES/opencodego/agentbar-account"
    step opencode run prompt
    opencode_ran
}
opencode_key_runs() {
    opencode_setup
    export TEST_ACCOUNT=$1
    provision_opencode "$TEST_ACCOUNT"
    step opencode run prompt
    opencode_ran
}
opencode_hyphenated_key_runs() { opencode_key_runs opencodego-2; }
opencode_max_length_key_runs() { opencode_key_runs a1234567890123456789012345678901; }
opencode_key_refuses() {
    opencode_setup
    export TEST_ACCOUNT=$1
    provision_opencode "$TEST_ACCOUNT"
    step opencode run prompt
    opencode_refused && ! grep -q '^guard --account' "$CASE/agentbar.calls"
}
opencode_uppercase_key_refuses() { opencode_key_refuses OpenCodeGo-2; }
opencode_dotted_key_refuses() { opencode_key_refuses opencodego.2; }
opencode_underscored_key_refuses() { opencode_key_refuses opencodego_2; }
opencode_leading_hyphen_key_refuses() { opencode_key_refuses -opencodego; }
opencode_overlong_key_refuses() { opencode_key_refuses a12345678901234567890123456789012; }
opencode_hardlinked_auth_refuses() {
    opencode_setup
    opencode_global_fixture
    unlink "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    ln "$HOME/.local/share/opencode/auth.json" "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    step opencode run prompt
    opencode_refused && contains "$CASE/stderr" 'link count'
}
opencode_writable_directory_refuses() {
    opencode_setup
    for mode in 720 730 760 770 702 703 706 707; do
        chmod "$mode" "$AB_OPENCODE_HOMES/opencodego$1"
        step opencode run prompt
        opencode_refused && contains "$CASE/stderr" 'group/world writable' || return 1
    done
}
opencode_writable_home_refuses() { opencode_writable_directory_refuses ''; }
opencode_writable_data_dir_refuses() { opencode_writable_directory_refuses /opencode; }
opencode_shim_hardlinked_auth_refuses() {
    opencode_setup
    opencode_global_fixture
    export AGENTBAR_STEP_ACCOUNT=opencodego AGENTBAR_STEP_AGENT=bot-test AGENTBAR_STEP_PROVIDER=opencodego
    export XDG_DATA_HOME="$AB_OPENCODE_HOMES/opencodego"
    unlink "$XDG_DATA_HOME/opencode/auth.json"
    ln "$HOME/.local/share/opencode/auth.json" "$XDG_DATA_HOME/opencode/auth.json"
    opencode run prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 78 && absent "$CASE/opencode.calls" && absent "$CASE/agentbar.calls" &&
        no_auth_output && contains "$CASE/stderr" ab_step
}
opencode_shim_writable_directory_refuses() {
    opencode_setup
    export AGENTBAR_STEP_ACCOUNT=opencodego AGENTBAR_STEP_AGENT=bot-test AGENTBAR_STEP_PROVIDER=opencodego
    export XDG_DATA_HOME="$AB_OPENCODE_HOMES/opencodego"
    for mode in 720 730 760 770 702 703 706 707; do
        chmod "$mode" "$XDG_DATA_HOME$1"
        opencode run prompt > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
        status_is 78 && absent "$CASE/opencode.calls" && absent "$CASE/agentbar.calls" &&
            no_auth_output && contains "$CASE/stderr" ab_step || return 1
    done
}
opencode_shim_writable_home_refuses() { opencode_shim_writable_directory_refuses ''; }
opencode_shim_writable_data_dir_refuses() { opencode_shim_writable_directory_refuses /opencode; }
opencode_unsafe_keys_refuse() {
    opencode_setup
    for key in .hidden .. one..two one/two 'one two'; do
        export TEST_ACCOUNT=$key
        provision_opencode "$TEST_ACCOUNT"
        step opencode run prompt
        opencode_refused || return 1
    done
}
opencode_empty_key_waits() {
    opencode_setup
    export TEST_ACCOUNT=
    step opencode run prompt
    status_is 77 && no_child && absent "$CASE/opencode.calls" && no_opencode_switch && no_auth_output
}
opencode_auth_without_go_entry_refuses() {
    opencode_setup
    printf '{"other":{"key":"AUTH_SENTINEL_NEVER_PRINT"}}\n' > "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    step opencode run prompt
    opencode_refused
}
opencode_invalid_auth_refuses_without_leaking() {
    opencode_setup
    printf 'AUTH_SENTINEL_NEVER_PRINT invalid json\n' > "$AB_OPENCODE_HOMES/opencodego/opencode/auth.json"
    step opencode run prompt
    opencode_refused
}
opencode_wrong_marker_refuses() {
    opencode_setup
    for marker in opencodego-2 'opencodego\n\n' ''; do
        printf '%b' "$marker" > "$AB_OPENCODE_HOMES/opencodego/agentbar-account"
        step opencode run prompt
        opencode_refused || return 1
    done
}
opencode_missing_marker_refuses() {
    opencode_setup
    unlink "$AB_OPENCODE_HOMES/opencodego/agentbar-account"
    step opencode run prompt
    opencode_refused
}
opencode_relative_home_refuses() {
    opencode_setup
    export AB_OPENCODE_HOMES=relative
    step opencode run prompt
    opencode_refused
}
opencode_exhausted_waits_with_reset() {
    opencode_setup
    export OPENCODE_REMAINING=0
    step opencode run prompt
    status_is 77 && absent "$CASE/opencode.calls" && no_opencode_switch && no_auth_output &&
        contains "$CASE/stderr" 'opencodego resets at 2026-11-03T10:00:00Z'
}
opencode_child_error_cleans_up_heartbeat() {
    opencode_setup
    export CHILD_CODE=42
    step opencode run prompt
    status_is 42 && registration_released && no_opencode_switch && no_auth_output
}
opencode_handoff_reuses_private_home() {
    opencode_setup
    export CHILD_CODE=76
    step opencode run prompt
    status_is 76 && count_is "$CASE/opencode.calls" 4 && no_opencode_switch && registration_released && no_auth_output
}
heartbeat_stops_on_kill() {
    export MODE=signal-kill
    (step codex exec prompt; printf '%s\n' "$ACTUAL" > "$CASE/actual") &
    runner=$!
    ready=no
    for ((attempt = 0; attempt < 200; attempt++)); do
        if [[ -f "$CASE/signal.ready" ]]; then ready=yes; break; fi
        sleep 0.1
    done
    if [[ "$ready" != yes ]]; then
        wait "$runner"
        fail 'SIGKILL fixture did not become ready'; return 1
    fi
    heartbeat=$(tail -1 "$CASE/heartbeat.parents")
    kill -KILL "$(cat "$CASE/step.pid")"
    wait "$runner"
    # SIGKILL cannot clean up the immediate child; terminate this fixture explicitly.
    kill -TERM "$(cat "$CASE/child.pid")" 2>/dev/null || true
    for ((attempt = 0; attempt < 25; attempt++)); do
        kill -0 "$heartbeat" 2>/dev/null || return 0
        sleep 0.1
    done
    kill -TERM "$heartbeat" 2>/dev/null || true
    fail 'Heartbeat survived SIGKILL of step for more than two intervals'
}
zsh_heartbeat_stops_on_kill() { STEP_SHELL=/bin/zsh; heartbeat_stops_on_kill; }
sh_heartbeat_stops_on_kill() { STEP_SHELL=/bin/sh; heartbeat_stops_on_kill; }
checker_flags_common_wrappers() {
    cat > "$CASE/wrapped.sh" <<'FIXTURE'
#!/bin/sh
timeout 900 codex exec "$p"
gtimeout 900 codex exec "$p"
nice -n 5 claude -p "$p"
caffeinate -i codex exec "$p"
xargs -I{} claude -p '{}'
stdbuf -oL opencode run "$p"
npx @openai/codex exec "$p"
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/wrapped.sh" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 1 && count_is "$CASE/stdout" 7
}
checker_accepts_non_session_subcommands() {
    cat > "$CASE/admin.sh" <<'FIXTURE'
#!/bin/sh
codex login
codex logout
codex mcp list
codex completion zsh
nice -n 5 codex login
if command -v codex >/dev/null 2>&1; then :; fi
codex --version > "$log"
codex --version >> "$log"
codex --version 2> "$log"
codex --version < "$input"
codex --version >& "$fd"
codex --version <& "$fd"
codex --version > codex
ab_step --agent bot --provider codex --role executor --task t -- timeout 900 codex exec prompt
printf '%s\n' 'codex exec documentation'
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/admin.sh" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 0 && absent "$CASE/stdout"
}
checker_flags_redirected_launches() {
    cat > "$CASE/redirected.sh" <<'FIXTURE'
#!/bin/sh
codex exec "$p" > "$log"
codex 2>&1 exec "$p"
codex > "$log" exec "$p"
codex < "$input" "$p"
> "$log" codex exec "$p"
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/redirected.sh" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 1 && count_is "$CASE/stdout" 5
}

checker_flags_quoted_angle_prompts() {
    cat > "$CASE/angle-prompts.sh" <<'FIXTURE'
#!/bin/sh
codex "<task>x</task>"
codex '<task>x</task>'
codex ">task"
codex exec "<task>x</task>"
codex "<task>$(printf x)</task>"
codex "$(printf x)<task>x</task>"
codex """<task>x</task>"
codex "2>task"
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/angle-prompts.sh" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 1 && count_is "$CASE/stdout" 8
}
checker_accepts_quoted_redirection_targets() {
    cat > "$CASE/quoted-redirections.sh" <<'FIXTURE'
#!/bin/sh
codex --version > "<log>"
codex --version 2> ">log"
codex --version < "<input>"
codex --version 2>&1 > "<log>"
codex --version >"<log>"
codex --version 2>">log"
codex --version <"<input>"
ab_step --agent bot --role executor --task t -- codex "<task>x</task>"
FIXTURE
    "$ROOT/check-launchers.sh" "$CASE/quoted-redirections.sh" > "$CASE/stdout" 2> "$CASE/stderr"; ACTUAL=$?
    status_is 0 && absent "$CASE/stdout"
}

run() {
    TESTS=$((TESTS + 1))
    if (setup; "$1"); then printf 'PASS %s\n' "$1"; else
        printf 'FAIL %s\n' "$1"
        FAILURES=$((FAILURES + 1))
    fi
}
if [[ $# == 0 ]]; then
    set -- self_registered_releases_after_success self_registered_releases_after_child_error \
    self_registered_releases_after_handoff_cap self_registered_releases_after_wait self_registered_releases_after_refusal \
    launcher_leftover_is_adopted_and_released unverifiable_existing_agent_is_not_adopted \
    heartbeat_unavailable_refuses_duplicate_registration sh_releases_registration zsh_releases_registration \
    stay_uses_emitted_home existing_agent_is_not_registered_again \
    empty_switch_refuses_inherited_home missing_env_refuses_inherited_home missing_directory_refuses relative_home_refuses \
    wait_reports_account_and_reset no_account_waits malformed_recommendation_refuses guard_low_waits guard_unknown_waits \
    old_guard_refuses_before_registration broken_guard_help_refuses guard_capability_is_probed_first switch_failure_refuses child_code_is_preserved \
    floor_handoff_recommends_again floor_handoff_caps_at_three heartbeat_stops_after_child \
    claude_other_login_refuses_without_switch claude_live_runs_without_switch claude_inherited_config_refuses \
    provider_mismatch_refuses zsh_sourcing_works sourcing_preserves_callers_environment_and_traps \
    shim_refuses_without_marker claude_shim_refuses_without_marker shim_requires_existing_home \
    shim_finds_next_real_binary claude_shim_passes_with_marker shim_missing_binary_refuses \
    checker_flags_bare_launches checker_accepts_wrapped_launches \
    argv_and_stdin_reach_child heartbeat_retries_after_transient_failure heartbeat_stops_on_term \
    switching_pins_recommended_account raised_floor_is_checked oversize_floor_refuses \
    zero_heartbeat_interval_refuses sh_sourcing_works zsh_heartbeat_stops_after_child \
    checker_flags_command_substitutions checker_ignores_literal_substitutions \
    wait_with_null_account_reports_reset no_account_with_null_reset_reports_unknown \
    claude_list_skips_null_key claude_list_skips_missing_key claude_clears_inherited_codex_home \
    wrapped_provider_mismatch_refuses_without_shims claude_wrapper_cannot_run_codex claude_fallback_rechecks_recommendation \
    inferred_codex_runs inferred_claude_runs inferred_wrapped_codex_runs inferred_env_separator_assignments_runs inferred_common_wrapper_options \
    inferred_opencode_runs explicit_inferred_conflict_refuses explicit_provider_allows_custom_wrapper \
    sh_inferred_wrapper_runs zsh_inferred_wrapper_runs \
    missing_provider_refuses empty_task_refuses guard_argument_errors_refuse guard_wait_reports_reset \
    opencode_uses_private_home opencode_alias_runs opencode_default_home_runs opencode_mismatch_names_recommended_provider \
    role_aliases_reach_recommendation_and_registration sh_opencode_runs zsh_opencode_runs provider_query_is_read_only provider_query_wait_reports_reset \
    provider_query_no_account_waits provider_query_invalid_json_refuses opencode_shim_refuses_without_marker \
    opencode_shim_passes_to_next_binary opencode_shim_requires_provider_home_and_no_key opencode_provider_marker_blocks_other_shims \
    opencode_concurrent_steps_keep_separate_homes opencode_global_switch_cannot_redirect_child opencode_clears_inherited_overrides \
    opencode_missing_home_explains_provisioning opencode_missing_home_explains_directory_permissions \
    opencode_missing_auth_refuses opencode_nonregular_auth_refuses \
    opencode_insecure_auth_refuses opencode_auth_without_go_entry_refuses opencode_invalid_auth_refuses_without_leaking \
    opencode_wrong_marker_refuses opencode_missing_marker_refuses opencode_relative_home_refuses \
    opencode_exhausted_waits_with_reset opencode_child_error_cleans_up_heartbeat opencode_handoff_reuses_private_home \
    heartbeat_stops_on_kill zsh_heartbeat_stops_on_kill sh_heartbeat_stops_on_kill \
    checker_flags_common_wrappers checker_accepts_non_session_subcommands checker_flags_redirected_launches \
    opencode_symlinked_auth_refuses opencode_symlinked_data_dir_refuses opencode_symlinked_marker_refuses \
    opencode_shim_symlinks_refuse opencode_writable_auth_refuses opencode_writable_marker_refuses \
    opencode_readable_marker_runs opencode_uppercase_key_refuses opencode_dotted_key_refuses opencode_underscored_key_refuses \
    opencode_leading_hyphen_key_refuses opencode_overlong_key_refuses opencode_hyphenated_key_runs opencode_max_length_key_runs \
    opencode_unsafe_keys_refuse opencode_empty_key_waits opencode_hardlinked_auth_refuses \
    opencode_writable_home_refuses opencode_writable_data_dir_refuses opencode_shim_hardlinked_auth_refuses \
    opencode_shim_writable_home_refuses opencode_shim_writable_data_dir_refuses \
    checker_flags_quoted_angle_prompts checker_accepts_quoted_redirection_targets
fi
for test in "$@"; do run "$test"; done
printf '%s tests, %s failures\n' "$TESTS" "$FAILURES"
[[ "$FAILURES" == 0 ]]

#!/bin/sh
# Source from sh, bash or zsh. All step state and traps stay in a subshell.

_ab_json() {
    plutil -extract "$1" raw -o - - 2>/dev/null
}

_ab_refuse() {
    printf 'ab_step: %s\n' "$*" >&2
    return 78
}

# Peel only known wrapper syntax; unknown commands require an explicit provider.
_ab_command_word() (
    while [ "$#" -gt 0 ]; do
        _ab_wrapper=${1##*/}
        case "$_ab_wrapper" in
            env|nice|nohup|timeout|gtimeout|caffeinate|stdbuf) shift ;;
            *) printf '%s\n' "$1"; exit 0 ;;
        esac
        while [ "$#" -gt 0 ]; do
            case "$_ab_wrapper:$1" in
                *:--) shift; break ;;
                env:-u|env:--unset|env:-C|env:--chdir|nice:-n|nice:--adjustment|\
                timeout:-k|timeout:--kill-after|timeout:-s|timeout:--signal|\
                gtimeout:-k|gtimeout:--kill-after|gtimeout:-s|gtimeout:--signal|\
                caffeinate:-t|caffeinate:-w|stdbuf:-i|stdbuf:-o|stdbuf:-e|\
                stdbuf:--input|stdbuf:--output|stdbuf:--error)
                    [ "$#" -ge 2 ] || break
                    shift 2 ;;
                env:-i|env:--ignore-environment|env:-0|env:--null|env:-v|env:--debug|\
                env:--unset=*|env:--chdir=*|nice:--adjustment=*|nice:-n?*|nice:-[0-9]*|\
                nohup:-*|timeout:--*=*|timeout:--foreground|timeout:--preserve-status|\
                timeout:--verbose|gtimeout:--*=*|gtimeout:--foreground|\
                gtimeout:--preserve-status|gtimeout:--verbose|caffeinate:-[dimsu]*|\
                stdbuf:-[ioe]?*|stdbuf:--input=*|stdbuf:--output=*|stdbuf:--error=*) shift ;;
                env:*=*) shift ;;
                *) break ;;
            esac
        done
        case "$_ab_wrapper" in
            env)
                # Assignments are valid after env's option separator too.
                while [ "$#" -gt 0 ]; do
                    case "$1" in *=*) shift ;; *) break ;; esac
                done ;;
            timeout|gtimeout) [ "$#" -eq 0 ] || shift ;;
        esac
    done
)

_ab_live_claude() (
    _ab_list=$(agentbar accounts list --provider claude --json) || exit 78
    # plutil raw extraction of an array returns its length. Null keys are not sentinels.
    _ab_count=$(printf '%s' "$_ab_list" | _ab_json accounts) || exit 78
    case "$_ab_count" in ''|*[!0-9]*) exit 78 ;; esac
    _ab_i=0
    while [ "$_ab_i" -lt "$_ab_count" ]; do
        _ab_key=$(printf '%s' "$_ab_list" | _ab_json "accounts.$_ab_i.accountKey") || {
            _ab_i=$((_ab_i + 1)); continue
        }
        _ab_active=$(printf '%s' "$_ab_list" | _ab_json "accounts.$_ab_i.isActive") || exit 78
        if [ "$_ab_key" = "$1" ] && [ "$_ab_active" = true ]; then exit 0; fi
        _ab_i=$((_ab_i + 1))
    done
    exit 78
)

_ab_launcher_registration() (
    _ab_agents=$(agentbar agents list --include-stale --json) || exit 1
    _ab_count=$(printf '%s' "$_ab_agents" | _ab_json agents) || exit 1
    case "$_ab_count" in ''|*[!0-9]*) exit 1 ;; esac
    _ab_i=0
    while [ "$_ab_i" -lt "$_ab_count" ]; do
        _ab_id=$(printf '%s' "$_ab_agents" | _ab_json "agents.$_ab_i.id") || exit 1
        _ab_origin=$(printf '%s' "$_ab_agents" | _ab_json "agents.$_ab_i.origin") || exit 1
        if [ "$_ab_id" = "$1" ]; then
            [ "$_ab_origin" = launcher ]; exit $?
        fi
        _ab_i=$((_ab_i + 1))
    done
    exit 1
)

_ab_heartbeat() {
    _ab_pending=
    trap 'if [ -n "$_ab_pending" ]; then kill "$_ab_pending" 2>/dev/null; wait "$_ab_pending" 2>/dev/null; fi' 0
    trap 'exit 0' HUP INT TERM
    while :; do
        sleep "$3" &
        _ab_pending=$!
        wait "$_ab_pending" || exit 0
        _ab_pending=
        # SIGKILL cannot run the step traps. Do not keep its registration alive.
        kill -0 "$4" 2>/dev/null || exit 0
        agentbar agents heartbeat --agent "$1" --task "$2" >/dev/null 2>&1 &
        _ab_pending=$!
        wait "$_ab_pending"
        _ab_pending=
    done
}

# Sets the selected key/provider/reset in the caller's subshell; never applies it.
_ab_recommend() {
    _ab_recommendation=$(agentbar accounts recommend --agent "$_ab_agent" --role "$_ab_role" --json) || {
        _ab_refuse 'account recommendation failed'; return 78
    }
    _ab_action=$(printf '%s' "$_ab_recommendation" | _ab_json recommendedNext.action) || {
        _ab_refuse 'invalid account recommendation JSON'; return 78
    }
    _ab_account=$(printf '%s' "$_ab_recommendation" | _ab_json recommendedNext.accountKey) || _ab_account=
    _ab_reset=$(printf '%s' "$_ab_recommendation" | _ab_json recommendedNext.waitUntil) || _ab_reset='unknown (no reset reported)'
    if [ "$_ab_action" = wait ] || [ -z "$_ab_account" ]; then
        if [ -n "$_ab_account" ]; then
            printf 'ab_step: no eligible account; %s resets at %s\n' "$_ab_account" "$_ab_reset" >&2
        else
            printf 'ab_step: no eligible account; next reset at %s\n' "$_ab_reset" >&2
        fi
        return 77
    fi
    case "$_ab_action" in stay|switch-account|switch-provider) ;; *) _ab_refuse 'unknown recommendation action'; return 78 ;; esac
    _ab_provider=$(printf '%s' "$_ab_recommendation" | _ab_json recommendedNext.provider) || {
        _ab_refuse 'recommendation has no provider'; return 78
    }
}

# Read-only command selection, before the launcher chooses which executable to run.
ab_provider() (
    set +e
    set +u
    set +x
    _ab_agent= _ab_role=
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --agent|--role)
                [ "$#" -ge 2 ] || { _ab_refuse "missing value for $1"; exit 78; }
                case "$1" in --agent) _ab_agent=$2 ;; --role) _ab_role=$2 ;; esac
                shift 2 ;;
            *) _ab_refuse 'usage: ab_provider --agent ID --role executor|planner|reviewer|plan|build|review|verify|experiment'; exit 78 ;;
        esac
    done
    [ -n "$_ab_agent" ] || { _ab_refuse 'a nonempty --agent is required'; exit 78; }
    case "$_ab_role" in executor|planner|reviewer|plan|build|review|verify|experiment) ;; *) _ab_refuse 'a valid --role is required'; exit 78 ;; esac
    _ab_recommend || exit $?
    case "$_ab_provider" in
        codex|claude|opencodego) printf '%s\n' "$_ab_provider" ;;
        *) _ab_refuse "recommended provider $_ab_provider has no safe launcher environment"; exit 78 ;;
    esac
)

_ab_quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

_ab_opencode_home() {
    # Match Agent Bar's IdentifierPattern before using the key as a path or CLI argument.
    case "$_ab_account" in
        ''|-*|*[!a-z0-9-]*) _ab_refuse 'invalid OpenCode Go account key'; return 78 ;;
    esac
    [ "${#_ab_account}" -le 32 ] || { _ab_refuse 'OpenCode Go account key exceeds 32 characters'; return 78; }
    XDG_DATA_HOME=${AB_OPENCODE_HOMES:-${HOME:-}/.local/share/agentbar-launchers/opencode}/$_ab_account
    case "$XDG_DATA_HOME" in
        /*) ;;
        *) _ab_refuse 'OpenCode Go requires an absolute AB_OPENCODE_HOMES'; return 78 ;;
    esac
    if [ ! -d "$XDG_DATA_HOME" ]; then
        _ab_refuse "missing OpenCode Go home for $_ab_account; provision it with:
  XDG_DATA_HOME=$(_ab_quote "$XDG_DATA_HOME") opencode auth login
  (pick OpenCode Go and paste that account's key), then:
  printf '%s\\n' $(_ab_quote "$_ab_account") > $(_ab_quote "$XDG_DATA_HOME/agentbar-account"); chmod 600 $(_ab_quote "$XDG_DATA_HOME/opencode/auth.json") $(_ab_quote "$XDG_DATA_HOME/agentbar-account")
  chmod 700 $(_ab_quote "$XDG_DATA_HOME") $(_ab_quote "$XDG_DATA_HOME/opencode")"
        return 78
    fi
    _ab_auth=$XDG_DATA_HOME/opencode/auth.json
    _ab_marker=$XDG_DATA_HOME/agentbar-account
    if [ -L "$XDG_DATA_HOME/opencode" ] || [ -L "$_ab_auth" ] || [ -L "$_ab_marker" ]; then
        _ab_refuse 'OpenCode Go opencode directory, auth.json and agentbar-account must not be symlinks'; return 78
    fi
    _ab_home_physical=$(CDPATH= cd -P "$XDG_DATA_HOME" 2>/dev/null && pwd -P) || {
        _ab_refuse 'cannot resolve OpenCode Go XDG_DATA_HOME'; return 78
    }
    _ab_data_physical=$(CDPATH= cd -P "$XDG_DATA_HOME/opencode" 2>/dev/null && pwd -P) || {
        _ab_refuse 'OpenCode Go home needs an opencode directory'; return 78
    }
    case "$_ab_data_physical" in
        "$_ab_home_physical"/*) ;;
        *) _ab_refuse 'OpenCode Go opencode directory must resolve inside XDG_DATA_HOME'; return 78 ;;
    esac
    for _ab_directory in "$XDG_DATA_HOME" "$XDG_DATA_HOME/opencode"; do
        _ab_mode=$(stat -f '%Lp' "$_ab_directory" 2>/dev/null) || {
            _ab_refuse 'cannot verify OpenCode Go directory permissions'; return 78
        }
        case "$_ab_mode" in ''|*[!0-7]*) _ab_refuse 'invalid OpenCode Go directory permissions'; return 78 ;; esac
        case "$_ab_mode" in
            *[2367][0-7]|*[2367])
                _ab_refuse 'OpenCode Go XDG_DATA_HOME and opencode directory must not be group/world writable; chmod 700 them'; return 78 ;;
        esac
    done
    [ -f "$_ab_auth" ] || { _ab_refuse 'OpenCode Go home needs a regular opencode/auth.json'; return 78; }
    _ab_links=$(stat -f '%l' "$_ab_auth" 2>/dev/null) || {
        _ab_refuse 'cannot verify OpenCode Go auth.json link count'; return 78
    }
    [ "$_ab_links" = 1 ] || { _ab_refuse 'OpenCode Go auth.json link count must be 1'; return 78; }
    _ab_mode=$(stat -f '%Lp' "$_ab_auth" 2>/dev/null) || {
        _ab_refuse 'cannot verify OpenCode Go auth.json permissions'; return 78
    }
    case "$_ab_mode" in ''|*[!0-7]*) _ab_refuse 'invalid OpenCode Go auth.json permissions'; return 78 ;; esac
    # Inspect the last two octal digits; zsh does not default to octal arithmetic.
    case "$_ab_mode" in
        *[234567][0-7]|*[234567])
            _ab_refuse 'OpenCode Go auth.json must not be group/world readable or writable; chmod 600 it'; return 78 ;;
    esac
    # Check presence only: never emit, copy or evaluate credentials.
    plutil -extract opencode-go json -o /dev/null "$_ab_auth" >/dev/null 2>&1 || {
        _ab_refuse 'OpenCode Go auth.json has no valid opencode-go entry'; return 78
    }
    if ! [ -f "$_ab_marker" ] || ! {
        printf '%s\n' "$_ab_account" | cmp -s - "$_ab_marker" ||
            printf '%s' "$_ab_account" | cmp -s - "$_ab_marker"
    }; then
        _ab_refuse "OpenCode Go agentbar-account marker must contain exactly $_ab_account"; return 78
    fi
    _ab_mode=$(stat -f '%Lp' "$_ab_marker" 2>/dev/null) || {
        _ab_refuse 'cannot verify OpenCode Go agentbar-account permissions'; return 78
    }
    case "$_ab_mode" in ''|*[!0-7]*) _ab_refuse 'invalid OpenCode Go agentbar-account permissions'; return 78 ;; esac
    case "$_ab_mode" in
        *[2367][0-7]|*[2367])
            _ab_refuse 'OpenCode Go agentbar-account must not be group/world writable; chmod 600 it'; return 78 ;;
    esac
    unset OPENCODE_API_KEY ZEN_API_KEY OPENCODE_DB CODEX_HOME CLAUDE_CONFIG_DIR
    export XDG_DATA_HOME
}

ab_step() (
    # Do not leak the caller's errexit/nounset/xtrace options into account handling.
    set +e
    set +u
    set +x
    _ab_agent= _ab_role= _ab_task= _ab_requested_provider= _ab_floor=15
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --agent|--role|--task|--provider|--min-remaining)
                [ "$#" -ge 2 ] || { _ab_refuse "missing value for $1"; exit 78; }
                case "$1" in
                    --agent) _ab_agent=$2 ;;
                    --role) _ab_role=$2 ;;
                    --task) _ab_task=$2 ;;
                    --provider) _ab_requested_provider=$2 ;;
                    --min-remaining) _ab_floor=$2 ;;
                esac
                shift 2 ;;
            --) shift; break ;;
            *) _ab_refuse 'usage: ab_step --agent ID [--provider codex|claude|opencodego] --role executor|planner|reviewer|plan|build|review|verify|experiment --task TEXT [--min-remaining N] -- command ...'; exit 78 ;;
        esac
    done
    case "$_ab_role" in executor|planner|reviewer|plan|build|review|verify|experiment) ;; *) _ab_refuse 'a valid --role is required'; exit 78 ;; esac
    case "$_ab_requested_provider" in
        ''|codex|claude|opencodego) ;;
        opencode) _ab_requested_provider=opencodego ;;
        *) _ab_refuse '--provider must be codex|claude|opencodego (alias opencode)'; exit 78 ;;
    esac
    if [ -z "$_ab_agent" ] || [ -z "$_ab_task" ] || [ "$#" -eq 0 ]; then
        _ab_refuse 'nonempty --agent, --task and a command after -- are required'; exit 78
    fi
    _ab_word=$(_ab_command_word "$@")
    _ab_inferred_provider=
    case "${_ab_word##*/}" in
        codex|claude) _ab_inferred_provider=${_ab_word##*/} ;;
        opencode) _ab_inferred_provider=opencodego ;;
    esac
    if [ -z "$_ab_requested_provider" ]; then
        if [ -z "$_ab_inferred_provider" ]; then
            _ab_refuse "could not infer the provider from '$_ab_word'; pass --provider codex|claude|opencodego"
            exit 78
        fi
        _ab_requested_provider=$_ab_inferred_provider
    elif [ -n "$_ab_inferred_provider" ] && [ "$_ab_requested_provider" != "$_ab_inferred_provider" ]; then
        _ab_refuse 'command does not match the declared provider'; exit 78
    fi
    case "$_ab_floor" in ''|*[!0-9]*|????*) _ab_refuse 'floor must be an integer from 15 through 100'; exit 78 ;; esac
    if [ "$_ab_floor" -lt 15 ] || [ "$_ab_floor" -gt 100 ]; then
        _ab_refuse 'floor must be an integer from 15 through 100'; exit 78
    fi
    _ab_interval=${AB_HEARTBEAT_SECONDS:-30}
    case "$_ab_interval" in ''|*[!0-9]*|0) _ab_refuse 'AB_HEARTBEAT_SECONDS must be a positive integer'; exit 78 ;; esac
    if ! [ "$_ab_interval" -gt 0 ] 2>/dev/null; then
        _ab_refuse 'AB_HEARTBEAT_SECONDS must be a positive integer'; exit 78
    fi
    command -v plutil >/dev/null 2>&1 || { _ab_refuse 'macOS plutil is required'; exit 78; }

    # PR #34 is required: probe before heartbeat/registration or account requests.
    _ab_guard_help=$(agentbar guard --help 2>/dev/null) || {
        _ab_refuse 'could not determine guard --account support; needs agentbar with PR #34; install pending.'; exit 78
    }
    if ! printf '%s\n' "$_ab_guard_help" | grep -Eq -- '(^|[[:space:],])--account([[:space:]=,]|$)'; then
        _ab_refuse "installed agentbar lacks 'guard --account'; needs agentbar with PR #34 (switch always exports CODEX_HOME, guard --account); install pending."
        exit 78
    fi

    _ab_heartbeat_pid= _ab_child_pid= _ab_owns_registration=no
    trap 'trap "" HUP INT TERM
          if [ -n "$_ab_heartbeat_pid" ]; then
              kill "$_ab_heartbeat_pid" 2>/dev/null; wait "$_ab_heartbeat_pid" 2>/dev/null
          fi
          if [ -n "$_ab_child_pid" ]; then
              kill "$_ab_child_pid" 2>/dev/null; wait "$_ab_child_pid" 2>/dev/null
          fi
          if [ "$_ab_owns_registration" = yes ]; then
              _ab_owns_registration=no
              agentbar agents unregister --agent "$_ab_agent" >/dev/null 2>&1
          fi' 0
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    # $$ still identifies the sourcing shell in POSIX subshells. Exec inside the
    # substitution lets this tiny child's PPID identify the actual step process.
    _ab_step_pid=$(exec /bin/sh -c 'printf "%s\n" "$PPID"') || exit 78
    # Defer signals during ownership acquisition so cleanup cannot miss a successful register.
    _ab_signal=0
    trap '_ab_signal=129' HUP
    trap '_ab_signal=130' INT
    trap '_ab_signal=143' TERM
    agentbar agents heartbeat --agent "$_ab_agent" --task "$_ab_task" >/dev/null 2>&1
    _ab_initial_heartbeat=$?
    case "$_ab_initial_heartbeat" in
        0)
            if _ab_launcher_registration "$_ab_agent"; then _ab_owns_registration=yes; fi
            ;;
        1)
            agentbar agents register --id "$_ab_agent" --name "$_ab_agent" --origin launcher \
                --role "$_ab_role" --task "$_ab_task" --pid "$_ab_step_pid" >/dev/null || {
                _ab_refuse 'could not register agent'; exit 78
            }
            _ab_owns_registration=yes
            ;;
        *)
            _ab_refuse "agent registry unavailable (heartbeat exit $_ab_initial_heartbeat); not registering a duplicate"
            exit 78 ;;
    esac
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    [ "$_ab_signal" -eq 0 ] || exit "$_ab_signal"
    _ab_heartbeat "$_ab_agent" "$_ab_task" "$_ab_interval" "$_ab_step_pid" &
    _ab_heartbeat_pid=$!

    _ab_handoffs=0
    while :; do
        _ab_recommend || exit $?
        if [ "$_ab_requested_provider" != "$_ab_provider" ]; then
            _ab_refuse "requested provider $_ab_requested_provider does not match recommended provider $_ab_provider"
            exit 78
        fi
        case "$_ab_provider" in
            codex)
                # Clear inherited state: only a fresh switch result can authorize this step.
                unset CODEX_HOME CLAUDE_CONFIG_DIR
                _ab_env=$(agentbar accounts switch --agent "$_ab_agent" --target "$_ab_account" \
                    --role "$_ab_role" --provider codex --scope agent --apply --format sh) || {
                    _ab_refuse 'account switch failed; refusing default login'; exit 78
                }
                if [ -z "$_ab_env" ]; then
                    _ab_refuse 'switch emitted no CODEX_HOME; needs agentbar with PR #34 (switch always exports CODEX_HOME, guard --account); install pending; refusing default login'; exit 78
                fi
                # Agent Bar is a trusted local executable; never print its shell output.
                eval "$_ab_env" || { _ab_refuse 'could not apply switch environment'; exit 78; }
                case "${CODEX_HOME:-}" in
                    /*) [ -d "$CODEX_HOME" ] || { _ab_refuse 'CODEX_HOME is not an existing directory'; exit 78; } ;;
                    '') _ab_refuse 'switch emitted no CODEX_HOME; needs agentbar with PR #34 (switch always exports CODEX_HOME, guard --account); install pending; refusing default login'; exit 78 ;;
                    *) _ab_refuse 'switch must emit an absolute, existing CODEX_HOME'; exit 78 ;;
                esac
                export CODEX_HOME
                ;;
            claude)
                # Claude's adapter is machine-wide. Never call it from a launcher.
                unset CODEX_HOME
                if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
                    _ab_refuse 'inherited CLAUDE_CONFIG_DIR cannot verify the live Claude account'; exit 78
                fi
                _ab_live_claude "$_ab_account" || {
                    _ab_refuse 'recommended account is not the machine current live Claude account; refusing machine-wide switch'; exit 78
                }
                ;;
            opencodego)
                # Per-process homes avoid the global OpenCode account switch entirely.
                _ab_opencode_home || exit $?
                ;;
            *) _ab_refuse 'recommended provider has no safe launcher environment'; exit 78 ;;
        esac
        export AGENTBAR_STEP_ACCOUNT="$_ab_account" AGENTBAR_STEP_AGENT="$_ab_agent" AGENTBAR_STEP_PROVIDER="$_ab_provider"
        _ab_guard_floor=$_ab_floor
        # PR #34 accepts zero and independently rejects account.exhausted (remaining <= 0).
        [ "$_ab_provider" != opencodego ] || _ab_guard_floor=0
        agentbar guard --account "$_ab_account" --min-remaining "$_ab_guard_floor" --provider "$_ab_provider"
        _ab_guard_code=$?
        case "$_ab_guard_code" in
            0) ;;
            64|2) _ab_refuse 'guard rejected arguments; upgrade/check Agent Bar'; exit 78 ;;
            *) printf 'ab_step: guard blocked or unavailable; account %s resets at %s\n' "$_ab_account" "$_ab_reset" >&2
               exit 77 ;;
        esac
        # With job control off, asynchronous commands inherit ignored INT/QUIT.
        # HUP/TERM cleanup above still forwards termination to the immediate child.
        "$@" <&0 &
        _ab_child_pid=$!
        wait "$_ab_child_pid"
        _ab_code=$?
        _ab_child_pid=
        [ "$_ab_code" -eq 76 ] || exit "$_ab_code"
        if [ "$_ab_handoffs" -ge 3 ]; then
            printf 'ab_step: stopped after 3 handoffs; resume the step later via ab_step.\n' >&2
            exit 76
        fi
        _ab_handoffs=$((_ab_handoffs + 1))
        printf 'ab_step: floor handoff %s/3; re-running step via ab_step.\n' "$_ab_handoffs" >&2
    done
)

#!/bin/sh
# Sourced only by the opt-in shims; preserve argv and skip every copy of this directory.
_ab_shim_refuse() {
    printf '%s: refused unsafe bot launch; run this step via ab_step (Integrations/Launchers/README.md).\n' "$1" >&2
    exit 78
}

_ab_shim() {
    _ab_binary=$1
    shift
    [ -n "${AGENTBAR_STEP_ACCOUNT:-}" ] && [ -n "${AGENTBAR_STEP_AGENT:-}" ] || _ab_shim_refuse "$_ab_binary"
    _ab_expected_provider=$_ab_binary
    [ "$_ab_binary" != opencode ] || _ab_expected_provider=opencodego
    [ -z "${AGENTBAR_STEP_PROVIDER:-}" ] || [ "$AGENTBAR_STEP_PROVIDER" = "$_ab_expected_provider" ] || _ab_shim_refuse "$_ab_binary"
    if [ "$_ab_binary" = opencode ]; then
        [ "${AGENTBAR_STEP_PROVIDER:-}" = opencodego ] || _ab_shim_refuse opencode
        [ "${OPENCODE_API_KEY+x}" != x ] || _ab_shim_refuse opencode
        case "${XDG_DATA_HOME:-}" in
            /*) [ -d "$XDG_DATA_HOME" ] && [ -f "$XDG_DATA_HOME/opencode/auth.json" ] || _ab_shim_refuse opencode ;;
            *) _ab_shim_refuse opencode ;;
        esac
        [ ! -L "$XDG_DATA_HOME/opencode" ] && [ ! -L "$XDG_DATA_HOME/opencode/auth.json" ] || _ab_shim_refuse opencode
        _ab_home_physical=$(CDPATH= cd -P "$XDG_DATA_HOME" 2>/dev/null && pwd -P) || _ab_shim_refuse opencode
        _ab_data_physical=$(CDPATH= cd -P "$XDG_DATA_HOME/opencode" 2>/dev/null && pwd -P) || _ab_shim_refuse opencode
        case "$_ab_data_physical" in "$_ab_home_physical"/*) ;; *) _ab_shim_refuse opencode ;; esac
        for _ab_directory in "$XDG_DATA_HOME" "$XDG_DATA_HOME/opencode"; do
            _ab_mode=$(stat -f '%Lp' "$_ab_directory" 2>/dev/null) || _ab_shim_refuse opencode
            case "$_ab_mode" in ''|*[!0-7]*|*[2367][0-7]|*[2367]) _ab_shim_refuse opencode ;; esac
        done
        _ab_links=$(stat -f '%l' "$XDG_DATA_HOME/opencode/auth.json" 2>/dev/null) || _ab_shim_refuse opencode
        [ "$_ab_links" = 1 ] || _ab_shim_refuse opencode
    fi
    if [ "$_ab_binary" = codex ]; then
        case "${CODEX_HOME:-}" in /*) [ -d "$CODEX_HOME" ] || _ab_shim_refuse codex ;; *) _ab_shim_refuse codex ;; esac
    fi
    _ab_rest=${PATH:-}
    _ab_after=no
    while :; do
        case "$_ab_rest" in
            *:*) _ab_dir=${_ab_rest%%:*}; _ab_rest=${_ab_rest#*:}; _ab_more=yes ;;
            *) _ab_dir=$_ab_rest; _ab_more=no ;;
        esac
        _ab_dir=${_ab_dir:-.}
        _ab_physical=$(CDPATH= cd -P "$_ab_dir" 2>/dev/null && pwd) || _ab_physical=
        if [ "$_ab_physical" = "$_ab_shim_dir" ]; then
            _ab_after=yes
        elif [ "$_ab_after" = yes ] && [ -x "$_ab_dir/$_ab_binary" ] && [ ! -d "$_ab_dir/$_ab_binary" ]; then
            # Also skip aliases/symlinks of this shim, without recursing through them.
            if [ ! "$_ab_dir/$_ab_binary" -ef "$_ab_shim_dir/$_ab_binary" ]; then
                exec "$_ab_dir/$_ab_binary" "$@"
            fi
        fi
        [ "$_ab_more" = yes ] || break
    done
    _ab_shim_refuse "$_ab_binary"
}

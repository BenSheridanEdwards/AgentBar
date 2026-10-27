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
    [ -z "${AGENTBAR_STEP_PROVIDER:-}" ] || [ "$AGENTBAR_STEP_PROVIDER" = "$_ab_binary" ] || _ab_shim_refuse "$_ab_binary"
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

#!/bin/bash
# Static review aid for ordinary shell command lines; not a shell security boundary.
set -u
if [[ $# == 0 ]]; then
    printf 'Usage: %s <directory-or-script>...\n' "$0" >&2
    exit 2
fi
result=0
check_file() {
    awk '
    # Split command segments before deciding whether ab_step wraps the launch.
    # Quoted prompts stay single tokens, so examples passed to printf are ignored.
    function token() {
        if (word != "" || wordquoted) {
            words[++n] = word
            lines[n] = wordline
            quoted[n] = wordquoted
            word = ""
            wordquoted = 0
        }
    }
    function enter(end,    j) {
        depth++
        saved_n[depth] = n; saved_word[depth] = word; saved_line[depth] = wordline
        saved_quote[depth] = quote; saved_wordquoted[depth] = wordquoted; ends[depth] = end
        for (j = 1; j <= n; j++) {
            saved_words[depth,j] = words[j]; saved_lines[depth,j] = lines[j]; saved_quoted[depth,j] = quoted[j]
            delete words[j]; delete lines[j]; delete quoted[j]
        }
        n = 0; word = ""; quote = ""; wordquoted = 0
    }
    function leave(    j) {
        inspect()
        n = saved_n[depth]; word = saved_word[depth]; wordline = saved_line[depth]
        quote = saved_quote[depth]; wordquoted = saved_wordquoted[depth]
        for (j = 1; j <= n; j++) {
            words[j] = saved_words[depth,j]; lines[j] = saved_lines[depth,j]; quoted[j] = saved_quoted[depth,j]
            delete saved_words[depth,j]; delete saved_lines[depth,j]; delete saved_quoted[depth,j]
        }
        depth--
    }
    function inspect(    i,cmd,found,j,arg,admin,kept) {
        token()
        # Redirections and their targets are not command or prompt arguments.
        kept = 0
        for (j = 1; j <= n; j++) {
            arg = words[j]
            if (!quoted[j] && arg ~ /^[0-9]*(>>?|<|>&|<&)/) {
                if (arg ~ /^[0-9]*(>>?|<|>&|<&)$/) j++
                continue
            }
            words[++kept] = words[j]; lines[kept] = lines[j]; quoted[kept] = quoted[j]
        }
        for (j = kept+1; j <= n; j++) { delete words[j]; delete lines[j]; delete quoted[j] }
        n = kept
        i = 1
        while (i <= n) {
            cmd = words[i]
            sub(/^.*\//, "", cmd)
            if (cmd ~ /^(if|then|elif|else|while|until|do|!|command|exec|env|sudo|nohup|time)$/ ||
                words[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || words[i] ~ /^-/) { i++; continue }
            break
        }
        # Inspect provider words behind wrappers, including their option values.
        # ab_step owns the whole segment; literal documentation is not a launch.
        if (cmd == "ab_step" || cmd == "printf" || cmd == "echo") i = n+1
        for (; i <= n; i++) {
            cmd = words[i]
            sub(/^.*\//, "", cmd)
            found = 0
            if (cmd == "codex") {
                # These subcommands manage accounts/tools and do not start a session.
                admin = 0
                for (j = i+1; j <= n; j++) {
                    if (words[j] ~ /^-/) continue
                    admin = words[j] ~ /^(login|logout|mcp|mcp-server|completion|app-server|debug|features|help)$/
                    break
                }
                for (j = i+1; !admin && j <= n; j++) {
                    arg = words[j]
                    if (arg == "exec" || arg == "e" || arg == "-p" || arg == "--prompt" || arg !~ /^-/) found = 1
                }
            } else if (cmd == "claude") {
                for (j = i+1; j <= n; j++)
                    if (words[j] ~ /^(-p|--print)(=|$)/ || words[j] ~ /^-[A-Za-z]*p[A-Za-z]*$/) found = 1
            } else if (cmd == "opencode" && words[i+1] == "run") found = 1
            if (found && !reported[lines[i]]++) {
                printf "%s:%d:%s\n", FILENAME, lines[i], source[lines[i]]
                bad = 1
            }
        }
        for (j = 1; j <= n; j++) { delete words[j]; delete lines[j]; delete quoted[j] }
        n = 0
    }
    {
        source[NR] = $0
        for (k = 1; k <= length($0); k++) {
            c = substr($0,k,1)
            if (escape) { word = word c; escape = 0; continue }
            if (c == "\\" && quote != "\047") {
                if (k == length($0)) { continued = 1; break }
                if (word == "") wordline = NR
                if (word !~ /^[0-9]*(>>?|<|>&|<&)/) wordquoted = 1
                escape = 1; continue
            }
            if (c == "$" && substr($0,k+1,1) == "(" && quote != "\047") {
                enter(")"); k++; continue
            }
            if (c == "`" && quote != "\047") {
                if (depth > 0 && ends[depth] == "`" && quote == "") leave()
                else enter("`")
                continue
            }
            if (quote != "") {
                if (c == quote) quote = ""
                else word = word c
                continue
            }
            if (c == "#" && word == "") break
            if (c == "\047" || c == "\042") {
                if (word == "") wordline = NR
                # Quotes in a redirection target do not quote its existing operator.
                if (word !~ /^[0-9]*(>>?|<|>&|<&)/) wordquoted = 1
                quote = c; continue
            }
            if (c ~ /[ \t]/) { token(); continue }
            if (c == "(") { inspect(); enter(")"); continue }
            if (c == ")") {
                if (depth > 0 && ends[depth] == ")") leave()
                else inspect()
                continue
            }
            # Keep descriptor duplication (2>&1, <& FD) in the same segment.
            if (c == "&" && word ~ /^[0-9]*[<>]$/) { word = word c; continue }
            if (c ~ /[;&|{}]/) { inspect(); continue }
            if (word == "") wordline = NR
            word = word c
        }
        if (continued) { continued = 0; next }
        if (quote == "") inspect()
        else word = word "\n"
    }
    END { inspect(); exit bad }
    ' "$1" || result=1
}
for target in "$@"; do
    if [[ -f "$target" ]]; then
        check_file "$target"
    elif [[ -d "$target" ]]; then
        while IFS= read -r -d '' file; do
            case "$file" in
                *.sh|*.bash|*.zsh) check_file "$file" ;;
                *) IFS= read -r first < "$file" || true
                   [[ "$first" =~ ^#!.*(bash|zsh|/sh)([[:space:]]|$) ]] && check_file "$file" ;;
            esac
        done < <(find "$target" -type f -not -path '*/.git/*' -print0)
    else
        printf '%s: not a script or directory\n' "$target" >&2
        result=2
    fi
done
exit "$result"

#!/usr/bin/env bash
# Plain CI-safe renderer preserving [ .. ] / [ OK ] / [ !! ] / [ ?? ] / [FAIL].

_ui_log_info() {
    if (( UI_COLOR )); then
        printf '%s[%s .. %s]%s %s\n' "$UI_BOLD" "$(ui_fg blue)" "$(ui_fg text)" "$UI_RESET" "$1"
    else
        printf '[ .. ] %s\n' "$1"
    fi
}

_ui_log_success() {
    if (( UI_COLOR )); then
        printf '%s[%s OK %s]%s %s\n' "$UI_BOLD" "$(ui_fg green)" "$(ui_fg text)" "$UI_RESET" "$1"
    else
        printf '[ OK ] %s\n' "$1"
    fi
}

_ui_log_warn() {
    if (( UI_COLOR )); then
        printf '%s[%s !! %s]%s %s\n' "$UI_BOLD" "$(ui_fg yellow)" "$(ui_fg text)" "$UI_RESET" "$1"
    else
        printf '[ !! ] %s\n' "$1"
    fi
}

_ui_log_error() {
    if (( UI_COLOR )); then
        printf '%s[%sFAIL%s]%s %s\n\n' "$UI_BOLD" "$(ui_fg red)" "$(ui_fg text)" "$UI_RESET" "$1"
    else
        printf '[FAIL] %s\n\n' "$1"
    fi
}

_ui_prompt_prefix() {
    if (( UI_COLOR )); then
        printf '%s[%s ?? %s]%s %s ' "$UI_BOLD" "$(ui_fg yellow)" "$(ui_fg text)" "$UI_RESET" "$1"
    else
        printf '[ ?? ] %s ' "$1"
    fi
}

_ui_banner() { :; }

_ui_trail() {
    local current="$1"; shift
    local steps=("$@")
    if (( current >= 1 && current <= ${#steps[@]} )); then
        _ui_log_info "Step ${steps[$((current - 1))]}"
    fi
}

_ui_phase() {
    _ui_log_info "$1"
}

_ui_dim() {
    printf '%s\n' "$1"
}

_ui_kv() {
    printf '%s: %s\n' "$1" "$2"
}

_ui_prompt_box() {
    local question="$1" hint="${2:-}"
    if [[ -n "$hint" ]]; then
        _ui_prompt_prefix "$question $hint"
    else
        _ui_prompt_prefix "$question"
    fi
}

_ui_footer() {
    local _label="$1" message="$2"
    _ui_log_success "$message"
}

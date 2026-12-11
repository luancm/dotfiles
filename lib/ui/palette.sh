#!/usr/bin/env bash
# Catppuccin palette loader and ANSI / 24-bit truecolor helpers for Bash.

_UI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# Built-in Catppuccin Mocha fallback (overridden by lib/ui/palette.env).
# shellcheck disable=SC2034 # consumed by sourced renderers and indirect ${!var}
UI_FLAVOR='mocha'
# shellcheck disable=SC2034
UI_HEX_base='#1e1e2e'
# shellcheck disable=SC2034
UI_HEX_mantle='#181825'
# shellcheck disable=SC2034
UI_HEX_crust='#11111b'
# shellcheck disable=SC2034
UI_HEX_surface0='#313244'
# shellcheck disable=SC2034
UI_HEX_surface1='#45475a'
# shellcheck disable=SC2034
UI_HEX_overlay0='#6c7086'
# shellcheck disable=SC2034
UI_HEX_overlay1='#7f849c'
# shellcheck disable=SC2034
UI_HEX_overlay2='#9399b2'
# shellcheck disable=SC2034
UI_HEX_subtext0='#a6adc8'
# shellcheck disable=SC2034
UI_HEX_text='#cdd6f4'
# shellcheck disable=SC2034
UI_HEX_mauve='#cba6f7'
# shellcheck disable=SC2034
UI_HEX_lavender='#b4befe'
# shellcheck disable=SC2034
UI_HEX_blue='#89b4fa'
# shellcheck disable=SC2034
UI_HEX_sapphire='#74c7ec'
# shellcheck disable=SC2034
UI_HEX_teal='#94e2d5'
# shellcheck disable=SC2034
UI_HEX_green='#a6e3a1'
# shellcheck disable=SC2034
UI_HEX_yellow='#f9e2af'
# shellcheck disable=SC2034
UI_HEX_peach='#fab387'
# shellcheck disable=SC2034
UI_HEX_red='#f38ba8'

ui_load_palette() {
    local file="${1:-$_UI_DIR/palette.env}" line key val
    [[ -r "$file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* || "$line" != *=* ]] && continue
        key="${line%%=*}"
        val="${line#*=}"
        # shellcheck disable=SC2034 # UI_FLAVOR is exposed for callers/tests inspecting palette flavor
        case "$key" in
            flavor) UI_FLAVOR="$val" ;;
            base|mantle|crust|surface0|surface1|overlay0|overlay1|overlay2|subtext0|text|mauve|lavender|blue|sapphire|teal|green|yellow|peach|red)
                printf -v "UI_HEX_${key}" '%s' "$val" ;;
        esac
    done < "$file"
}

_ui_resolve_style() {
    if [[ -n "${NO_COLOR:-}" ]]; then
        UI_STYLE='plain'
        return 0
    fi
    local requested="${DOTFILES_UI:-}"
    requested="${requested,,}"
    if [[ -n "$requested" ]]; then
        UI_STYLE="$requested"
        return 0
    fi
    if [[ "${TERM:-}" == "dumb" ]]; then
        UI_STYLE='plain'
        return 0
    fi
    if [[ -t 1 ]]; then
        UI_STYLE='pills'
    else
        UI_STYLE='plain'
    fi
}

ui_select_style() {
    _ui_resolve_style
    printf '%s\n' "$UI_STYLE"
}

ui_detect_capabilities() {
    _ui_resolve_style
    UI_COLOR=0
    UI_TRUECOLOR=0
    UI_POWERLINE=0

    if [[ -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]]; then
        if [[ -t 1 || -t 2 || "$UI_STYLE" != "plain" ]]; then
            # Respect non-TTY when plain is selected unless explicitly on a TTY.
            if [[ "$UI_STYLE" != "plain" || -t 1 ]]; then
                UI_COLOR=1
            fi
        fi
    fi

    if (( UI_COLOR )); then
        local ct="${COLORTERM:-}" term="${TERM:-}" tp="${TERM_PROGRAM:-}"
        ct="${ct,,}"; term="${term,,}"; tp="${tp,,}"
        if [[ "$ct" == *truecolor* || "$ct" == *24bit* || "$term" == *ghostty* || "$term" == *kitty* || "$term" == *wezterm* || "$term" == *direct* ]]; then
            UI_TRUECOLOR=1
        elif [[ "$tp" == ghostty || "$tp" == wezterm || "$tp" == iterm.app || "$tp" == kitty || "$tp" == vscode ]]; then
            UI_TRUECOLOR=1
        fi
    fi

    if [[ "${DOTFILES_UI_ASCII:-0}" != "1" && "${TERM:-}" != "dumb" ]]; then
        local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
        if [[ "$loc" == *UTF-8* || "$loc" == *utf-8* || "$loc" == *utf8* || "$loc" == *UTF8* ]]; then
            UI_POWERLINE=1
        fi
    fi

    if (( UI_COLOR )); then
        UI_RESET=$'\033[0m'
        UI_BOLD=$'\033[1m'
        # shellcheck disable=SC2034
        UI_DIM=$'\033[2m'
    else
        UI_RESET=''
        UI_BOLD=''
        # shellcheck disable=SC2034
        UI_DIM=''
    fi
}

_ui_hex_of() {
    local var="UI_HEX_$1"
    printf '%s' "${!var:-}"
}

_ui_ansi16_code() {
    local layer="$1" name="$2" fg=37 bg=47
    case "$name" in
        crust|mantle|base) fg=30; bg=40 ;;
        surface0|surface1|overlay0|overlay1) fg=90; bg=100 ;;
        overlay2|subtext0) fg=37; bg=47 ;;
        text) fg=97; bg=107 ;;
        mauve|lavender) fg=95; bg=105 ;;
        blue) fg=94; bg=104 ;;
        sapphire) fg=96; bg=106 ;;
        teal) fg=36; bg=46 ;;
        green) fg=92; bg=102 ;;
        yellow) fg=93; bg=103 ;;
        peach) fg=33; bg=43 ;;
        red) fg=91; bg=101 ;;
    esac
    if [[ "$layer" == bg ]]; then printf '%s' "$bg"; else printf '%s' "$fg"; fi
}

ui_fg() {
    (( UI_COLOR )) || return 0
    local name="$1" hex
    if (( UI_TRUECOLOR )); then
        hex="$(_ui_hex_of "$name")"
        hex="${hex#\#}"
        if [[ ${#hex} -eq 6 ]]; then
            printf '\033[38;2;%d;%d;%dm' "0x${hex:0:2}" "0x${hex:2:2}" "0x${hex:4:2}"
            return 0
        fi
    fi
    printf '\033[%sm' "$(_ui_ansi16_code fg "$name")"
}

ui_bg() {
    (( UI_COLOR )) || return 0
    local name="$1" hex
    if (( UI_TRUECOLOR )); then
        hex="$(_ui_hex_of "$name")"
        hex="${hex#\#}"
        if [[ ${#hex} -eq 6 ]]; then
            printf '\033[48;2;%d;%d;%dm' "0x${hex:0:2}" "0x${hex:2:2}" "0x${hex:4:2}"
            return 0
        fi
    fi
    printf '\033[%sm' "$(_ui_ansi16_code bg "$name")"
}

# Usage: ui_pill <bg_color> <fg_color> <text> [bold:1|0]
ui_pill() {
    local bg_name="$1" fg_name="$2" text="$3" is_bold="${4:-1}"
    if (( ! UI_COLOR )); then
        printf '[%s]' "$text"
        return 0
    fi
    local bseq='' fg_seq bg_seq cap_seq
    (( is_bold )) && bseq="$UI_BOLD"
    fg_seq="$(ui_fg "$fg_name")"
    bg_seq="$(ui_bg "$bg_name")"
    if (( UI_POWERLINE )); then
        cap_seq="$(ui_fg "$bg_name")"
        printf '%s\ue0b6%s%s%s%s %s %s%s\ue0b4%s' \
            "$cap_seq" "$UI_RESET" \
            "$bseq" "$fg_seq" "$bg_seq" "$text" "$UI_RESET" \
            "$cap_seq" "$UI_RESET"
    else
        printf '%s%s%s %s %s' "$bseq" "$fg_seq" "$bg_seq" "$text" "$UI_RESET"
    fi
}

ui_load_palette "$_UI_DIR/palette.env"
ui_detect_capabilities

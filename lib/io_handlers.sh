#!/usr/bin/env bash
# Shared CLI UI, logging, prompts, and remembered-answer helpers.

_IO_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# Load the pluggable Catppuccin UI layer when present; keep a self-contained
# plain fallback so standalone/staged copies (e.g. test/staged-home.sh) work.
if [[ -r "$_IO_LIB_DIR/ui/palette.sh" && -r "$_IO_LIB_DIR/ui/renderers/plain.sh" ]]; then
	# shellcheck source=lib/ui/palette.sh
	source "$_IO_LIB_DIR/ui/palette.sh"
	if [[ -r "$_IO_LIB_DIR/ui/renderers/${UI_STYLE}.sh" ]]; then
		# shellcheck disable=SC1090
		source "$_IO_LIB_DIR/ui/renderers/${UI_STYLE}.sh"
	else
		# shellcheck source=lib/ui/renderers/plain.sh
		source "$_IO_LIB_DIR/ui/renderers/plain.sh"
	fi
else
	# shellcheck disable=SC2034
	UI_STYLE='plain'
	# shellcheck disable=SC2034
	UI_COLOR=0
	_ui_log_info() { printf '[ .. ] %s\n' "$1"; }
	_ui_log_success() { printf '[ OK ] %s\n' "$1"; }
	_ui_log_warn() { printf '[ !! ] %s\n' "$1"; }
	_ui_log_error() { printf '[FAIL] %s\n\n' "$1"; }
	_ui_prompt_prefix() { printf '[ ?? ] %s ' "$1"; }
	_ui_banner() { :; }
	_ui_trail() { :; }
	_ui_phase() { _ui_log_info "$1"; }
	_ui_dim() { printf '%s\n' "$1"; }
	_ui_kv() { printf '%s: %s\n' "$1" "$2"; }
	_ui_prompt_box() { _ui_prompt_prefix "$1${2:+ $2}"; }
	_ui_footer() { _ui_log_success "$2"; }
fi

log_info() { _ui_log_info "$1"; }
log_success() { _ui_log_success "$1"; }
log_warn() { _ui_log_warn "$1"; }
log_error() { _ui_log_error "$1"; }

ui_banner() { _ui_banner "$@"; }
ui_trail() { _ui_trail "$@"; }
ui_phase() { _ui_phase "$@"; }
ui_dim() { _ui_dim "$@"; }
ui_kv() { _ui_kv "$@"; }
ui_prompt_box() { _ui_prompt_box "$@"; }
ui_footer() { _ui_footer "$@"; }

# Non-interactive mode: set DOTFILES_YES=1 or pass --yes to install/update.
# Prompts then accept their default without reading stdin.
dotfiles_noninteractive() {
	[[ "${DOTFILES_YES:-0}" == "1" ]] || [[ "${DOTFILES_NONINTERACTIVE:-0}" == "1" ]] || [[ ! -t 0 ]]
}

# Raw single-key menus activate ONLY on an interactive TTY with the pills renderer.
ui_can_use_raw_keys() {
	[[ -t 0 && -t 2 && "${UI_STYLE:-plain}" == "pills" ]] && ! dotfiles_noninteractive && declare -F _ui_select_menu >/dev/null
}

ui_select_menu() { _ui_select_menu "$@"; }
ui_multiselect_menu() { _ui_multiselect_menu "$@"; }
ui_confirm_menu() { _ui_confirm_menu "$@"; }

get_input() {
	local result
	_ui_prompt_prefix "$1" >&2
	if dotfiles_noninteractive; then
		printf "(noninteractive)\n" >&2
		echo ""
		return 0
	fi
	read -r result || return 130
	echo "$result"
}

get_box_input() {
	local question="$1" hint="${2:-}" result
	ui_prompt_box "$question" "$hint" >&2
	if dotfiles_noninteractive; then
		printf "(noninteractive)\n" >&2
		echo ""
		return 0
	fi
	read -r result || return 130
	echo "$result"
}

# Ask a yes/no question, yay-style: the default choice is shown capitalised in
# the hint (e.g. [Y/n]) and hitting Enter with no input selects it.
# Usage: prompt_confirmation <question> [default]
#   default: 'y' (the default when omitted) or 'n'.
prompt_confirmation() {
    local question="$1"
    local default="${2:-y}"
    local hint answer
    if [[ "${default,,}" == "n" ]]; then
        default="n"; hint="[y/N]"
    else
        default="y"; hint="[Y/n]"
    fi
    while true; do
        answer=$(get_input "$question $hint") || {
            # Script callers use status 1 for "no". EOF cancels the setup.
            [[ $- == *i* ]] && return 130
            exit 130
        }
        [[ -z "$answer" ]] && answer="$default"
        case $answer in
            Y|y|Yes|yes) return 0;;
            N|n|No|no) return 1;;
            *) log_warn "Enter y or n, or press Enter for the default." >&2;;
        esac
    done
}

# Back-navigable yes/no confirmation.
# Usage: prompt_confirmation_nav <allow_back:0|1> <question> [default] [yes_label] [no_label] [back_label]
# Returns: 0=yes, 1=no, 2=back (when allow_back=1), 130=EOF/cancel.
prompt_confirmation_nav() {
    local allow_back="$1" question="$2" default="${3:-y}"
    local yes_label="${4:-Yes}" no_label="${5:-No}" back_label="${6:-← Back}"
    if ui_can_use_raw_keys && declare -F _ui_confirm_menu >/dev/null; then
        local rc=0
        _ui_confirm_menu "$allow_back" "$question" "$default" "$yes_label" "$no_label" "$back_label" || rc=$?
        if (( rc != 3 )); then return "$rc"; fi
    fi
    local hint answer
    if [[ "${default,,}" == "n" ]]; then
        default="n"; hint="[y/N]"
    else
        default="y"; hint="[Y/n]"
    fi
    if [[ "$allow_back" == "1" ]]; then
        hint="$hint  (b = back)"
    fi
    while true; do
        answer=$(get_box_input "$question" "$hint") || return 130
        [[ -z "$answer" ]] && answer="$default"
        case "${answer,,}" in
            y|yes) return 0 ;;
            n|no) return 1 ;;
            b|back)
                if [[ "$allow_back" == "1" ]]; then return 2; fi
                log_warn "Enter y or n, or press Enter for the default." >&2 ;;
            *) log_warn "Enter y or n, or press Enter for the default." >&2 ;;
        esac
    done
}

# Prompt a multi-choice question, re-asking until the answer matches one of the
# given choices (by full word or first letter, case-insensitive). Echoes the
# matched choice lowercased to stdout; prompts and warnings go to stderr so the
# result can be captured via command substitution.
#
# The first choice is the default: shown UPPERCASED in the hint (e.g. [ALL/some/no])
# and selected when the user hits Enter with no input.
# Usage: answer=$(prompt_choice 'Install git tools?' All Some No)
prompt_choice() {
    local question="$1"; shift
    local choices=("$@")
    local default="${choices[0]}"
    local labels=() choice c lc
    for c in "${choices[@]}"; do
        if [[ "${c,,}" == "${default,,}" ]]; then
            labels+=("${c^^}")
        else
            labels+=("${c,,}")
        fi
    done
    local labels_joined
    labels_joined=$(IFS=/; echo "${labels[*]}")
    while true; do
        choice=$(get_input "$question [$labels_joined]") || return "$?"
        if [[ -z "$choice" ]]; then
            echo "${default,,}"
            return 0
        fi
        choice=${choice,,}
        for c in "${choices[@]}"; do
            lc=${c,,}
            if [[ "$choice" == "$lc" || "$choice" == "${lc:0:1}" ]]; then
                echo "$lc"
                return 0
            fi
        done
        log_warn "Please answer one of: $labels_joined" >&2
    done
}

# Back-navigable multi-choice prompt.
# Matches exact word, 1-based index (when >2 choices), or unambiguous prefix/first letter.
# Usage: answer=$(prompt_choice_nav <allow_back:0|1> <question> Choice1 Choice2 ...)
# Each Choice may optionally carry a "|description" suffix for interactive menus.
# Returns: 0=matched (echoed lowercased to stdout), 2=back (when allow_back=1), 130=EOF.
prompt_choice_nav() {
    local allow_back="$1" question="$2"
    shift 2
    local raw_choices=("$@")
    if ui_can_use_raw_keys; then
        local rc=0 out
        out=$(_ui_select_menu "$allow_back" "$question" "$question" "${raw_choices[@]}") || rc=$?
        if (( rc != 3 )); then
            [[ -n "$out" ]] && printf '%s\n' "$out"
            return "$rc"
        fi
    fi
    local choices=() item
    for item in "${raw_choices[@]}"; do
        choices+=("${item%%|*}")
    done
    local default="${choices[0]}"
    local labels=() choice c lc hint
    for c in "${choices[@]}"; do
        if [[ "${c,,}" == "${default,,}" ]]; then
            labels+=("${c^^}")
        else
            labels+=("${c,,}")
        fi
    done
    local labels_joined
    labels_joined=$(IFS=/; echo "${labels[*]}")
    hint="[$labels_joined]"
    if [[ "$allow_back" == "1" ]]; then
        hint="$hint  (b = back)"
    fi
    while true; do
        choice=$(get_box_input "$question" "$hint") || return 130
        if [[ -z "$choice" ]]; then
            echo "${default,,}"
            return 0
        fi
        choice=${choice,,}
        if [[ "$allow_back" == "1" && ( "$choice" == "b" || "$choice" == "back" ) ]]; then
            return 2
        fi
        # Exact match first.
        for c in "${choices[@]}"; do
            lc=${c,,}
            if [[ "$choice" == "$lc" ]]; then
                echo "$lc"
                return 0
            fi
        done
        # Numeric index match (1..N).
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#choices[@]} )); then
            lc="${choices[$((choice - 1))]}"
            echo "${lc,,}"
            return 0
        fi
        # Unambiguous prefix / first-letter match.
        local matches=()
        for c in "${choices[@]}"; do
            lc=${c,,}
            if [[ "$lc" == "$choice"* ]]; then
                matches+=("$lc")
            fi
        done
        if (( ${#matches[@]} == 1 )); then
            echo "${matches[0]}"
            return 0
        fi
        log_warn "Please answer one of: $labels_joined" >&2
    done
}

# ---------------------------------------------------------------------------
# Remembered install answers
#
# Optional bundles (kubernetes, clipboard, docker, git tools, …) store the
# user's choice under $DOTFILES/cache/install-answers so re-running
# ./install or ./update does not re-prompt. `./install --forget-answers`
# clears the file and forces every prompt again.
# Format: one KEY=value line per answer (value is lowercase yes/no or choice).
# ---------------------------------------------------------------------------

install_answers_path() {
    echo "${DOTFILES_ANSWERS_FILE:-${DOTFILES}/cache/install-answers}"
}

clear_install_answers() {
    local f
    f=$(install_answers_path)
    if [[ -f "$f" ]]; then
        rm -f "$f"
        log_info "Cleared remembered install answers ($f)"
    else
        log_info 'No remembered install answers to clear'
    fi
}

# Echo the stored value for KEY, or return 1 if unset.
get_install_answer() {
    local key="$1" f line
    f=$(install_answers_path)
    [[ -f "$f" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" == "$key="* ]] || continue
        echo "${line#*=}"
        return 0
    done < "$f"
    return 1
}

# Persist KEY=VALUE, replacing any previous value for KEY.
set_install_answer() {
    local key="$1" value="$2" f tmp dir
    f=$(install_answers_path)
    dir=$(dirname "$f")
    mkdir -p "$dir"
    tmp=$(mktemp "${dir}/.install-answers.XXXXXX")
    if [[ -f "$f" ]]; then
        # Drop any existing line for this key (exact match on key=).
        grep -v "^${key}=" "$f" > "$tmp" || true
    fi
    printf '%s=%s\n' "$key" "$value" >> "$tmp"
    mv "$tmp" "$f"
}

# Like prompt_confirmation, but caches the answer under KEY.
# Usage: remembered_confirmation <key> <question> [default]
remembered_confirmation() {
    local key="$1" question="$2" default="${3:-y}"
    local stored
    if stored=$(get_install_answer "$key"); then
        case "${stored,,}" in
            y|yes)
                log_info "Using remembered answer for \`$key\`: yes"
                return 0
                ;;
            n|no)
                log_info "Using remembered answer for \`$key\`: no"
                return 1
                ;;
        esac
    fi
    local answer=no
    prompt_confirmation "$question" "$default" && answer=yes
    # Only cache answers a person gave; a later interactive run asks again.
    dotfiles_noninteractive || set_install_answer "$key" "$answer"
    [[ "$answer" == yes ]]
}

# Like prompt_choice, but caches the answer under KEY.
# Usage: answer=$(remembered_choice <key> <question> Choice1 Choice2 ...)
remembered_choice() {
    local key="$1" question="$2"
    shift 2
    local choices=("$@")
    local stored c lc choice
    if stored=$(get_install_answer "$key"); then
        stored=${stored,,}
        for c in "${choices[@]}"; do
            lc=${c,,}
            if [[ "$stored" == "$lc" ]]; then
                log_info "Using remembered answer for \`$key\`: $stored" >&2
                echo "$stored"
                return 0
            fi
        done
        # Stale/invalid cached value — fall through and re-prompt.
        log_warn "Ignoring invalid remembered answer for \`$key\`: $stored" >&2
    fi
    choice=$(prompt_choice "$question" "${choices[@]}") || return "$?"
    dotfiles_noninteractive || set_install_answer "$key" "$choice"
    echo "$choice"
}

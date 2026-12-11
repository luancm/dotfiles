#!/usr/bin/env bash
# Direction 1 Bash renderer: λ Editorial + tmux-style Catppuccin pills.

# ---------------------------------------------------------------------------
# Layout width & box-drawing helpers
# ---------------------------------------------------------------------------

_UI_TERM_ROWS=0
_UI_TERM_COLS=0
_UI_LAYOUT_W=76
_UI_CONTENT_W=74
_UI_BOX_W=74
_UI_INNER_W=72

_ui_term_size() {
    local sz='' r=0 c=0
    if [[ -t 0 ]]; then
        sz="$(stty size 2>/dev/null || true)"
    elif [[ -t 2 ]]; then
        sz="$(stty size <&2 2>/dev/null || true)"
    fi
    if [[ "$sz" =~ ^([0-9]+)[[:space:]]+([0-9]+)$ ]]; then
        r="${BASH_REMATCH[1]}"
        c="${BASH_REMATCH[2]}"
    fi
    _UI_TERM_ROWS="$r"
    if (( c > 20 )); then
        _UI_TERM_COLS="$c"
    elif [[ "${COLUMNS:-}" =~ ^[0-9]+$ ]] && (( ${COLUMNS:-0} > 20 )); then
        _UI_TERM_COLS="${COLUMNS}"
    else
        _UI_TERM_COLS=0
    fi
}

_ui_layout_width() {
    _ui_term_size
    if (( _UI_TERM_COLS > 0 )); then
        _UI_LAYOUT_W=$(( _UI_TERM_COLS - 2 ))
        if (( _UI_LAYOUT_W < 56 )); then _UI_LAYOUT_W=56; fi
        if (( _UI_LAYOUT_W > 84 )); then _UI_LAYOUT_W=84; fi
    else
        _UI_LAYOUT_W=76
    fi
    _UI_CONTENT_W=$(( _UI_LAYOUT_W - 2 ))
    _UI_BOX_W="$_UI_CONTENT_W"
    if (( _UI_TERM_COLS > 0 && _UI_TERM_COLS - 3 < _UI_BOX_W )); then
        _UI_BOX_W=$(( _UI_TERM_COLS - 3 ))
        if (( _UI_BOX_W < 32 )); then _UI_BOX_W=32; fi
    fi
    _UI_INNER_W=$(( _UI_BOX_W - 2 ))
}

_ui_repeat_char() {
    local char="$1" count="$2" out=''
    if (( count > 0 )); then
        printf -v out '%*s' "$count" ''
        out="${out// /$char}"
    fi
    printf '%s' "$out"
}

_ui_rule() {
    local color="${1:-surface1}" width="${2:-$_UI_CONTENT_W}"
    printf '  %s%s%s\n' "$(ui_fg "$color")" "$(_ui_repeat_char '─' "$width")" "$UI_RESET"
}

_ui_pill_pad() {
    if (( UI_COLOR && UI_POWERLINE )); then
        printf '4'
    else
        printf '2'
    fi
}

_ui_rail() {
    local color="${1:-surface1}"
    printf '%s│%s' "$(ui_fg "$color")" "$UI_RESET"
}

_ui_log_info() {
    printf '  %s  %s•%s %s%s%s\n' \
        "$(_ui_rail)" "$(ui_fg blue)" "$UI_RESET" "$(ui_fg text)" "$1" "$UI_RESET"
}

_ui_log_success() {
    printf '  %s  %s%s✓%s %s%s%s\n' \
        "$(_ui_rail)" "$UI_BOLD" "$(ui_fg green)" "$UI_RESET" "$(ui_fg text)" "$1" "$UI_RESET"
}

_ui_log_warn() {
    printf '  %s  %s%s!%s %s%s%s\n' \
        "$(_ui_rail yellow)" "$UI_BOLD" "$(ui_fg yellow)" "$UI_RESET" "$(ui_fg yellow)" "$1" "$UI_RESET"
}

_ui_log_error() {
    printf '  %s  %s%s✗%s %s%s%s\n\n' \
        "$(_ui_rail red)" "$UI_BOLD" "$(ui_fg red)" "$UI_RESET" "$(ui_fg red)" "$1" "$UI_RESET"
}

_ui_prompt_prefix() {
    printf '  %s%s?%s %s%s%s ' \
        "$UI_BOLD" "$(ui_fg peach)" "$UI_RESET" "$(ui_fg text)" "$1" "$UI_RESET"
}

# Usage: ui_banner <app> [accent] [token ...]
# Tokens:
#   title:<text>    bold plain text next to the λ <app> pill
#   role:<name>     blue context pill "role: <name>"
#   id:<identity>   teal context pill ("work" / "personal"; skips "unknown")
#   os:<name>       subtle surface0 pill ("macOS" / "Linux")
#   +private        lavender pill
#   preview         yellow pill
#   flavor:<name>   surface0/mauve pill
#   mode:<name>     surface0/subtext0 (or yellow for mode:check)
_ui_banner() {
    local app="${1:-dotfiles}" accent="${2:-mauve}"
    shift $(( $# >= 2 ? 2 : $# ))
    _ui_layout_width
    local pill_pad
    pill_pad="$(_ui_pill_pad)"

    local title='' item bg fg label is_bold
    local right='' right_vis=0 pill_str p_vis
    for item in "$@"; do
        case "$item" in
            title:*)
                title="${item#title:}"
                continue ;;
            id:unknown|id:|role:)
                continue ;;
            role:*)
                bg='blue'; fg='crust'; label="role: ${item#role:}"; is_bold=1 ;;
            id:*)
                bg='teal'; fg='crust'; label="${item#id:}"; is_bold=1 ;;
            os:*)
                bg='surface0'; fg='subtext0'; label="${item#os:}"; is_bold=0 ;;
            +private)
                bg='lavender'; fg='crust'; label='+private'; is_bold=1 ;;
            preview)
                bg='yellow'; fg='crust'; label='preview'; is_bold=1 ;;
            mode:check)
                bg='yellow'; fg='crust'; label='check'; is_bold=1 ;;
            flavor:*)
                bg='surface0'; fg='mauve'; label="${item#flavor:}"; is_bold=0 ;;
            mode:*)
                bg='surface0'; fg='subtext0'; label="${item#mode:}"; is_bold=0 ;;
            *)
                bg='surface0'; fg='text'; label="$item"; is_bold=0 ;;
        esac
        pill_str="$(ui_pill "$bg" "$fg" "$label" "$is_bold")"
        p_vis=$(( ${#label} + pill_pad ))
        if [[ -n "$right" ]]; then
            right+=" $pill_str"
            right_vis=$(( right_vis + 1 + p_vis ))
        else
            right="$pill_str"
            right_vis="$p_vis"
        fi
    done

    local left_label="λ $app"
    local left left_vis
    left="$(ui_pill "$accent" crust "$left_label" 1)"
    left_vis=$(( ${#left_label} + pill_pad ))
    if [[ -n "$title" ]]; then
        left+="  ${UI_BOLD}$(ui_fg text)${title}${UI_RESET}"
        left_vis=$(( left_vis + 2 + ${#title} ))
    fi

    printf '\n'
    if [[ -n "$right" ]]; then
        local gap=$(( _UI_CONTENT_W - left_vis - right_vis ))
        if (( gap >= 2 )); then
            local pad=''
            printf -v pad '%*s' "$gap" ''
            printf '  %s%s%s\n' "$left" "$pad" "$right"
        else
            printf '  %s\n  %s\n' "$left" "$right"
        fi
    else
        printf '  %s\n' "$left"
    fi
    _ui_rule surface1 "$_UI_CONTENT_W"
}

# Usage: ui_trail <current_1based> <step1> <step2> ...
_ui_trail() {
    local current="$1"; shift
    local steps=("$@") i=0 out='  ' sep step
    sep="  $(ui_fg overlay0)›${UI_RESET}  "
    for step in "${steps[@]}"; do
        i=$((i + 1))
        if (( i > 1 )); then out+="$sep"; fi
        if (( i < current )); then
            out+="$(ui_fg green)✓ ${step}${UI_RESET}"
        elif (( i == current )); then
            out+="${UI_BOLD}$(ui_fg mauve)${step}${UI_RESET}"
        else
            out+="$(ui_fg overlay0)${step}${UI_RESET}"
        fi
    done
    printf '\n%s\n' "$out"
}

# Usage: ui_phase <title> [color] [detail]
_ui_phase() {
    local title="$1" color="${2:-blue}" detail="${3:-}"
    _ui_layout_width
    local left left_vis
    left="${UI_BOLD}$(ui_fg "$color")◆${UI_RESET} ${UI_BOLD}$(ui_fg text)${title}${UI_RESET}"
    left_vis=$(( 2 + ${#title} ))
    if [[ -n "$detail" ]]; then
        local right right_vis gap pad=''
        right="$(ui_fg overlay1)${detail}${UI_RESET}"
        right_vis=${#detail}
        gap=$(( _UI_CONTENT_W - left_vis - right_vis ))
        if (( gap >= 2 )); then
            printf -v pad '%*s' "$gap" ''
            printf '\n  %s%s%s\n' "$left" "$pad" "$right"
        else
            printf '\n  %s  %s\n' "$left" "$right"
        fi
    else
        printf '\n  %s\n' "$left"
    fi
}

_ui_dim() {
    printf '  %s  %s%s%s\n' "$(_ui_rail)" "$(ui_fg subtext0)" "$1" "$UI_RESET"
}

_ui_kv() {
    local key="$1" val="$2" accent="${3:-}" label_width="${4:-22}"
    local vcolor='text' vbold=''
    if [[ -n "$accent" ]]; then
        vcolor="$accent"
        vbold="$UI_BOLD"
    fi
    printf '  %s  %s%-*s%s %s%s%s%s\n' \
        "$(_ui_rail)" "$(ui_fg overlay1)" "$label_width" "${key}:" "$UI_RESET" \
        "$vbold" "$(ui_fg "$vcolor")" "$val" "$UI_RESET"
}

# Truncate $1 to at most $2 characters (appending ellipsis when truncated).
_ui_truncate() {
    local text="$1" max="$2"
    if (( max <= 0 )); then
        printf ''
    elif (( ${#text} <= max )); then
        printf '%s' "$text"
    elif (( max <= 1 )); then
        printf '…'
    else
        printf '%s…' "${text:0:$((max - 1))}"
    fi
}

# Usage: ui_prompt_box <question> [hint]
_ui_prompt_box() {
    local question="$1" hint="${2:-}"
    _ui_layout_width
    local p_surf1 p_text p_sub p_peach pill_pad qbadge qbadge_vis
    p_surf1="$(ui_fg surface1)"
    p_text="$(ui_fg text)"
    p_sub="$(ui_fg subtext0)"
    p_peach="$(ui_fg peach)"
    pill_pad="$(_ui_pill_pad)"
    qbadge="$(ui_pill peach crust '?' 1)"
    qbadge_vis=$(( 1 + pill_pad ))

    local bar
    bar="$(_ui_repeat_char '─' "$_UI_INNER_W")"
    printf '\n  %s╭%s╮%s\n' "$p_surf1" "$bar" "$UI_RESET"

    local q_max=$(( _UI_INNER_W - qbadge_vis - 3 ))
    local q_trunc pad='' pad_n
    q_trunc="$(_ui_truncate "$question" "$q_max")"
    pad_n=$(( _UI_INNER_W - 1 - qbadge_vis - 1 - ${#q_trunc} ))
    (( pad_n > 0 )) && printf -v pad '%*s' "$pad_n" ''
    printf '  %s│%s %s %s%s%s%s%s%s│%s\n' \
        "$p_surf1" "$UI_RESET" "$qbadge" "$UI_BOLD" "$p_text" "$q_trunc" "$UI_RESET" "$pad" "$p_surf1" "$UI_RESET"

    if [[ -n "$hint" ]]; then
        local h_indent=$(( qbadge_vis + 2 ))
        local h_max=$(( _UI_INNER_W - h_indent - 1 ))
        local h_trunc h_pad='' h_indent_sp='' h_pad_n
        h_trunc="$(_ui_truncate "$hint" "$h_max")"
        printf -v h_indent_sp '%*s' "$h_indent" ''
        h_pad_n=$(( _UI_INNER_W - h_indent - ${#h_trunc} ))
        (( h_pad_n > 0 )) && printf -v h_pad '%*s' "$h_pad_n" ''
        printf '  %s│%s%s%s%s%s%s%s│%s\n' \
            "$p_surf1" "$UI_RESET" "$h_indent_sp" "$p_sub" "$h_trunc" "$UI_RESET" "$h_pad" "$p_surf1" "$UI_RESET"
    fi

    printf '  %s╰%s╯%s\n' "$p_surf1" "$bar" "$UI_RESET"
    printf '  %s%s❯%s ' "$UI_BOLD" "$p_peach" "$UI_RESET"
}

# Usage: ui_footer <badge_label> <message> [pill1 ...]
_ui_footer() {
    local label="$1" message="$2"
    shift $(( $# >= 2 ? 2 : $# ))
    _ui_layout_width
    local pill_pad
    pill_pad="$(_ui_pill_pad)"

    local left left_vis
    left="${UI_BOLD}$(ui_fg mauve)λ${UI_RESET} $(ui_fg text)${message}${UI_RESET}"
    left_vis=$(( 2 + ${#message} ))

    local right right_vis extra p_str p_vis
    right="$(ui_pill green crust "$label" 1)"
    right_vis=$(( ${#label} + pill_pad ))
    for extra in "$@"; do
        p_str="$(ui_pill surface0 subtext0 "$extra" 0)"
        p_vis=$(( ${#extra} + pill_pad ))
        right+=" $p_str"
        right_vis=$(( right_vis + 1 + p_vis ))
    done

    printf '\n'
    _ui_rule surface1 "$_UI_CONTENT_W"
    local gap=$(( _UI_CONTENT_W - left_vis - right_vis ))
    if (( gap >= 2 )); then
        local pad=''
        printf -v pad '%*s' "$gap" ''
        printf '  %s%s%s\n\n' "$left" "$pad" "$right"
    else
        printf '  %s\n  %s\n\n' "$left" "$right"
    fi
}

# ---------------------------------------------------------------------------
# Interactive keyboard menus (zero external dependencies; stderr-only UI)
# ---------------------------------------------------------------------------

_UI_SAVED_STTY=''
_UI_RAW_ACTIVE=0
_UI_PREV_TRAP_INT=''
_UI_PREV_TRAP_TERM=''
_UI_PREV_TRAP_HUP=''
_UI_KEY=''

_ui_raw_cleanup() {
    if (( _UI_RAW_ACTIVE )); then
        _UI_RAW_ACTIVE=0
        if [[ -n "$_UI_SAVED_STTY" ]]; then
            stty "$_UI_SAVED_STTY" 2>/dev/null || true
            _UI_SAVED_STTY=''
        fi
        printf '\033[?25h' >&2
    fi
}

_ui_raw_on_signal() {
    _ui_raw_cleanup
    exit 130
}

_ui_raw_enter() {
    _UI_SAVED_STTY="$(stty -g 2>/dev/null)" || return 1
    _UI_PREV_TRAP_INT="$(trap -p INT)"
    _UI_PREV_TRAP_TERM="$(trap -p TERM)"
    _UI_PREV_TRAP_HUP="$(trap -p HUP)"
    _UI_RAW_ACTIVE=1
    trap '_ui_raw_on_signal' INT TERM HUP
    stty -echo -icanon -isig min 1 time 0 2>/dev/null || {
        _ui_raw_leave
        return 1
    }
    printf '\033[?25l' >&2
}

_ui_raw_leave() {
    _ui_raw_cleanup
    if [[ -n "$_UI_PREV_TRAP_INT" ]]; then eval "$_UI_PREV_TRAP_INT"; else trap - INT; fi
    if [[ -n "$_UI_PREV_TRAP_TERM" ]]; then eval "$_UI_PREV_TRAP_TERM"; else trap - TERM; fi
    if [[ -n "$_UI_PREV_TRAP_HUP" ]]; then eval "$_UI_PREV_TRAP_HUP"; else trap - HUP; fi
}

# Decode one raw keystroke from stdin into _UI_KEY without spawning subshells.
# Values: UP DOWN LEFT RIGHT ENTER SPACE BACK TOGGLE_ALL YES NO QUIT ESC OTHER:<ch>
_ui_read_key() {
    local ch='' ch2='' ch3='' drain='' rc=0
    _UI_KEY=''
    IFS= read -r -n 1 ch || rc=$?
    if (( rc != 0 )); then
        _UI_KEY='QUIT'
        return 0
    fi
    if [[ -z "$ch" || "$ch" == $'\r' || "$ch" == $'\n' ]]; then
        _UI_KEY='ENTER'
        return 0
    fi
    case "$ch" in
        ' ') _UI_KEY='SPACE' ;;
        $'\x03'|$'\x04'|q|Q) _UI_KEY='QUIT' ;;
        k) _UI_KEY='UP' ;;
        j) _UI_KEY='DOWN' ;;
        h) _UI_KEY='LEFT' ;;
        l) _UI_KEY='RIGHT' ;;
        b|B) _UI_KEY='BACK' ;;
        a|A) _UI_KEY='TOGGLE_ALL' ;;
        y|Y) _UI_KEY='YES' ;;
        n|N) _UI_KEY='NO' ;;
        $'\x1b')
            if IFS= read -r -t 0.05 -n 1 ch2; then
                if [[ "$ch2" == '[' || "$ch2" == 'O' ]]; then
                    if IFS= read -r -t 0.05 -n 1 ch3; then
                        case "$ch3" in
                            A) _UI_KEY='UP'; return 0 ;;
                            B) _UI_KEY='DOWN'; return 0 ;;
                            C) _UI_KEY='RIGHT'; return 0 ;;
                            D) _UI_KEY='LEFT'; return 0 ;;
                        esac
                        # Drain any extended CSI sequence (e.g. ESC [ 1 ; 5 A or ESC [ 3 ~).
                        if [[ "$ch2" == '[' && "$ch3" =~ [0-9\;?] ]]; then
                            while IFS= read -r -t 0.02 -n 1 drain; do
                                [[ "$drain" =~ [A-Za-z~] ]] && break
                            done
                        fi
                    fi
                fi
            fi
            _UI_KEY='ESC'
            ;;
        *) _UI_KEY="OTHER:$ch" ;;
    esac
}

# Emit one right-padded row inside a rounded box to stderr.
# Usage: _ui_box_row_err <vis_len> <formatted_content>
_ui_box_row_err() {
    local vis_len="$1" content="$2" pad_n pad=''
    pad_n=$(( _UI_INNER_W - vis_len ))
    if (( pad_n > 0 )); then
        printf -v pad '%*s' "$pad_n" ''
    fi
    printf '\033[2K  %s│%s%s%s%s│%s\n' \
        "$_UI_C_SURF1" "$UI_RESET" "$content" "$pad" "$_UI_C_SURF1" "$UI_RESET" >&2
}

# Usage: choice=$(_ui_select_menu <allow_back:0|1> <title> <summary_label> <item1> [<item2> ...])
# Each item is:
#   "value"
#   "value|description"
#   "value|description|shell_detail|home_detail|system_detail" (renders live 3-line detail card)
# Echoes lowercased value on stdout.
# Returns: 0=selected, 2=back (when allow_back=1), 130=cancel/EOF.
_ui_select_menu() {
    local allow_back="$1" title="$2" summary_label="$3"
    shift 3
    local raw_items=("$@")
    local count=${#raw_items[@]}
    (( count > 0 )) || return 1

    local vals=() descs=() shells=() homes=() systems=()
    local item rest val desc d_shell d_home d_sys max_len=0 has_detail=0
    for item in "${raw_items[@]}"; do
        val="$item"; desc=''; d_shell=''; d_home=''; d_sys=''
        if [[ "$item" == *"|"* ]]; then
            val="${item%%|*}"
            rest="${item#*|}"
            if [[ "$rest" == *"|"* ]]; then
                desc="${rest%%|*}"
                rest="${rest#*|}"
                d_shell="${rest%%|*}"
                if [[ "$rest" == *"|"* ]]; then
                    rest="${rest#*|}"
                    d_home="${rest%%|*}"
                    if [[ "$rest" == *"|"* ]]; then
                        d_sys="${rest#*|}"
                    fi
                fi
                has_detail=1
            else
                desc="$rest"
            fi
        fi
        vals+=("$val")
        descs+=("$desc")
        shells+=("$d_shell")
        homes+=("$d_home")
        systems+=("$d_sys")
        if (( ${#val} > max_len )); then max_len=${#val}; fi
    done

    _ui_layout_width
    local pill_pad
    pill_pad="$(_ui_pill_pad)"
    local _UI_C_SURF1 p_peach p_mauve p_text p_sub p_ov0 p_ov1 p_green rail qbadge qbadge_vis
    _UI_C_SURF1="$(ui_fg surface1)"
    p_peach="$(ui_fg peach)"
    p_mauve="$(ui_fg mauve)"
    p_text="$(ui_fg text)"
    p_sub="$(ui_fg subtext0)"
    p_ov0="$(ui_fg overlay0)"
    p_ov1="$(ui_fg overlay1)"
    p_green="$(ui_fg green)"
    rail="$(_ui_rail)"
    qbadge="$(ui_pill peach crust '?' 1)"
    qbadge_vis=$(( 1 + pill_pad ))

    local hint='↑/↓ · Enter'
    if [[ "$allow_back" == "1" ]]; then
        hint+=' · ← back'
    fi
    local bar
    bar="$(_ui_repeat_char '─' "$_UI_INNER_W")"

    _ui_raw_enter || return 3

    local idx=0 drawn=0
    # Top(1) + Header(1) + Spacer(1) + Options(count) + [Divider(1)+Detail(3)] + Bottom(1)
    local total_lines=$(( count + 4 ))
    if (( has_detail )); then
        total_lines=$(( total_lines + 4 ))
    fi

    # Align unselected text with the pill text:
    # powerline (pill_pad=4): selected prefix " ❯  " = 5, suffix " " = 2 -> col width = max_len + 7
    # non-powerline (pill_pad=2): selected prefix " ❯  " = 4, suffix " " = 1 -> col width = max_len + 5
    local lead_unselected=4 trail_unselected=1
    if (( pill_pad == 4 )); then
        lead_unselected=5
        trail_unselected=2
    fi
    local val_col_w=$(( 3 + max_len + pill_pad ))

    _ui_select_draw() {
        if (( drawn )); then
            printf '\033[%dA\r' "$total_lines" >&2
        fi
        printf '\033[2K  %s╭%s╮%s\n' "$_UI_C_SURF1" "$bar" "$UI_RESET" >&2

        # Header row: qbadge + title (left), hint (right)
        local h_title_max=$(( _UI_INNER_W - qbadge_vis - 4 ))
        local h_title h_left h_left_vis h_gap h_pad='' h_row h_vis
        h_title="$(_ui_truncate "$title" "$h_title_max")"
        h_left=" ${qbadge} ${UI_BOLD}${p_text}${h_title}${UI_RESET}"
        h_left_vis=$(( 1 + qbadge_vis + 1 + ${#h_title} ))
        h_gap=$(( _UI_INNER_W - h_left_vis - ${#hint} - 1 ))
        if (( h_gap >= 2 )); then
            printf -v h_pad '%*s' "$h_gap" ''
            h_row="${h_left}${h_pad}${p_ov0}${hint}${UI_RESET}"
            h_vis=$(( h_left_vis + h_gap + ${#hint} ))
        else
            h_row="$h_left"
            h_vis="$h_left_vis"
        fi
        _ui_box_row_err "$h_vis" "$h_row"

        # Spacer row
        _ui_box_row_err 0 ''

        local i avail_desc desc_trunc row_str row_vis pad_spaces='' unsel_lead=''
        printf -v unsel_lead '%*s' "$lead_unselected" ''
        avail_desc=$(( _UI_INNER_W - val_col_w - 3 ))

        for (( i = 0; i < count; i++ )); do
            val="${vals[$i]}"
            desc="${descs[$i]}"
            desc_trunc=''
            if [[ -n "$desc" ]] && (( avail_desc > 4 )); then
                desc_trunc="$(_ui_truncate "$desc" "$avail_desc")"
            fi
            pad_spaces=''
            if (( i == idx )); then
                local pill_txt
                pill_txt="$(ui_pill mauve crust "$val" 1)"
                if (( ${#val} < max_len )); then
                    printf -v pad_spaces '%*s' $(( max_len - ${#val} )) ''
                fi
                row_str=" ${UI_BOLD}${p_peach}❯${UI_RESET} ${pill_txt}${pad_spaces}"
                row_vis="$val_col_w"
                if [[ -n "$desc_trunc" ]]; then
                    row_str+="  ${p_text}${desc_trunc}${UI_RESET}"
                    row_vis=$(( row_vis + 2 + ${#desc_trunc} ))
                fi
            else
                local trailing=$(( max_len - ${#val} + trail_unselected ))
                if (( trailing > 0 )); then
                    printf -v pad_spaces '%*s' "$trailing" ''
                fi
                row_str="${unsel_lead}${p_text}${val}${UI_RESET}${pad_spaces}"
                row_vis="$val_col_w"
                if [[ -n "$desc_trunc" ]]; then
                    row_str+="  ${p_sub}${desc_trunc}${UI_RESET}"
                    row_vis=$(( row_vis + 2 + ${#desc_trunc} ))
                fi
            fi
            _ui_box_row_err "$row_vis" "$row_str"
        done

        if (( has_detail )); then
            printf '\033[2K  %s├%s┤%s\n' "$_UI_C_SURF1" "$bar" "$UI_RESET" >&2
            local d_avail=$(( _UI_INNER_W - 12 ))
            local d_val
            d_val="$(_ui_truncate "${shells[$idx]}" "$d_avail")"
            _ui_box_row_err $(( 11 + ${#d_val} )) \
                "  ${p_ov1}shell    ${UI_RESET}${p_text}${d_val}${UI_RESET}"
            d_val="$(_ui_truncate "${homes[$idx]}" "$d_avail")"
            _ui_box_row_err $(( 11 + ${#d_val} )) \
                "  ${p_ov1}\$HOME    ${UI_RESET}${p_sub}${d_val}${UI_RESET}"
            d_val="$(_ui_truncate "${systems[$idx]}" "$d_avail")"
            _ui_box_row_err $(( 11 + ${#d_val} )) \
                "  ${p_ov1}system   ${UI_RESET}${p_sub}${d_val}${UI_RESET}"
        fi

        printf '\033[2K  %s╰%s╯%s\n' "$_UI_C_SURF1" "$bar" "$UI_RESET" >&2
        drawn=1
    }

    _ui_select_draw
    while true; do
        _ui_read_key
        case "$_UI_KEY" in
            UP)
                idx=$(( (idx - 1 + count) % count ))
                _ui_select_draw
                ;;
            DOWN)
                idx=$(( (idx + 1) % count ))
                _ui_select_draw
                ;;
            LEFT|BACK)
                if [[ "$allow_back" == "1" ]]; then
                    printf '\033[%dA\r\033[J' "$total_lines" >&2
                    _ui_raw_leave
                    return 2
                fi
                ;;
            ENTER)
                local chosen="${vals[$idx]}"
                printf '\033[%dA\r\033[J' "$total_lines" >&2
                printf '  %s  %s%s✓%s %s%s:%s %s%s%s%s\n' \
                    "$rail" "$UI_BOLD" "$p_green" "$UI_RESET" \
                    "$p_sub" "$summary_label" "$UI_RESET" \
                    "$UI_BOLD" "$p_mauve" "$chosen" "$UI_RESET" >&2
                _ui_raw_leave
                printf '%s\n' "${chosen,,}"
                return 0
                ;;
            QUIT)
                _ui_raw_leave
                return 130
                ;;
        esac
    done
}

# Usage: selected=$(_ui_multiselect_menu [--review] <allow_back:0|1> <allow_empty:0|1> <title> <summary_label> <item1> [<item2> ...])
# Each item is "id|state|label|tag" (tag optional; states 1, 0 or disabled).
# An optional "|group|label|" row folds all remaining items beneath it.
# Outputs space-separated selected ids on stdout.
# Returns: 0=confirmed, 2=back (when allow_back=1), 130=cancel/EOF.
_ui_multiselect_menu() {
    local review=0
    if [[ $1 == --review ]]; then review=1; shift; fi
    local allow_back="$1" allow_empty="$2" title="$3" summary_label="$4"
    shift 4
    local raw_items=("$@")
    local count=${#raw_items[@]}
    (( count > 0 )) || return 1

    local ids=() checked=() labels=() tags=()
    local item rest id st lbl tag group=-1 selectable_count=$count
    for item in "${raw_items[@]}"; do
        id="${item%%|*}"
        rest="${item#*|}"
        if [[ "$rest" == *"|"* ]]; then
            st="${rest%%|*}"
            rest="${rest#*|}"
            if [[ "$rest" == *"|"* ]]; then
                lbl="${rest%%|*}"
                tag="${rest#*|}"
            else
                lbl="$rest"
                tag=''
            fi
        else
            st="$rest"
            lbl="$id"
            tag=''
        fi
        if [[ "$st" == group ]]; then group=${#ids[@]}; fi
        ids+=("$id")
        case "$st" in
            group|disabled) checked+=(-1); selectable_count=$((selectable_count - 1)) ;;
            1|yes) checked+=(1) ;;
            *) checked+=(0) ;;
        esac
        labels+=("$lbl")
        tags+=("$tag")
    done

    _ui_layout_width
    local pill_pad
    pill_pad="$(_ui_pill_pad)"
    local _UI_C_SURF1 p_peach p_mauve p_text p_sub p_ov0 p_green p_yellow rail qbadge qbadge_vis
    _UI_C_SURF1="$(ui_fg surface1)"
    p_peach="$(ui_fg peach)"
    p_mauve="$(ui_fg mauve)"
    p_text="$(ui_fg text)"
    p_sub="$(ui_fg subtext0)"
    p_ov0="$(ui_fg overlay0)"
    p_green="$(ui_fg green)"
    p_yellow="$(ui_fg yellow)"
    rail="$(_ui_rail)"
    qbadge="$(ui_pill peach crust '?' 1)"
    qbadge_vis=$(( 1 + pill_pad ))

    local hint='↑/↓ move · Space toggle · a all/none · Enter confirm'
    if (( review )); then hint='Enter → Review changes · Space toggle · ↑/↓ move · a all/none'; fi
    if [[ "$allow_back" == "1" ]]; then
        hint+=' · ←/b back'
    fi
    local bar
    bar="$(_ui_repeat_char '─' "$_UI_INNER_W")"

    local budget=$count
    if (( _UI_TERM_ROWS > 0 )); then
        budget=$(( _UI_TERM_ROWS - 9 ))
        if (( budget < 1 )); then budget=1; fi
    fi

    _ui_raw_enter || return 3

    local idx=0 offset=0 total_lines=0 status_msg=''
    local expanded=0 visible_count=$count sel_count=0

    _ui_ms_draw() {
        visible_count=$count
        if (( group >= 0 && ! expanded )); then visible_count=$((group + 1)); fi
        local max_vis=$visible_count
        if (( max_vis > budget )); then max_vis=$budget; fi
        if (( total_lines )); then
            printf '\033[%dA\r' "$total_lines" >&2
            if (( max_vis + 5 < total_lines )); then printf '\033[J' >&2; fi
        fi
        total_lines=$((max_vis + 5))
        # Reveal one child immediately when the disclosure row receives focus.
        local bottom=$idx
        if (( idx == group && expanded && idx + 1 < count && max_vis > 1 )); then bottom=$((idx + 1)); fi
        if (( idx < offset )); then
            offset="$idx"
        elif (( bottom >= offset + max_vis )); then
            offset=$(( bottom - max_vis + 1 ))
        fi
        if (( offset + max_vis > visible_count )); then offset=$((visible_count - max_vis)); fi

        local i
        sel_count=0
        for (( i = 0; i < count; i++ )); do
            if (( checked[i] == 1 )); then sel_count=$((sel_count + 1)); fi
        done

        printf '\033[2K  %s╭%s╮%s\n' "$_UI_C_SURF1" "$bar" "$UI_RESET" >&2

        local count_txt="(${sel_count}/${selectable_count} selected)"
        local t_max=$(( _UI_INNER_W - qbadge_vis - ${#count_txt} - 5 ))
        if (( t_max < 10 )); then t_max=10; fi
        local t_trunc h_left h_left_vis h_gap h_pad='' h_row h_vis
        t_trunc="$(_ui_truncate "$title" "$t_max")"
        h_left=" ${qbadge} ${UI_BOLD}${p_text}${t_trunc}${UI_RESET}"
        h_left_vis=$(( 1 + qbadge_vis + 1 + ${#t_trunc} ))
        h_gap=$(( _UI_INNER_W - h_left_vis - ${#count_txt} - 1 ))
        if (( h_gap >= 2 )); then
            printf -v h_pad '%*s' "$h_gap" ''
            h_row="${h_left}${h_pad}${p_ov0}${count_txt}${UI_RESET}"
            h_vis=$(( h_left_vis + h_gap + ${#count_txt} ))
        else
            h_row="$h_left"
            h_vis="$h_left_vis"
        fi
        _ui_box_row_err "$h_vis" "$h_row"

        local hint_trunc
        hint_trunc="$(_ui_truncate "$hint" $(( _UI_INNER_W - 4 )))"
        _ui_box_row_err $(( 3 + ${#hint_trunc} )) "   ${p_ov0}${hint_trunc}${UI_RESET}"

        local end=$(( offset + max_vis ))
        local row_label tag_str tag_len box avail_lbl row_str row_vis tag_text tag_color
        local detail=$status_msg tag_limit=$(( _UI_INNER_W - 19 ))
        for (( i = offset; i < end; i++ )); do
            tag_text=${tags[$i]}
            tag_color=$p_ov0
            if (( i == group )); then
                if (( expanded )); then
                    box="${p_peach} ▾ ${UI_RESET}"
                    tag_text='← collapse'
                else
                    box="${p_peach} ▸ ${UI_RESET}"
                    tag_text='→ expand'
                fi
            elif (( checked[i] < 0 )); then
                box="${p_ov0}[–]${UI_RESET}"
                tag_color=$p_yellow
                tag_text="Unavailable${tag_text:+ · $tag_text}"
                if (( ${#tag_text} > tag_limit )); then
                    tag_text='Unavailable'
                    # Keep the status readable; show the reason on focus.
                    if (( i == idx )); then detail=${tags[$i]}; fi
                fi
            elif (( checked[i] )); then
                box="${UI_BOLD}${p_green}[✓]${UI_RESET}"
            else
                box="${p_ov0}[ ]${UI_RESET}"
            fi
            tag_str=''
            tag_len=0
            if [[ -n "$tag_text" ]]; then
                if (( ${#tag_text} > tag_limit )); then
                    tag_text="$(_ui_truncate "$tag_text" "$tag_limit")"
                fi
                tag_str="  ${tag_color}${tag_text}${UI_RESET}"
                tag_len=$(( ${#tag_text} + 2 ))
            fi
            avail_lbl=$(( _UI_INNER_W - 9 - tag_len ))
            if (( avail_lbl < 10 )); then avail_lbl=10; fi
            row_label="$(_ui_truncate "${labels[$i]}" "$avail_lbl")"

            if (( i == idx )); then
                row_str=" ${UI_BOLD}${p_peach}❯${UI_RESET} ${box} ${UI_BOLD}${p_mauve}${row_label}${UI_RESET}${tag_str}"
                row_vis=$(( 7 + ${#row_label} + tag_len ))
            elif (( checked[i] == 1 )); then
                row_str="   ${box} ${p_text}${row_label}${UI_RESET}${tag_str}"
                row_vis=$(( 7 + ${#row_label} + tag_len ))
            else
                row_str="   ${box} ${p_sub}${row_label}${UI_RESET}${tag_str}"
                row_vis=$(( 7 + ${#row_label} + tag_len ))
            fi
            _ui_box_row_err "$row_vis" "$row_str"
        done

        # Reserved footer row inside box for warnings or scroll indicators.
        if [[ -n "$detail" ]]; then
            local s_trunc
            s_trunc="$(_ui_truncate "$detail" $(( _UI_INNER_W - 4 )))"
            _ui_box_row_err $(( 4 + ${#s_trunc} )) \
                "  ${UI_BOLD}${p_yellow}! ${s_trunc}${UI_RESET}"
        elif (( max_vis < visible_count )); then
            local above="$offset" below=$(( visible_count - end ))
            local scroll_txt="▲ ${above} above · ▼ ${below} below"
            _ui_box_row_err $(( 3 + ${#scroll_txt} )) \
                "   ${p_ov0}${scroll_txt}${UI_RESET}"
        else
            _ui_box_row_err 0 ''
        fi

        printf '\033[2K  %s╰%s╯%s\n' "$_UI_C_SURF1" "$bar" "$UI_RESET" >&2
    }

    _ui_ms_draw
    while true; do
        _ui_read_key
        status_msg=''
        case "$_UI_KEY" in
            UP)
                idx=$(( (idx - 1 + visible_count) % visible_count ))
                _ui_ms_draw
                ;;
            DOWN)
                if (( idx == group )); then visible_count=$count; expanded=1; fi
                idx=$(( (idx + 1) % visible_count ))
                if (( idx == group )); then expanded=1; fi
                _ui_ms_draw
                ;;
            SPACE)
                if (( idx == group )); then
                    expanded=$((1 - expanded))
                elif (( checked[idx] < 0 )); then
                    status_msg="${labels[$idx]} unavailable: ${tags[$idx]}"
                else
                    checked[idx]=$(( 1 - checked[idx] ))
                fi
                _ui_ms_draw
                ;;
            TOGGLE_ALL)
                local target=$(( sel_count < selectable_count )) i
                for (( i = 0; i < count; i++ )); do
                    if (( checked[i] >= 0 )); then
                        if (( group >= 0 && i > group && target && ! checked[i] )); then expanded=1; fi
                        checked[i]=$target
                    fi
                done
                _ui_ms_draw
                ;;
            RIGHT)
                if (( idx == group )); then expanded=1; _ui_ms_draw; fi
                ;;
            LEFT|BACK)
                if [[ "$_UI_KEY" == LEFT ]] && (( expanded && idx >= group )); then
                    expanded=0
                    idx=$group
                    _ui_ms_draw
                    continue
                fi
                if [[ "$allow_back" == "1" ]]; then
                    printf '\033[%dA\r\033[J' "$total_lines" >&2
                    _ui_raw_leave
                    return 2
                fi
                ;;
            ENTER)
                local result=() i
                for (( i = 0; i < count; i++ )); do
                    if (( checked[i] == 1 )); then result+=("${ids[$i]}"); fi
                done
                if (( ${#result[@]} == 0 )) && [[ "$allow_empty" != "1" ]]; then
                    status_msg='Select at least one item with Space (or press a for all, q to cancel)'
                    _ui_ms_draw
                    continue
                fi
                printf '\033[%dA\r\033[J' "$total_lines" >&2
                local summary_val
                if (( review )); then
                    summary_val="${#result[@]} selected"
                elif (( ${#result[@]} == 0 )); then
                    summary_val='none'
                elif (( ${#result[@]} <= 5 )); then
                    summary_val="${result[*]}"
                else
                    summary_val="${result[0]} ${result[1]} ${result[2]} ${result[3]} (+$((${#result[@]} - 4)) more)"
                fi
                printf '  %s  %s%s✓%s %s%s:%s %s%s%s%s\n' \
                    "$rail" "$UI_BOLD" "$p_green" "$UI_RESET" \
                    "$p_sub" "$summary_label" "$UI_RESET" \
                    "$UI_BOLD" "$p_mauve" "$summary_val" "$UI_RESET" >&2
                _ui_raw_leave
                printf '%s\n' "${result[*]-}"
                return 0
                ;;
            QUIT)
                _ui_raw_leave
                return 130
                ;;
        esac
    done
}

# Usage: _ui_confirm_menu <allow_back:0|1> <question> [default:n|y] [yes_label] [no_label] [back_label]
# Returns: 0=yes, 1=no, 2=back (when allow_back=1), 130=cancel/EOF.
_ui_confirm_menu() {
    local allow_back="$1" question="$2" default="${3:-n}"
    local yes_label="${4:-Yes}" no_label="${5:-No}" back_label="${6:-← Back}"

    local opt_codes=() opt_labels=() opt_colors=()
    if [[ "${default,,}" == "y" ]]; then
        opt_codes=(0 1)
        opt_labels=("$yes_label" "$no_label")
        opt_colors=(green peach)
    else
        opt_codes=(1 0)
        opt_labels=("$no_label" "$yes_label")
        opt_colors=(peach green)
    fi
    if [[ "$allow_back" == "1" ]]; then
        opt_codes+=(2)
        opt_labels+=("$back_label")
        opt_colors+=(lavender)
    fi
    local count=${#opt_codes[@]}

    _ui_layout_width
    local pill_pad
    pill_pad="$(_ui_pill_pad)"
    local _UI_C_SURF1 p_text p_sub p_ov0 p_ov1 p_green p_lav rail qbadge qbadge_vis
    _UI_C_SURF1="$(ui_fg surface1)"
    p_text="$(ui_fg text)"
    p_sub="$(ui_fg subtext0)"
    p_ov0="$(ui_fg overlay0)"
    p_ov1="$(ui_fg overlay1)"
    p_green="$(ui_fg green)"
    p_lav="$(ui_fg lavender)"
    rail="$(_ui_rail)"
    qbadge="$(ui_pill peach crust '?' 1)"
    qbadge_vis=$(( 1 + pill_pad ))

    local nav_hint='←/→ · Enter'
    local def_hint="Enter = ${opt_labels[0],,}"
    local bar
    bar="$(_ui_repeat_char '─' "$_UI_INNER_W")"

    _ui_raw_enter || return 3

    local idx=0 drawn=0 total_lines=4

    _ui_confirm_draw() {
        if (( drawn )); then
            printf '\033[%dA\r' "$total_lines" >&2
        fi
        printf '\033[2K  %s╭%s╮%s\n' "$_UI_C_SURF1" "$bar" "$UI_RESET" >&2

        local q_max=$(( _UI_INNER_W - qbadge_vis - 4 ))
        local q_trunc l1 l1_vis g1 p1=''
        q_trunc="$(_ui_truncate "$question" "$q_max")"
        l1=" ${qbadge} ${UI_BOLD}${p_text}${q_trunc}${UI_RESET}"
        l1_vis=$(( 1 + qbadge_vis + 1 + ${#q_trunc} ))
        g1=$(( _UI_INNER_W - l1_vis - ${#def_hint} - 1 ))
        if (( g1 >= 2 )); then
            printf -v p1 '%*s' "$g1" ''
            l1+="${p1}${p_ov1}${def_hint}${UI_RESET}"
            l1_vis=$(( l1_vis + g1 + ${#def_hint} ))
        fi
        _ui_box_row_err "$l1_vis" "$l1"

        local l2='     ' l2_vis=5 i lbl p_btn
        for (( i = 0; i < count; i++ )); do
            lbl="${opt_labels[$i]}"
            if (( i > 0 )); then
                l2+='  '
                l2_vis=$(( l2_vis + 2 ))
            fi
            if (( i == idx )); then
                p_btn="$(ui_pill "${opt_colors[$i]}" crust "$lbl" 1)"
            else
                p_btn="$(ui_pill surface0 subtext0 "$lbl" 0)"
            fi
            l2+="$p_btn"
            l2_vis=$(( l2_vis + ${#lbl} + pill_pad ))
        done
        local g2=$(( _UI_INNER_W - l2_vis - ${#nav_hint} - 1 ))
        if (( g2 >= 2 )); then
            local p2=''
            printf -v p2 '%*s' "$g2" ''
            l2+="${p2}${p_ov0}${nav_hint}${UI_RESET}"
            l2_vis=$(( l2_vis + g2 + ${#nav_hint} ))
        fi
        _ui_box_row_err "$l2_vis" "$l2"

        printf '\033[2K  %s╰%s╯%s\n' "$_UI_C_SURF1" "$bar" "$UI_RESET" >&2
        drawn=1
    }

    _ui_confirm_finish() {
        local rc="$1"
        printf '\033[%dA\r\033[J' "$total_lines" >&2
        case "$rc" in
            0)
                printf '  %s  %s%s✓%s %s%s%s%s\n' \
                    "$rail" "$UI_BOLD" "$p_green" "$UI_RESET" \
                    "$UI_BOLD" "$p_text" "$yes_label" "$UI_RESET" >&2 ;;
            2)
                printf '  %s  %s%s%s%s\n' \
                    "$rail" "$UI_BOLD" "$p_lav" "$back_label" "$UI_RESET" >&2 ;;
            *)
                printf '  %s  %s· %s%s\n' \
                    "$rail" "$p_sub" "$no_label" "$UI_RESET" >&2 ;;
        esac
        _ui_raw_leave
    }

    _ui_confirm_draw
    while true; do
        _ui_read_key
        case "$_UI_KEY" in
            LEFT|UP)
                idx=$(( (idx - 1 + count) % count ))
                _ui_confirm_draw
                ;;
            RIGHT|DOWN)
                idx=$(( (idx + 1) % count ))
                _ui_confirm_draw
                ;;
            ENTER)
                local chosen_rc="${opt_codes[$idx]}"
                _ui_confirm_finish "$chosen_rc"
                return "$chosen_rc"
                ;;
            YES)
                _ui_confirm_finish 0
                return 0
                ;;
            NO)
                _ui_confirm_finish 1
                return 1
                ;;
            BACK)
                if [[ "$allow_back" == "1" ]]; then
                    _ui_confirm_finish 2
                    return 2
                fi
                ;;
            QUIT)
                _ui_raw_leave
                return 130
                ;;
        esac
    done
}

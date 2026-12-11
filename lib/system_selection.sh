#!/usr/bin/env bash
# shellcheck disable=SC2154 # setup-system supplies role, identity, mode and catalog arrays.
# Interactive package choices for setup-system. A role supplies the initial
# selection. The host catalog determines which additional actions can run.

choice_in() {
    local wanted=$1 candidate
    shift
    for candidate in "$@"; do
        [[ $candidate != "$wanted" ]] || return 0
    done
    return 1
}

prepare_system_choices() {
    load_machine_role "$role" "$identity" "$mode"
    load_package_catalog "$mode"
    available_actions=("${role_packages[@]}" "${extra_packages[@]}" "${available_recipes[@]}")
    other_count=$(( ${#extra_packages[@]} + ${#available_recipes[@]} + ${#unavailable_packages[@]} ))
    other_label="$other_count other packages"
    if [[ $mode == install ]] || (( ${#available_recipes[@]} )); then other_label+=' & recipes'; fi
}

show_other_choices() {
    local i
    if (( ${#extra_packages[@]} )); then ui_kv 'Other packages' "${extra_packages[*]}"; fi
    if (( ${#available_recipes[@]} )); then ui_kv 'Recipes' "${available_recipes[*]}"; fi
    for i in "${!unavailable_packages[@]}"; do
        ui_kv 'Unavailable' "${unavailable_packages[i]} (${unavailable_reasons[i]})"
    done
}

pick_system_choices() {
    local allow_back=$1 item state i picked rc=0
    local items=()
    # The empty separator keeps the disclosure ahead of all optional items,
    # even on a host where the entire optional list is unavailable.
    for item in "${role_packages[@]}" '' "${extra_packages[@]}" "${available_recipes[@]}"; do
        if [[ -z $item ]]; then
            if (( other_count )); then items+=("|group|$other_label|"); fi
            continue
        fi
        state=0
        if choice_in "$item" "${actions[@]}"; then state=1; fi
        if choice_in "$item" "${available_recipes[@]}"; then
            items+=("$item|$state|$item|recipe")
        else
            items+=("$item|$state|$item|package")
        fi
    done
    for i in "${!unavailable_packages[@]}"; do
        item=${unavailable_packages[i]}
        items+=("$item|disabled|$item|${unavailable_reasons[i]}")
    done
    picked=$(ui_multiselect_menu "$allow_back" 0 "Select packages & recipes ($mode)" 'Selected' "${items[@]}") || rc=$?
    (( rc == 0 )) || return "$rc"
    read -ra actions <<< "$picked"
}

read_system_choices() {
    local allow_back=$1 input token item i
    local requested=() selected=() invalid=() kept=()
    ui_phase "Select packages & recipes ($mode)" peach
    ui_kv 'Profile packages' "${role_packages[*]}"
    ui_kv 'Selected' "${actions[*]:-none}"
    ui_dim "Type more to see $other_label, or all to select every compatible action."
    ui_dim 'Enter names to replace the selection, or use +name and -name to edit it.'
    if (( allow_back )); then ui_dim 'Type b to go back.'; fi
    while true; do
        ui_prompt_box 'Enter to continue, q to cancel' ''
        IFS= read -r input || return 130
        case ${input,,} in
            q|quit) return 130 ;;
            b|back) if (( allow_back )); then return 2; fi ;;
            more) show_other_choices; continue ;;
            all) actions=("${available_actions[@]}"); return 0 ;;
            '') if (( ${#actions[@]} )); then return 0; fi
                log_warn 'Select at least one item.'; continue ;;
        esac
        read -ra requested <<< "$input"
        selected=()
        invalid=()
        if [[ ${requested[0]:-} == [+-]* ]]; then selected=("${actions[@]}"); fi
        for token in "${requested[@]}"; do
            item=${token#[+-]}
            if choice_in "$item" "${available_actions[@]}"; then
                if [[ $token == -* ]]; then
                    kept=()
                    for i in "${selected[@]}"; do [[ $i == "$item" ]] || kept+=("$i"); done
                    selected=("${kept[@]}")
                elif ! choice_in "$item" "${selected[@]}"; then
                    selected+=("$item")
                fi
            else
                invalid+=("$item")
                for i in "${!unavailable_packages[@]}"; do
                    if [[ ${unavailable_packages[i]} == "$item" ]]; then
                        ui_kv "$item" "${unavailable_reasons[i]}"
                    fi
                done
            fi
        done
        if (( ${#invalid[@]} )); then
            log_warn "Unavailable action: ${invalid[*]}"
        elif (( ${#selected[@]} )); then
            actions=("${selected[@]}")
            return 0
        else
            log_warn 'Select at least one item.'
        fi
    done
}

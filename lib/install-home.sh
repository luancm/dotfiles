#!/usr/bin/env bash
# Resolve the role and saved home actions for the trusted publisher.
# All interactive UI MUST go to stderr; stdout emits ONLY the v1 plan record.
set -euo pipefail
trap 'exit 130' INT

# The updater reading this script's stdout can predate the fetched revision.
# Callers that did not request a format expect the original v1 record too.
if [[ ${DOTFILES_HOME_PLAN_VERSION:-1} != 1 ]]; then
    echo 'Incompatible home plan: this installer supports v1' >&2
    exit 1
fi

if ((BASH_VERSINFO[0] < 4)); then
	echo "Bash 4+ is required (found $BASH_VERSION). On macOS: brew install bash" >&2
	exit 1
fi

# Parse the entire body into memory before executing so in-place edits while
# waiting at interactive prompts cannot shift Bash's script file offset.
{
DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd -P)"
export DOTFILES
# shellcheck source=lib/io_handlers.sh
source "$DOTFILES/lib/io_handlers.sh"
# shellcheck source=lib/machine_role.sh
source "$DOTFILES/lib/machine_role.sh"

FORGET_ANSWERS=0
preview=0
private_override=
ssh_override=
role_flag=0
identity_flag=0
change_profile=0
change_identity=0
saved_role=$(machine_fact role) || saved_role=''
role="${saved_role:-default}"
saved_identity=$(machine_profile) || saved_identity=''
identity="${saved_identity:-unknown}"

while (( $# )); do
    if [[ ${DOTFILES_COMMAND:-install} == update ]]; then
        case "$1" in
            --yes|-y|--preview|--forget-answers|--verbose|-v) ;;
            *) printf 'Unknown update option: %s. Use ./install to change setup choices.\n' "$1" >&2; exit 1 ;;
        esac
    fi
    case "$1" in
        --preview) preview=1 ;;
        --verbose|-v) ;;
        --private-hook) private_override=yes ;;
        --no-private-hook) private_override=no ;;
        --ssh-key) ssh_override=yes ;;
        --no-ssh-key) ssh_override=no ;;
        --change-profile) change_profile=1 ;;
        --change-identity) change_identity=1 ;;
        --role)
            (( $# >= 2 )) || { echo '--role requires a value' >&2; exit 1; }
            role=$2
            role_flag=1
            shift ;;
        --identity)
            (( $# >= 2 )) || { echo '--identity requires work or personal' >&2; exit 1; }
            case $2 in work|personal) identity=$2; identity_flag=1 ;; *) echo '--identity requires work or personal' >&2; exit 1 ;; esac
            shift ;;
        --forget-answers) FORGET_ANSWERS=1 ;;
        --yes|-y) export DOTFILES_YES=1 DOTFILES_NONINTERACTIVE=1 ;;
        -h|--help)
            echo 'Usage: ./install [--preview] [--verbose] [--role ROLE] [--change-profile] [--identity work|personal] [--change-identity] [--forget-answers] [--yes]'
            exit 0 ;;
        *) printf 'Unknown argument: %s\n' "$1" >&2; exit 1 ;;
    esac
    shift
done

declare -A label=(
    [git]='Apply dotfiles aliases and defaults to your global Git config'
    [agents]='Link agent instructions and skills from ~/.agents'
    [private_hook]='Run install/update scripts from your private dotfiles checkout'
    [ssh_key]='Create an SSH key pair at ~/.ssh/id_ed25519 if missing'
)

declare -A action_val=()

# Seed prior choices when returning from Preview -> Edit choices (b).
resuming=0
role_picked=0
identity_picked=0
if [[ "${DOTFILES_WIZARD_RESUME:-0}" == "1" ]]; then
    resuming=1
    if [[ -n "${DOTFILES_SEED_ROLE:-}" ]]; then role="$DOTFILES_SEED_ROLE"; role_picked=1; fi
    if [[ -n "${DOTFILES_SEED_IDENTITY:-}" ]]; then identity="$DOTFILES_SEED_IDENTITY"; identity_picked=1; fi
    if [[ -n "${DOTFILES_SEED_CHOICES:-}" ]]; then
        for pair in ${DOTFILES_SEED_CHOICES}; do
            k="${pair%%=*}"
            v="${pair#*=}"
            k="${k#home_}"
            case "$v" in yes|no) action_val[$k]="$v" ;; esac
        done
    fi
fi

# Resolve default value for an action (in-session > machine.conf > default > CLI override).
resolve_action_default() {
    local action="$1" value stored
    if [[ -n "${action_val[$action]:-}" ]]; then
        value="${action_val[$action]}"
    else
        case "$action" in private_hook|ssh_key) value=no ;; *) value=yes ;; esac
        if (( !FORGET_ANSWERS )); then
            stored=$(machine_fact "home_$action") || stored=
            case "$stored" in yes|no) value=$stored ;; esac
        fi
    fi
    case "$action" in
        private_hook) value=${private_override:-$value} ;;
        ssh_key) value=${ssh_override:-$value} ;;
    esac
    printf '%s\n' "$value"
}

render_profile_catalog() {
    local current="$1"
    shift
    local choices=("$@") idx=0 r meta title marker
    ui_phase 'Choose machine profile' mauve 'Enter keeps default' >&2
    for r in "${choices[@]}"; do
        idx=$((idx + 1))
        meta=$(machine_role_menu_desc "$r")
        title="$meta"
        marker=''
        if [[ -n "$current" && "$r" == "$current" ]]; then marker=' (current)'; fi
        ui_dim "$idx. $r$marker — $title" >&2
    done
}

render_home_overview() {
    local tool executable starship='' rows key value detail='' accent
    local missing=()
    for tool in "${role_required[@]}"; do
        if executable=$(role_tool_path "$tool"); then
            if [[ $tool == starship ]]; then starship=$executable; fi
        else
            missing+=("$tool")
        fi
    done
    rows=$(/usr/bin/python3 -IB "$DOTFILES/lib/home_preview.py" \
        --shell "$role_shell" --starship "$starship" --missing "${missing[*]-}" --tmux "$role_tmux" \
        --groups "${role_configs[@]}") || return 1
    IFS=$'\t' read -r key value <<< "$rows"
    if [[ $key == Summary ]]; then detail=$value; fi
    ui_phase "Included with $role" mauve "$detail"
    while IFS=$'\t' read -r key value; do
        if [[ $key == Summary ]]; then
            if [[ ${UI_STYLE:-plain} == plain ]]; then ui_dim "$value"; fi
        else
            accent=''
            if [[ $key == Starship ]]; then
                if [[ -n $starship ]]; then accent=green; else accent=yellow; fi
            elif [[ $key == 'Zsh startup' ]] && (( ${#missing[@]} )); then
                accent=yellow
            fi
            ui_kv "$key" "$value" "$accent" 14
        fi
    done <<< "$rows"
}

load_machine_role "$role" "$identity"

show_profile_step=1
if (( change_profile )); then
    show_profile_step=1
elif (( role_flag )) || [[ -n "$saved_role" ]]; then
    show_profile_step=0
fi

show_identity_step=1
if (( change_identity )); then
    show_identity_step=1
elif (( identity_flag )) || [[ -n "$saved_identity" ]]; then
    show_identity_step=0
fi

_render_step_trail() {
    local active_step="$1"
    local labels=() pos=0 active_pos=1
    if (( show_profile_step )); then
        pos=$((pos + 1))
        labels+=("${pos}. Profile")
        if (( active_step == 1 )); then active_pos=$pos; fi
    fi
    if (( show_identity_step )); then
        pos=$((pos + 1))
        labels+=("${pos}. Identity")
        if (( active_step == 2 )); then active_pos=$pos; fi
    fi
    pos=$((pos + 1))
    labels+=("${pos}. Optional actions")
    if (( active_step == 3 )); then active_pos=$pos; fi
    ui_trail "$active_pos" "${labels[@]}" >&2
}

if (( !preview )) && ! dotfiles_noninteractive && [[ ${DOTFILES_COMMAND:-install} == install ]]; then
    if (( show_profile_step )); then
        step=1
    elif (( show_identity_step )); then
        step=2
    else
        step=3
    fi
    if (( resuming )); then
        step="${DOTFILES_START_STEP:-3}"
    fi

    while (( step <= 3 )); do
        case "$step" in
            1)
                _render_step_trail 1
                picker_seed=''
                if [[ -n "$saved_role" ]] || (( resuming )) || (( role_flag )) || (( role_picked )); then
                    picker_seed="$role"
                fi
                mapfile -t role_choices < <(machine_role_choices "$picker_seed")
                rc=0
                if ui_can_use_raw_keys; then
                    role_items=()
                    for r in "${role_choices[@]}"; do
                        r_desc="$(machine_role_menu_desc "$r")"
                        if [[ -n "$saved_role" && "$r" == "$saved_role" ]]; then
                            r_desc="$r_desc (current)"
                        fi
                        r_detail="$(machine_role_detail "$r")"
                        role_items+=("$r|$r_desc|$r_detail")
                    done
                    chosen_role=$(ui_select_menu 0 'Which machine profile?' 'Profile' "${role_items[@]}") || rc=$?
                else
                    render_profile_catalog "$saved_role" "${role_choices[@]}"
                    chosen_role=$(prompt_choice_nav 0 'Which machine profile?' "${role_choices[@]}") || rc=$?
                fi
                if (( rc == 130 )); then exit 130; fi
                role="$chosen_role"
                role_picked=1
                load_machine_role "$role" "$identity"
                if (( !identity_flag && !identity_picked && !resuming )) && [[ -z "$saved_identity" ]]; then
                    hint_id=$(machine_role_identity_hint "$role")
                    identity="${hint_id:-unknown}"
                fi
                if (( show_identity_step )); then
                    step=2
                else
                    step=3
                fi
                ;;
            2)
                if (( !show_identity_step )); then
                    step=3
                    continue
                fi
                _render_step_trail 2
                allow_back_step2=$show_profile_step
                rc=0
                if ui_can_use_raw_keys; then
                    id_items=()
                    work_desc='Work shell hooks & AI (copilot)'
                    personal_desc='Personal shell hooks & AI (opencode)'
                    if [[ "$saved_identity" == "work" ]]; then work_desc="$work_desc (current)"; fi
                    if [[ "$saved_identity" == "personal" ]]; then personal_desc="$personal_desc (current)"; fi
                    case "$identity" in
                        work)
                            id_items=(
                                "work|$work_desc"
                                "personal|$personal_desc"
                            ) ;;
                        personal)
                            id_items=(
                                "personal|$personal_desc"
                                "work|$work_desc"
                            ) ;;
                        *)
                            id_items=(
                                'unknown|No work/personal hooks (AI backend: none)'
                                "work|$work_desc"
                                "personal|$personal_desc"
                            ) ;;
                    esac
                    chosen_id=$(ui_select_menu "$allow_back_step2" 'Which identity should integrations use?' 'Identity' "${id_items[@]}") || rc=$?
                else
                    ui_phase 'Integration identity' blue "profile: $role" >&2
                    ui_dim 'Selects work vs personal shell hooks and AI backend defaults.' >&2
                    case "$identity" in
                        work)
                            chosen_id=$(prompt_choice_nav "$allow_back_step2" 'Which identity should integrations use?' Work Personal) || rc=$? ;;
                        personal)
                            chosen_id=$(prompt_choice_nav "$allow_back_step2" 'Which identity should integrations use?' Personal Work) || rc=$? ;;
                        *)
                            chosen_id=$(prompt_choice_nav "$allow_back_step2" 'Which identity should integrations use?' Unknown Work Personal) || rc=$? ;;
                    esac
                fi
                if (( rc == 130 )); then exit 130; fi
                if (( rc == 2 )) && (( show_profile_step )); then
                    step=1
                    continue
                fi
                identity="$chosen_id"
                identity_picked=1
                step=3
                ;;
            3)
                load_machine_role "$role" "$identity"
                for action in "${role_home_actions[@]}"; do
                    action_val[$action]="$(resolve_action_default "$action")"
                done
                _render_step_trail 3
                render_home_overview >&2
                allow_back_step3=1
                if (( !show_profile_step && !show_identity_step )); then
                    allow_back_step3=0
                fi
                if ui_can_use_raw_keys; then
                    ms_items=()
                    for action in "${role_home_actions[@]}"; do
                        st=0
                        [[ "${action_val[$action]}" == "yes" ]] && st=1
                        ms_items+=("${action}|${st}|${label[$action]}")
                    done
                    rc=0
                    picked=$(ui_multiselect_menu --review "$allow_back_step3" 1 'Optional actions' 'Optional actions' "${ms_items[@]}") || rc=$?
                    case "$rc" in
                        130) exit 130 ;;
                        2)
                            resuming=0
                            if (( show_identity_step )); then
                                step=2
                            elif (( show_profile_step )); then
                                step=1
                            fi
                            continue ;;
                        0)
                            for action in "${role_home_actions[@]}"; do
                                action_val[$action]=no
                            done
                            if [[ -n "$picked" ]]; then
                                read -ra chosen_actions <<< "$picked"
                                for chosen_action in "${chosen_actions[@]}"; do
                                    action_val[$chosen_action]=yes
                                done
                            fi
                            step=4 ;;
                    esac
                else
                    ui_phase 'Optional actions' teal >&2
                    for action in "${role_home_actions[@]}"; do
                        ui_dim "  [${action_val[$action]}]  ${label[$action]}" >&2
                    done
                    edit_default='n'
                    if (( resuming )); then
                        edit_default='y'
                        ui_dim 'Choose n to review changes.' >&2
                    else
                        ui_dim 'Press Enter to review changes.' >&2
                    fi
                    rc=0
                    prompt_confirmation_nav "$allow_back_step3" 'Choose optional settings one by one?' "$edit_default" || rc=$?
                    case "$rc" in
                        130) exit 130 ;;
                        2)
                            resuming=0
                            if (( show_identity_step )); then
                                step=2
                            elif (( show_profile_step )); then
                                step=1
                            fi
                            continue ;;
                        1)
                            step=4 ;;
                        0)
                            idx=0
                            went_back_to_step3=0
                            while (( idx < ${#role_home_actions[@]} )); do
                                action="${role_home_actions[$idx]}"
                                cur="${action_val[$action]}"
                                sub_rc=0
                                prompt_confirmation_nav 1 "${label[$action]}?" "${cur:0:1}" || sub_rc=$?
                                case "$sub_rc" in
                                    0)
                                        action_val[$action]=yes
                                        idx=$((idx + 1)) ;;
                                    1)
                                        action_val[$action]=no
                                        idx=$((idx + 1)) ;;
                                    2)
                                        if (( idx > 0 )); then
                                            idx=$((idx - 1))
                                        else
                                            went_back_to_step3=1
                                            break
                                        fi ;;
                                    130) exit 130 ;;
                                esac
                            done
                            if (( went_back_to_step3 )); then
                                resuming=0
                                continue
                            fi
                            step=4 ;;
                    esac
                fi
                ;;
        esac
    done
fi

load_machine_role "$role" "$identity"
# Older v1 publishers use this action token to secure the file on update.
selected=(localrc)
summary=()
choices=()
for action in "${role_home_actions[@]}"; do
    value="$(resolve_action_default "$action")"
    summary+=("  $value  ${label[$action]}")
    choices+=("home_$action=$value")
    if [[ $value == yes ]]; then selected+=("$action"); fi
done

preview_machine_role "$role" "$identity" home
printf 'Only your account can access ~/.localrc and its backups after setup.\n'
printf 'Optional actions for install and update:\n'
printf '%s\n' "${summary[@]}"
if (( FORGET_ANSWERS )); then log_info "Clear saved installer answers on apply: $(install_answers_path)" >&2; fi
activate=1
for tool in "${role_required[@]}"; do has_role_tool "$tool" || activate=0; done
# v1: preview text and nine fields, each terminated by NUL. Keep the order
# fixed for v1 readers. Flags are 0/1; the last three fields are space-separated
# action names, config groups, and home_ACTION=yes/no settings. Empty lists
# are empty fields. Any new layout requires explicit version negotiation.
printf '\0'
printf '%s\0' "$role" "$identity" "$role_shell" "$activate" "$preview" "$FORGET_ANSWERS" "${selected[*]}" "${role_configs[*]}" "${choices[*]}"
exit 0
}

#!/usr/bin/env bash

# ID identifies the distribution itself. ID_LIKE lists related distributions
# as space-separated IDs, e.g. ID=manjaro and ID_LIKE=arch.
linux_distribution_is() (
    [[ $OSTYPE == linux* && -r /etc/os-release ]] || return 1
    local ID='' ID_LIKE=''
    # shellcheck source=/dev/null
    source /etc/os-release
    [[ $ID == "$1" || ( ${2:-} == family && " $ID_LIKE " == *" $1 "* ) ]]
)

has_arch_pacman() {
    linux_distribution_is arch family && command -v pacman >/dev/null
}

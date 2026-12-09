#!/usr/bin/env bash
# First feasibility probe for the home installer. The full confinement gate
# must also cover filesystem aliases, inherited descriptors and host services.
set -euo pipefail

(( EUID != 0 )) || { echo 'Run home setup as your own user' >&2; exit 1; }
home=$(cd "${HOME:?}" && pwd -P)
[[ $home != / ]] || { echo 'Cannot confine a home at /' >&2; exit 1; }
case $(uname -s) in
  Linux)
    exec bwrap --die-with-parent --unshare-all --ro-bind / / \
      --bind "$home" "$home" --proc /proc --dev /dev -- "$@"
    ;;
  Darwin)
    exec /usr/bin/sandbox-exec -D "USER_HOME=$home" -p \
      '(version 1)
       (allow default)
       (deny file-write*)
       (allow file-write-data (literal "/dev/null"))
       (allow file-write* (subpath (param "USER_HOME")))' "$@"
    ;;
  *) echo 'Home setup requires a supported filesystem sandbox' >&2; exit 1 ;;
esac

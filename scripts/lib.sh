# shellcheck shell=bash
# Helpers shared by the container scripts. Source this file; don't run it.

log() {
    printf '[devbox] %s\n' "$*"
}

die() {
    printf '[devbox] error: %s\n' "$*" >&2
    exit 1
}

is_true() {
    case "${1,,}" in
        1|true|yes|on) return 0 ;;
        *) return 1 ;;
    esac
}

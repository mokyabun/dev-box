#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=scripts/lib.sh
source /usr/local/lib/devbox/lib.sh

readonly dev_user="dev"
readonly dev_home="/home/dev"
readonly ssh_host_key="/etc/devbox/ssh/ssh_host_ed25519_key"
readonly zellij_config="${dev_home}/.config/zellij/config.kdl"

pids=()

# --- Setup -------------------------------------------------------------------

check_environment() {
    [[ "$(id -u)" -eq 0 ]] \
        || die "docker-entrypoint must start as root so it can initialize sshd and map UID/GID"
    [[ "${PUID}" =~ ^[0-9]+$ && "${PGID}" =~ ^[0-9]+$ ]] \
        || die "PUID and PGID must be numeric"
    if is_true "${ENABLE_OPENCODE:-true}" && [[ -z "${OPENCODE_PASSWORD:-}" ]]; then
        die "OPENCODE_PASSWORD is required when OpenCode is enabled"
    fi
}

map_user_ids() {
    if [[ "$(id -g "${dev_user}")" != "${PGID}" ]]; then
        groupmod --non-unique --gid "${PGID}" "${dev_user}"
    fi
    if [[ "$(id -u "${dev_user}")" != "${PUID}" ]]; then
        usermod --non-unique --uid "${PUID}" "${dev_user}"
    fi
}

prepare_home() {
    install -d -m 0755 -o "${PUID}" -g "${PGID}" \
        "${dev_home}" \
        "${WORKSPACE_DIR}" \
        "${dev_home}/.cache" \
        "${dev_home}/.config" \
        "${dev_home}/.local" \
        "${dev_home}/.local/share" \
        "${dev_home}/.local/state" \
        "${MISE_CONFIG_DIR}" \
        "${MISE_DATA_DIR}" \
        "${MISE_STATE_DIR}" \
        "${MISE_CACHE_DIR}" \
        "${dev_home}/.config/zellij" \
        "${dev_home}/.ssh"
}

prepare_ssh() {
    if [[ -n "${DEVBOX_SSH_AUTHORIZED_KEYS:-}" ]]; then
        install -m 0600 -o "${PUID}" -g "${PGID}" /dev/null \
            "${dev_home}/.ssh/authorized_keys"
        printf '%s\n' "${DEVBOX_SSH_AUTHORIZED_KEYS}" \
            > "${dev_home}/.ssh/authorized_keys"
    fi

    install -d -m 0700 "$(dirname "${ssh_host_key}")"
    if [[ ! -s "${ssh_host_key}" ]]; then
        log "generating persistent SSH host key"
        ssh-keygen -q -t ed25519 -N '' -f "${ssh_host_key}"
    fi
}

# Zellij only reads its web server options from the config file, so add any
# that are missing without overwriting values the user already set.
ensure_zellij_option() {
    local key="$1" line="$2"
    if grep -Eqs "^[[:space:]]*${key}([[:space:]]|$)" "${zellij_config}"; then
        return
    fi
    if [[ -s "${zellij_config}" && -n "$(tail -c 1 "${zellij_config}")" ]]; then
        printf '\n' >> "${zellij_config}"
    fi
    printf '%s\n' "${line}" >> "${zellij_config}"
}

prepare_zellij_web() {
    # TLS terminates at the reverse proxy, so serve plain HTTP inside the
    # container network.
    ensure_zellij_option dangerously_allow_web_serving_without_a_certificate \
        'dangerously_allow_web_serving_without_a_certificate true'
    # Let sessions started over SSH be attached from the browser too.
    ensure_zellij_option web_sharing 'web_sharing "on"'
    chown "${PUID}:${PGID}" "${zellij_config}"

    if [[ ! -s "${dev_home}/.local/share/zellij/tokens.db" ]]; then
        log "no zellij web login token yet; create one with: zellij web --create-token"
    fi
}

# --- Services ----------------------------------------------------------------

start_process() {
    local name="$1"
    shift
    log "starting ${name}"
    "$@" &
    pids+=("$!")
}

# shellcheck disable=SC2329 # invoked via trap
shutdown() {
    trap - TERM INT EXIT
    log "stopping services"
    if ((${#pids[@]})); then
        kill -TERM "${pids[@]}" 2>/dev/null || true
        wait "${pids[@]}" 2>/dev/null || true
    fi
}

start_services() {
    if is_true "${ENABLE_ZELLIJ_WEB:-true}"; then
        prepare_zellij_web
        start_process zellij-web \
            gosu "${dev_user}" zellij web --start \
            --ip 0.0.0.0 \
            --port "${ZELLIJ_WEB_PORT}"
    fi

    if is_true "${ENABLE_OPENCODE:-true}"; then
        start_process opencode \
            gosu "${dev_user}" opencode serve \
            --hostname 0.0.0.0 \
            --port "${OPENCODE_PORT}"
    fi

    if is_true "${ENABLE_SSH:-true}"; then
        start_process sshd \
            /usr/sbin/sshd -D -e -f /etc/ssh/sshd_config \
            -o "Port=${SSH_PORT}"
    fi

    ((${#pids[@]})) || die "at least one service must be enabled"
}

# Exit as soon as any service stops so the container restart policy applies.
supervise() {
    local status=0
    wait -n "${pids[@]}" || status=$?
    log "a service exited with status ${status}"
    exit "${status}"
}

main() {
    check_environment
    map_user_ids
    prepare_home
    prepare_ssh

    export HOME="${dev_home}" USER="${dev_user}" LOGNAME="${dev_user}"

    trap shutdown TERM INT EXIT
    start_services
    supervise
}

main "$@"

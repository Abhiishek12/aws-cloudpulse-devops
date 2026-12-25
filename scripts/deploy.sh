#!/usr/bin/env bash
# ==============================================================================
# CloudPulse Zero-Downtime Blue-Green Deployment & Rollback Script
# Usage:
#   ./scripts/deploy.sh deploy [--branch main]
#   ./scripts/deploy.sh rollback
#   ./scripts/deploy.sh status
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
UPSTREAM_CONF="${PROJECT_ROOT}/nginx/conf.d/upstream.conf"
HISTORY_FILE="${PROJECT_ROOT}/.deploy_history"
LOCK_FILE="/tmp/cloudpulse-deploy.lock"

HEALTH_RETRIES=20
HEALTH_INTERVAL_SEC=2

log() {
    printf '[%s] [DEPLOY] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

die() {
    log "ERROR: $*" >&2
    exit 1
}

acquire_lock() {
    if command -v flock >/dev/null 2>&1; then
        exec 200>"${LOCK_FILE}"
        flock -n 200 || die "Another deployment is already in progress."
    fi
}

get_active_slot() {
    if grep -q 'api-green:8000' "${UPSTREAM_CONF}"; then
        echo "green"
    else
        echo "blue"
    fi
}

get_inactive_slot() {
    local active
    active="$(get_active_slot)"
    if [[ "${active}" == "blue" ]]; then
        echo "green"
    else
        echo "blue"
    fi
}

compose_cmd() {
    docker compose -f "${PROJECT_ROOT}/docker-compose.yml" "$@"
}

write_upstream() {
    local target_slot="$1"
    cat <<EOF > "${UPSTREAM_CONF}"
# Managed by scripts/deploy.sh for zero-downtime Blue-Green traffic switching.
upstream cloudpulse_api {
    server api-${target_slot}:8000 max_fails=3 fail_timeout=10s;
    keepalive 16;
}
EOF
}

wait_for_slot_health() {
    local slot="$1"
    local container_name="cloudpulse-api-${slot}"
    log "Running health checks against ${container_name}..."

    for ((i = 1; i <= HEALTH_RETRIES; i++)); do
        if docker exec "${container_name}" curl -fsS http://127.0.0.1:8000/api/ready >/dev/null 2>&1; then
            log "Health check passed on attempt ${i}/${HEALTH_RETRIES}."
            return 0
        fi
        sleep "${HEALTH_INTERVAL_SEC}"
    done

    log "Container logs from failed ${container_name}:"
    docker logs --tail 40 "${container_name}" || true
    return 1
}

reload_nginx() {
    docker exec cloudpulse-nginx nginx -t
    docker exec cloudpulse-nginx nginx -s reload
    log "Nginx reloaded cleanly with zero dropped connections."
}

switch_traffic() {
    local target_slot="$1"
    local previous_slot="$2"
    local version_tag="$3"

    write_upstream "${target_slot}"
    if ! reload_nginx; then
        log "Nginx config test failed; reverting upstream to ${previous_slot}..."
        write_upstream "${previous_slot}"
        reload_nginx || true
        die "Nginx reload failed during traffic switch."
    fi

    echo "$(date -u +'%Y-%m-%dT%H:%M:%SZ')|${target_slot}|${version_tag}" >> "${HISTORY_FILE}"
}

start_slot() {
    local slot="$1"
    local version_tag="$2"
    export APP_VERSION="${version_tag}"

    if [[ "${slot}" == "green" ]]; then
        compose_cmd --profile green up -d --build api-green
    else
        compose_cmd up -d --build api-blue
    fi
}

stop_slot() {
    local slot="$1"
    if [[ "${slot}" == "green" ]]; then
        compose_cmd --profile green stop api-green || true
    else
        compose_cmd stop api-blue || true
    fi
}

cmd_deploy() {
    local branch="${1:-main}"
    acquire_lock

    cd "${PROJECT_ROOT}"
    if [[ -d .git ]]; then
        log "Pulling latest code from origin/${branch}..."
        git fetch origin "${branch}" || log "Skipping git fetch (offline or no remote)."
        if git show-ref --verify --quiet "refs/remotes/origin/${branch}"; then
            git checkout "${branch}"
            git pull --ff-only origin "${branch}"
        fi
        VERSION_TAG="$(git rev-parse --short HEAD)"
    else
        VERSION_TAG="$(date -u +'%Y%m%d%H%M%S')"
    fi

    local active target
    active="$(get_active_slot)"
    target="$(get_inactive_slot)"

    log "Active slot: ${active} | Target slot: ${target} | Version: ${VERSION_TAG}"

    # Ensure stateful data services and Nginx edge are running
    compose_cmd up -d postgres redis
    start_slot "${target}" "${VERSION_TAG}"

    if ! wait_for_slot_health "${target}"; then
        log "Aborting deploy. Stopping unhealthy ${target} slot..."
        stop_slot "${target}"
        die "Deployment aborted; active traffic remains on ${active}."
    fi

    # Ensure Nginx container is running before reload
    compose_cmd up -d nginx
    switch_traffic "${target}" "${active}" "${VERSION_TAG}"

    log "Draining and stopping previous slot: ${active}"
    sleep 2
    stop_slot "${active}"

    log "Pruning dangling Docker build images..."
    docker image prune -f >/dev/null 2>&1 || true

    log "Deployment successful. Live traffic is now served by slot '${target}' (${VERSION_TAG})."
}

cmd_rollback() {
    acquire_lock
    local active target
    active="$(get_active_slot)"
    target="$(get_inactive_slot)"

    log "Rolling back traffic from '${active}' to '${target}'..."
    compose_cmd up -d postgres redis
    start_slot "${target}" "rollback"

    wait_for_slot_health "${target}" || die "Rollback target '${target}' failed health check."
    switch_traffic "${target}" "${active}" "rollback"
    stop_slot "${active}"

    log "Rollback complete. Active slot is now '${target}'."
}

cmd_status() {
    local active
    active="$(get_active_slot)"
    echo "Active Nginx upstream slot : ${active}"
    echo "Running containers:"
    compose_cmd --profile green ps
    if [[ -f "${HISTORY_FILE}" ]]; then
        echo "Recent deployments:"
        tail -n 5 "${HISTORY_FILE}"
    fi
}

usage() {
    cat <<'EOF'
CloudPulse Blue-Green Deploy CLI

Usage:
  ./scripts/deploy.sh deploy [branch]   Build and shift traffic to inactive slot
  ./scripts/deploy.sh rollback          Switch traffic back to standby slot
  ./scripts/deploy.sh status            Show active slot, containers, and history
EOF
}

main() {
    local action="${1:-}"
    case "${action}" in
        deploy)
            cmd_deploy "${2:-main}"
            ;;
        rollback)
            cmd_rollback
            ;;
        status)
            cmd_status
            ;;
        *)
            usage
            exit 1
            ;;
    esac
}

main "$@"

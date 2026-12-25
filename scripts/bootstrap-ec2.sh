#!/usr/bin/env bash
# ==============================================================================
# CloudPulse EC2 Zero-Touch Bootstrap & Linux Hardening Script
# Tested on: Ubuntu 22.04 / 24.04 LTS (EC2 User Data or manual root execution)
# ==============================================================================
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/cloudpulse}"
REPO_URL="${REPO_URL:-}"
DEPLOY_USER="${DEPLOY_USER:-deploy}"
SWAP_SIZE="${SWAP_SIZE:-2G}"
LOG_FILE="/var/log/cloudpulse-bootstrap.log"

exec > >(tee -a "${LOG_FILE}") 2>&1

log() {
    printf '[%s] [BOOTSTRAP] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        echo "ERROR: Run bootstrap-ec2.sh as root (or via EC2 User Data)." >&2
        exit 1
    fi
}

setup_swap() {
    if swapon --show | grep -q '/swapfile'; then
        log "Swap already configured."
        return
    fi
    log "Creating ${SWAP_SIZE} swapfile for low-memory EC2 resilience..."
    fallocate -l "${SWAP_SIZE}" /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    if ! grep -q '/swapfile' /etc/fstab; then
        echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi
}

install_packages() {
    log "Updating apt index and installing base security/ops packages..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    apt-get upgrade -y
    apt-get install -y \
        ca-certificates curl git jq unzip gnupg lsb-release \
        ufw fail2ban unattended-upgrades logrotate awscli
}

install_docker() {
    if command -v docker >/dev/null 2>&1; then
        log "Docker already installed: $(docker --version)"
        return
    fi
    log "Installing Docker Engine and Docker Compose plugin..."
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc

    local arch codename
    arch="$(dpkg --print-architecture)"
    # shellcheck disable=SC1091
    codename="$(. /etc/os-release && echo "${VERSION_CODENAME}")"
    echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${codename} stable" \
        > /etc/apt/sources.list.d/docker.list

    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    systemctl enable --now docker
}

configure_deploy_user() {
    if ! id "${DEPLOY_USER}" >/dev/null 2>&1; then
        log "Creating non-root deploy user '${DEPLOY_USER}'..."
        useradd -m -s /bin/bash "${DEPLOY_USER}"
    fi
    usermod -aG docker "${DEPLOY_USER}"

    # Copy authorized SSH keys from ubuntu/ec2-user if present
    local src_keys=""
    for candidate in /home/ubuntu/.ssh/authorized_keys /root/.ssh/authorized_keys; do
        if [[ -f "${candidate}" ]]; then
            src_keys="${candidate}"
            break
        fi
    done

    if [[ -n "${src_keys}" ]]; then
        install -d -m 700 -o "${DEPLOY_USER}" -g "${DEPLOY_USER}" "/home/${DEPLOY_USER}/.ssh"
        cp "${src_keys}" "/home/${DEPLOY_USER}/.ssh/authorized_keys"
        chown "${DEPLOY_USER}:${DEPLOY_USER}" "/home/${DEPLOY_USER}/.ssh/authorized_keys"
        chmod 600 "/home/${DEPLOY_USER}/.ssh/authorized_keys"
    fi
}

harden_ssh_and_firewall() {
    log "Hardening SSH configuration and enabling UFW + fail2ban..."
    cat <<'EOF' > /etc/ssh/sshd_config.d/99-cloudpulse-hardening.conf
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
X11Forwarding no
MaxAuthTries 4
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
    sshd -t
    if systemctl is-active --quiet ssh; then
        systemctl reload ssh
    else
        systemctl reload sshd
    fi

    ufw default deny incoming
    ufw default allow outgoing
    ufw allow 22/tcp comment 'SSH'
    ufw allow 80/tcp comment 'HTTP Nginx'
    ufw allow 443/tcp comment 'HTTPS Nginx'
    ufw --force enable

    systemctl enable --now fail2ban
}

apply_sysctl_hardening() {
    log "Applying kernel network hardening via sysctl..."
    cat <<'EOF' > /etc/sysctl.d/99-cloudpulse.conf
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
EOF
    sysctl --system >/dev/null
}

setup_application() {
    install -d -o "${DEPLOY_USER}" -g "${DEPLOY_USER}" "${APP_DIR}"
    if [[ -n "${REPO_URL}" && ! -d "${APP_DIR}/.git" ]]; then
        log "Cloning repository ${REPO_URL} into ${APP_DIR}..."
        su - "${DEPLOY_USER}" -c "git clone '${REPO_URL}' '${APP_DIR}'"
    fi

    if [[ -f "${APP_DIR}/.env.example" && ! -f "${APP_DIR}/.env" ]]; then
        cp "${APP_DIR}/.env.example" "${APP_DIR}/.env"
        chown "${DEPLOY_USER}:${DEPLOY_USER}" "${APP_DIR}/.env"
        chmod 600 "${APP_DIR}/.env"
    fi

    if [[ -f "${APP_DIR}/docker-compose.yml" ]]; then
        log "Starting CloudPulse Docker Compose stack..."
        su - "${DEPLOY_USER}" -c "cd '${APP_DIR}' && docker compose up -d --build"
    fi
}

main() {
    require_root
    setup_swap
    install_packages
    install_docker
    configure_deploy_user
    harden_ssh_and_firewall
    apply_sysctl_hardening
    setup_application
    log "Bootstrap complete. CloudPulse host is hardened and ready."
}

main "$@"

#!/usr/bin/env bash

install_server() {
    sudo apt install -y openssh-server unattended-upgrades rsync poppler-utils
    # Some Ubuntu versions use socket activation for OpenSSH.
    if systemctl is-enabled --quiet ssh.socket; then
        sudo systemctl start ssh.socket
    else
        sudo systemctl enable --now ssh.service
    fi
    sudo loginctl enable-linger "$USER"
    sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target

    # Keep Ubuntu's update origins and reboot policy. Only set the daily schedule.
    sudo tee /etc/apt/apt.conf.d/52dotfiles-upgrades >/dev/null <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
    sudo systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
    install_tailscale
}

install_tailscale() {
    if ! command -v tailscale >/dev/null; then
        curl -fsSL https://tailscale.com/install.sh | sh
    fi
    sudo systemctl enable --now tailscaled.service
    if ! sudo tailscale status >/dev/null 2>&1; then
        sudo tailscale up
    fi
    # Let user services configure Tailscale Serve.
    sudo tailscale set --operator="$USER"
}

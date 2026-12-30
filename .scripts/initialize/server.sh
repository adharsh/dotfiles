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
    configure_job_path
    sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target

    # Keep Ubuntu's update origins and reboot policy. Only set the daily schedule.
    sudo tee /etc/apt/apt.conf.d/52dotfiles-upgrades >/dev/null <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
    sudo systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
    # Let user services configure Tailscale Serve.
    sudo tailscale set --operator="$USER"
}

configure_job_path() {
    # User services don't source .bashrc. Load after Ubuntu's 99-environment.conf
    # and use fnm's stable default instead of a temporary per-shell directory.
    mkdir -p "$HOME/.config/environment.d"
    cat > "$HOME/.config/environment.d/99-z-job-path.conf" <<'EOF'
PATH=${HOME}/.local/bin:${HOME}/.local/share/pnpm/bin:${HOME}/.local/share/fnm/aliases/default/bin:${HOME}/bin:${PATH}
EOF
    systemctl --user daemon-reload
}

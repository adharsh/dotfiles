#!/usr/bin/env bash
# This file can be downloaded on its own. It checks out the rest into ~/dotfiles.

set -Ee -o pipefail

usage() {
    cat <<'EOF'
Usage: bash initialize.sh [--base] [--server] [--gpu] [--gui] [--dry-run]

With no layer flags, install everything, including the always-on server settings.
With flags, install base plus the selected layers in the order below.

  --base      Shell, Git, Tailscale, terminal utilities, development and AI tools
  --server    OpenSSH, Tailscale operator, automatic updates, lingering and no sleep
  --gpu       16 GiB swap minimum, NVIDIA driver, CUDA checks, profiling tools and ML environment
  --gui       i3, browsers, editors and graphical apps (also STT with --gpu)
  --dry-run   Print the steps without changing anything
  -h, --help  Show this help
EOF
}

configure_git() {
    local key="$HOME/.ssh/id_ed25519"
    git config --global user.email "adharsh.babu@gmail.com"
    git config --global user.name "Adharsh Babu"
    git config --global core.editor vim
    git config --global init.defaultBranch master

    if [[ ! -f "$key" && ! -f "$key.pub" ]]; then
        (umask 077; mkdir -p "$HOME/.ssh")
        ssh-keygen -t ed25519 -C "$(git config --global user.email)" -f "$key" -N ""
        if [[ -n "${DISPLAY:-}" ]] && command -v xclip >/dev/null && xclip -selection clipboard <"$key.pub"; then
            echo "Public SSH key copied to the clipboard."
        else
            cat "$key.pub"
        fi
        read -rp "Add the public key at https://github.com/settings/keys and press Enter. "
    fi
}

bootstrap() {
    sudo apt update
    sudo apt upgrade -y
    sudo apt install -y git openssh-client ca-certificates curl
    configure_git
    if [[ ! -d "$HOME/dotfiles" ]]; then
        git clone git@github.com:adharsh/dotfiles.git "$HOME/dotfiles"
    fi

    local module
    for module in base server gpu gui; do
        # shellcheck source=/dev/null
        source "$HOME/dotfiles/.scripts/initialize/$module.sh"
    done
}

main() {
    local all=true server=false gpu=false gui=false dry_run=false arg
    for arg in "$@"; do
        case "$arg" in
            --base) ;;
            --server) server=true ;;
            --gpu) gpu=true ;;
            --gui|--desktop) gui=true ;;
            --dry-run) dry_run=true; continue ;;
            -h|--help) usage; return ;;
            *) echo "Unknown option: $arg" >&2; usage >&2; return 2 ;;
        esac
        all=false
    done
    if $all; then
        server=true
        gpu=true
        gui=true
    fi

    local step steps=(bootstrap install_base)
    if $server; then steps+=(install_server); fi
    if $gpu || $gui; then steps+=(install_miniforge); fi
    if $gpu; then steps+=(ensure_gpu_swap install_gpu); fi
    if $gui; then steps+=(install_gui); fi
    if $gpu && $gui; then steps+=(configure_graphical_gpu_tools install_stt); fi

    if $dry_run; then
        printf '%s\n' "${steps[@]}"
        return
    fi
    if [[ "$PWD" != "$HOME" ]]; then
        echo "Run initialize.sh from your home directory." >&2
        return 1
    fi

    if [[ -d "$HOME/dotfiles" && ! -f "$HOME/dotfiles/.scripts/initialize/gui.sh" ]]; then
        echo "Update ~/dotfiles first. Its checkout is missing the GUI installer module." >&2
        return 1
    fi

    trap 'echo "Error in ${BASH_SOURCE[0]} on line $LINENO (exit code $?)" >&2' ERR
    for step in "${steps[@]}"; do
        printf '\n==> %s\n' "$step"
        if [[ "$step" == install_base ]]; then
            install_base "$server"
        else
            "$step"
        fi
    done
    echo "Setup complete. Reboot to pick up the changes."
}

main "$@"

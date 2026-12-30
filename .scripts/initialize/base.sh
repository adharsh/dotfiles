#!/usr/bin/env bash

install_base() {
    local is_server=${1:-false}
    sudo apt install -y vim tmux gh ripgrep silversearcher-ag jq tree ncdu htop \
        build-essential shellcheck python3 python3-requests wget gpg unzip p7zip-full zstd expect
    check_firmware
    link_dotfiles .bashrc .profile .vimrc .tmux.conf .aider.conf.yml bin/{dfm,cl,csvfmt,rf,subtasks}

    if ! gh auth status >/dev/null 2>&1; then
        gh auth login --web
    fi
    gh auth setup-git

    install_fzf
    install_node
    install_uv
    install_ai_tools
    install_tailscale "$is_server"
}

install_tailscale() {
    local is_server=${1:-false}
    local -a flags=()
    if ! command -v tailscale >/dev/null; then
        curl -fsSL https://tailscale.com/install.sh | sh
        # Only set defaults on a new install. A base rerun may be over SSH.
        if [[ "$is_server" == false ]]; then
            flags+=(--shields-up)
        fi
    fi
    sudo systemctl enable --now tailscaled.service
    if ! sudo tailscale status >/dev/null 2>&1; then
        sudo tailscale up "${flags[@]}"
    fi
}

check_firmware() {
    local update_firmware
    sudo apt install -y fwupd
    fwupdmgr refresh --force || true
    if fwupdmgr get-updates; then
        read -rp "Apply firmware updates now? Only do this while plugged into power. [y/N] " update_firmware
        if [[ "$update_firmware" =~ ^[Yy]$ ]]; then
            sudo fwupdmgr update
            read -rp "Firmware update finished or was staged. Reboot if prompted, then rerun the same command."
            exit 0
        fi
    fi
}

# Use relative links like Stow so a later GUI install can adopt them.
# Save existing files once. A repeat run also works when ~/bin already links to dotfiles/bin.
link_dotfiles() {
    local file
    mkdir -p "$HOME/bin"
    for file in "$@"; do
        if [[ ! "$HOME/$file" -ef "$HOME/dotfiles/$file" ]]; then
            ln -srT --backup=numbered "$HOME/dotfiles/$file" "$HOME/$file"
        fi
    done
}

install_fzf() {
    # fzf: https://github.com/junegunn/fzf#using-git
    # Options from ~/.fzf/install --help: --no-update-rc, since .bashrc (dotfiles) already sources the ~/.fzf.bash this writes.
    if ! command -v fzf >/dev/null 2>&1; then
        [[ -d "$HOME/.fzf" ]] || git clone --depth 1 https://github.com/junegunn/fzf.git "$HOME/.fzf"
        "$HOME/.fzf/install" --key-bindings --completion --no-update-rc
    fi
}

install_node() {
    # .bashrc already initializes fnm and pnpm. Keep the installers from editing it.
    export PATH="$HOME/.local/share/fnm:$PATH"
    if [ ! -x "$HOME/.local/share/fnm/fnm" ]; then
        curl -fsSL https://fnm.vercel.app/install | bash -s -- --skip-shell
    fi
    eval "$(fnm env --shell bash)"
    # The default follows the newest LTS: default links to the lts-latest alias, which each fnm install --lts moves.
    fnm install --lts
    fnm default lts-latest
    # The default's own bin, so installs below don't record fnm's per-shell fnm_multishells path, which vanishes
    export PATH="$HOME/.local/share/fnm/aliases/default/bin:$PATH"

    # Check the standalone binary even if a Corepack shim is on PATH.
    export PNPM_HOME="$HOME/.local/share/pnpm"
    export PATH="$PNPM_HOME/bin:$PATH"
    if [ ! -x "$PNPM_HOME/bin/pnpm" ]; then
        curl -fsSL https://get.pnpm.io/install.sh | env PNPM_NO_MODIFY_PATH=1 sh -
    fi
}

install_uv() {
    # The shell dotfiles add this path for future logins.
    export PATH="$HOME/.local/bin:$PATH"
    if ! command -v uv >/dev/null 2>&1; then
        curl -LsSf https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh
    fi

    # Install yt-dlp with its extras: default adds the optional packages yt-dlp recommends (YouTube's
    # challenge solver among them), curl-cffi lets it pass as a browser on sites that block scripts.
    # Checks uv's record of the install, so a plain install without the extras gets replaced.
    if ! grep -qs 'curl-cffi' "$HOME/.local/share/uv/tools/yt-dlp/uv-receipt.toml"; then
        uv tool install --force "yt-dlp[default,curl-cffi]"
    fi
}

install_ai_tools() {
    local agy_installer
    if ! command -v codex >/dev/null 2>&1; then
        pnpm add -g @openai/codex
    fi

    # Only agy's inner install command accepts the flags that protect .bashrc.
    if [ ! -x "$HOME/.local/bin/agy" ]; then
        agy_installer=$(curl -fsSL https://antigravity.google/cli/install.sh)
        # shellcheck disable=SC2001,SC2016 # $BINARY_PATH is the installer's text, not this script's variable
        agy_installer=$(sed 's/"\$BINARY_PATH" install || true/"$BINARY_PATH" install --skip-path --skip-aliases || true/' <<<"$agy_installer")
        if ! grep -qF 'install --skip-path --skip-aliases || true' <<<"$agy_installer"; then
            read -rp "agy's installer changed, so it may add a PATH line to .bashrc. Check git diff in ~/dotfiles after it runs."
        fi
        bash <<<"$agy_installer"
    fi
}

install_miniforge() {
    # Installing conda via Miniforge: https://github.com/conda-forge/miniforge#unix-like-platforms-macos-linux--wsl
    # -b (batch) skips the prompts and conda init, which would add its block to .bashrc; .bashrc (dotfiles) loads conda lazily.
    local conda_bin="$HOME/miniforge3/bin/conda"
    if [ ! -x "$conda_bin" ]; then
        curl -fLO https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Linux-x86_64.sh
        bash Miniforge3-Linux-x86_64.sh -b -p "$HOME/miniforge3"
        rm Miniforge3-Linux-x86_64.sh
    fi
    "$conda_bin" config --set auto_activate_base false

    # Initialize conda for this script (lazy-loaded in .bashrc, so we do it explicitly here)
    eval "$("$conda_bin" shell.bash hook)"
}

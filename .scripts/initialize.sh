#!/bin/bash

# Run from home directory (curl preferred):
# wget -vO initialize.sh https://raw.githubusercontent.com/adharsh/dotfiles/refs/heads/master/.scripts/initialize.sh && bash initialize.sh
# curl -o initialize.sh https://raw.githubusercontent.com/adharsh/dotfiles/refs/heads/master/.scripts/initialize.sh && bash initialize.sh

# Stop script if any command fails
set -ex
trap 'echo "Error on line $LINENO (exit code $?)"' ERR

# Script must only run from home directory
if [ "$PWD" != "$HOME" ]; then
    echo "Error: Not in home directory. Current directory is $PWD"
    exit 1
fi

# Update & upgrade apt repos
sudo apt update -y
sudo apt upgrade -y

# Check firmware updates
sudo apt install -y fwupd
fwupdmgr refresh --force || true
if fwupdmgr get-updates; then
    read -rp "Apply firmware updates now? Only do this while plugged into power. [y/N] " update_firmware
    if [[ "$update_firmware" =~ ^[Yy]$ ]]; then
        sudo fwupdmgr update
        read -rp "Firmware update finished or was staged. Reboot if prompted, then rerun initialize.sh."
        exit 0
    fi
fi

# Install Nvidia Driver
if ! command -v nvidia-smi >/dev/null 2>&1 || ! nvidia-smi >/dev/null 2>&1; then
    sudo apt install -y ubuntu-drivers-common
    ubuntu-drivers devices
    sudo ubuntu-drivers install
    read -rp $'NVIDIA driver was installed or repaired with ubuntu-drivers.
    Reboot, verify that nvidia-smi works, then rerun initialize.sh.'
    exit 0
fi

# Install bare minimum utilities
sudo apt install -y git xclip vim vim-gtk3 stow curl # Installing vim-gtk3 so yanks go into clipboard

# Install Chrome
if ! command -v google-chrome >/dev/null 2>&1; then
    curl -o google-chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
    sudo apt install -y ./google-chrome.deb
    rm google-chrome.deb
    # Dark Mode for default profile
    read -rp $'1. Sign in and sync. \n2. Set chrome://flags Auto Dark Mode for Web Contents to Enabled.'
    read -rp "Go to chrome://settings/performance, set memory saver on, to maximum."
    # Light Mode profile / dev-profile, only after signing in to default profile since that will be copied over
    cp -r "$HOME/.config/google-chrome/Default" "$HOME/.config/google-chrome/dev-profile"
fi

# Install Brave browser
if ! command -v brave-browser-stable >/dev/null 2>&1; then
    curl -fsS https://dl.brave.com/install.sh | sh
fi


# Install VSCode
if ! command -v /usr/bin/code >/dev/null 2>&1; then
    wget -O vscode.deb "https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-x64"
    sudo apt install -y ./vscode.deb
    rm vscode.deb
    # Custom CSS and JS Loader for pretty-ts-errors-hack.css
    # Follow more details here: 
    # - https://github.com/yoavbls/pretty-ts-errors/blob/HEAD/docs/hide-original-errors.md
    # - https://marketplace.visualstudio.com/items?itemName=yoavbls.pretty-ts-errors
    # - https://marketplace.visualstudio.com/items?itemName=be5invis.vscode-custom-css
    # Custom CSS and JS
    # SPECIAL NOTE: If Visual Studio Code complains about that it is corrupted, simply click “Don't show again”.
    # NOTE: Every time after Visual Studio Code is updated, please re-enable Custom CSS.
    # NOTE: Every time you change the configuration, please re-enable Custom CSS.
    sudo chown -R "$(whoami)" "$(which code)"
    sudo chown -R "$(whoami)" /usr/share/code
    read -rp "Activate command in VSCode: Reload Custom CSS and JS"
fi

# Setup ssh keys
git config --global user.email "adharsh.babu@gmail.com"
git config --global user.name "Adharsh Babu"
git config --global core.editor "vim"
git config --global init.defaultBranch master
if [ ! -f "$HOME/.ssh/id_ed25519.pub" ]; then
    ssh-keygen -t ed25519 -C "adharsh.babu@gmail.com" -f "$HOME/.ssh/id_ed25519" -N "" < /dev/null
    xclip -selection clipboard < "$HOME/.ssh/id_ed25519.pub"
    read -rp "Public ssh key copied to clipboard. Paste into Github ssh keys: https://github.com/settings/keys"
fi

# Install dotfiles
if [ ! -d "$HOME/dotfiles" ]; then
    git clone git@github.com:adharsh/dotfiles.git "$HOME/dotfiles"
fi

# Create .api_keys file
if [ ! -f "$HOME/dotfiles/.api_keys" ]; then
    PROMPT=$(cat <<EOM
export OPENAI_API_KEY=
export CLOCKIFY_API_KEY=
EOM
    )
    echo "$PROMPT" > "$HOME/dotfiles/.api_keys"
    chmod 600 "$HOME/dotfiles/.api_keys"
    read -rp "Populate .api_keys file: https://platform.openai.com/api-keys https://console.anthropic.com/settings/keys https://app.clockify.me/user/preferences#advanced"
    source "$HOME/dotfiles/.api_keys"
fi
chmod 600 "$HOME/dotfiles/.api_keys"

# Create .screenshot_save_config
touch "$HOME/dotfiles/.screenshot_save_config"

# Install configurations
rm -f "$HOME/.bashrc" "$HOME/.profile"
chmod +x "$HOME/dotfiles/bin/"*
"$HOME/dotfiles/bin/dfm" link

# Install CUDA (after stowing .bashrc for updated PATH and LD_LIBRARY_PATH)
if ! command -v nvcc >/dev/null 2>&1; then
    read -rp $'Error: Cuda not installed or nvcc not found.
    1. Install CUDA: https://developer.nvidia.com/cuda-downloads 
    2. Reboot or Ctrl+c and source ~/.bashrc or open new shell session.'
    exit 1
fi
if ! command -v ncu-ui >/dev/null 2>&1; then
    read -rp $'Error: Nsight Compute not found.
    1. Install CUDA: https://developer.nvidia.com/cuda-downloads 
    2. Reboot or Ctrl+c and source ~/.bashrc or open new shell session.'
    exit 1
fi
if ! command -v nsys-ui >/dev/null 2>&1; then
    read -rp $'Error: Nsight Systems not found.
    1. Install CUDA: https://developer.nvidia.com/cuda-downloads
    2. Reboot or Ctrl+c and source ~/.bashrc or open new shell session.'
    exit 1
fi

# Allow non-root users to use ncu (Nsight Compute) without sudo
if [ ! -f /etc/modprobe.d/nvidia-profiling.conf ]; then
    sudo tee /etc/modprobe.d/nvidia-profiling.conf <<'EOF'
options nvidia NVreg_RestrictProfilingToAdminUsers=0
EOF
    sudo update-initramfs -u -k all
    read -rp "Reboot for nvidia-profiling.conf to take effect, then rerun initialize.sh."
    exit 0
fi
if ! grep -q 'RmProfilingAdminOnly: 0' /proc/driver/nvidia/params 2>/dev/null; then
    read -rp "Error: ncu still requires sudo. Verify /etc/modprobe.d/nvidia-profiling.conf exists and reboot."
    exit 1
fi

# Install general packages
packages=(
    gnome-themes-extra gnome-icon-theme
    i3 xss-lock xdotool xautomation x11-utils silversearcher-ag maim udiskie blueman ripgrep curl arandr tree jq gpick
    xpad dunst p7zip-full gnome-sound-recorder pulseaudio pulseaudio-utils pavucontrol zstd xdot yad audacity expect xterm ffmpeg
    valgrind kcachegrind heaptrack heaptrack-gui massif-visualizer hotspot
    stress-ng gnome-system-monitor ncdu
    xournalpp libreoffice
    obs-studio cheese
    gpg
    build-essential autoconf libssl-dev libyaml-dev zlib1g-dev libffi-dev libgmp-dev rustc # For rbenv
    ca-certificates wget
    shellcheck
    tmux
    gh
    feh
    pdfarranger
    kdeconnect
)
sudo apt install -y "${packages[@]}"

# Install Ookla Speedtest CLI
if ! dpkg-query -W -f='${Status}' speedtest 2>/dev/null | grep -q '^install ok installed$'; then
    if dpkg-query -W -f='${Status}' speedtest-cli 2>/dev/null | grep -q '^install ok installed$'; then
        sudo apt remove -y speedtest-cli
    fi
    curl -fsSL https://packagecloud.io/install/repositories/ookla/speedtest-cli/script.deb.sh | sudo bash
    sudo apt install -y speedtest
fi

# Authenticate GitHub CLI
if ! gh auth status >/dev/null 2>&1; then
    gh auth login --web
fi

# Install latest version of CMake for CUDA compatibility, from Kitware's apt repository: https://apt.kitware.com
# Only once: after that, apt upgrade keeps it current, so reruns don't remove and reinstall cmake.
if [ ! -f /etc/apt/sources.list.d/kitware.list ]; then
    sudo apt remove -y --purge --auto-remove cmake
    test -f /usr/share/doc/kitware-archive-keyring/copyright ||
    wget -O - https://apt.kitware.com/keys/kitware-archive-latest.asc 2>/dev/null | gpg --dearmor - | sudo tee /usr/share/keyrings/kitware-archive-keyring.gpg >/dev/null
    echo 'deb [signed-by=/usr/share/keyrings/kitware-archive-keyring.gpg] https://apt.kitware.com/ubuntu/ jammy main' | sudo tee /etc/apt/sources.list.d/kitware.list >/dev/null
    sudo apt update -y
    test -f /usr/share/doc/kitware-archive-keyring/copyright ||
    sudo rm /usr/share/keyrings/kitware-archive-keyring.gpg
    sudo apt install -y kitware-archive-keyring
    sudo apt update -y
    sudo apt install -y cmake
fi

# Add $USER to video group so you don't need sudo to run brightnessctl
sudo apt install -y brightnessctl
sudo usermod -aG video "$USER"

# xcape
# Linux: https://github.com/alols/xcape
# Windows: https://gist.github.com/tanyuan/55bca522bf50363ae4573d4bdcf06e2e
if ! command -v xcape >/dev/null 2>&1; then
    sudo apt install -y gcc make pkg-config libx11-dev libxtst-dev libxi-dev
    git clone git@github.com:adharsh/xcape.git "$HOME/.xcape"
    (cd "$HOME/.xcape" && make && sudo make install)
fi

# srandrd: reruns .scripts/dynamic_monitors.sh when a monitor is plugged in or pulled out (started in .xsessionrc)
# https://github.com/jceb/srandrd (not in apt). Its make install also rebuilds the man page, which needs asciidoc.
if ! command -v srandrd >/dev/null 2>&1; then
    sudo apt install -y gcc make libx11-dev libxrandr-dev libxinerama-dev
    git clone git@github.com:jceb/srandrd.git "$HOME/.srandrd"
    (cd "$HOME/.srandrd" && make && sudo install -m 755 srandrd /usr/local/bin/)
fi

# fzf: https://github.com/junegunn/fzf#using-git
# Options from ~/.fzf/install --help: --no-update-rc, since .bashrc (dotfiles) already sources the ~/.fzf.bash this writes.
if ! command -v fzf >/dev/null 2>&1; then
    git clone --depth 1 git@github.com:junegunn/fzf.git "$HOME/.fzf"
    "$HOME/.fzf/install" --key-bindings --completion --no-update-rc
fi

# caffeine, activate on start
if ! command -v caffeine >/dev/null 2>&1; then
    sudo apt install -y caffeine
    bash "$HOME/dotfiles/.scripts/caffeine-indicator-fix.sh"
fi

# Web Dev: fnm (like nvm but faster, switches between versions of Node.js), pnpm (npm but faster)
# fnm: https://github.com/Schniz/fnm#installation. --skip-shell, since without it the installer appends its
# loader to ~/.bashrc on every run, and .bashrc (dotfiles) already has it.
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

# pnpm: https://pnpm.io/installation. pnpm 12 is its own executable, not tied to a version of Node.js,
# unlike Corepack's pnpm (and Node.js 25+ no longer ships Corepack). PNPM_NO_MODIFY_PATH, since
# .bashrc (dotfiles) already sets PNPM_HOME and PATH. Checks the path, since a Corepack pnpm may be on PATH.
export PNPM_HOME="$HOME/.local/share/pnpm"
export PATH="$PNPM_HOME/bin:$PATH"
if [ ! -x "$PNPM_HOME/bin/pnpm" ]; then
    curl -fsSL https://get.pnpm.io/install.sh | env PNPM_NO_MODIFY_PATH=1 sh -
fi
# pnpm global packages
## Markdown to Anki custom plugin (keep its libraries in one pnpm 12 install group)
pnpm add -g markdown-it,@iktakahiro/markdown-it-katex,highlight.js

# Enable pnpm maintenance timers (daily update of pnpm and global packages, weekly store prune), the lid dot spelling adhar.sh in Morse,
# the Claude Code / Antigravity / Codex sessions in the bar (list ssh hosts to include in ~/.config/agent-sessions/hosts),
# a notification naming the key that cancelled a Print screenshot, to take it again,
# and, on battery, nvitop frozen so the GPU can sleep, and a popup asking before ending anything else that keeps it awake.
# browser-tab-watchdog.timer (kill tabs over 1 GB) is left off, since Brave manages its memory well enough.
# To turn it back on, with the address and title of each killed tab in its log and notifications:
#   1. systemctl --user enable --now browser-tab-watchdog.timer
#   2. In brave://extensions, turn on "Tab death log". If it isn't listed, turn on Developer mode, click Load unpacked,
#      and pick ~/dotfiles/.scripts/tab-death-log/extension. Its native-messaging host is registered below.
#      It also logs tabs the kernel kills when memory runs out, to ~/.local/share/browser-tab-watchdog/tab-deaths.jsonl.
systemctl --user daemon-reload
systemctl --user enable --now pnpm-update.timer pnpm-store-prune.timer lid-dot-morse.service agent-sessions.service \
    print-cancel-watch.service gpu-battery-guard.service

# Register the native-messaging host the "Tab death log" extension writes its log through (see the watchdog note above).
tab_death_log_id=dcjfoojbngpfblbeimgekeclipamndbj # Fixed by the "key" in the extension's manifest.json
brave_dir="$HOME/.config/BraveSoftware/Brave-Browser"
mkdir -p "$brave_dir/NativeMessagingHosts"
jq -n --arg path "$HOME/dotfiles/.scripts/tab-death-log/host.py" --arg id "$tab_death_log_id" \
    '{name: "dotfiles.tab_death_log", description: "Appends Brave tabs whose page process died to ~/.local/share/browser-tab-watchdog/tab-deaths.jsonl",
      path: $path, type: "stdio", allowed_origins: ["chrome-extension://\($id)/"]}' \
    > "$brave_dir/NativeMessagingHosts/dotfiles.tab_death_log.json"

# Install copyq clipboard manager
if ! command -v copyq >/dev/null 2>&1; then
    sudo add-apt-repository -y ppa:hluk/copyq
    sudo apt update
    sudo apt install -y copyq
fi

# Install stt: dictation and meeting notes on the GPU. Its hotkeys are in the i3 config, and its
# settings and analysis prompt in .config/stt, linked by dfm above, so setup.sh keeps them.
# setup.sh needs CUDA, cmake, copyq and the packages above; the first run builds for 15-30 min.
if [ ! -d "$HOME/workspace/stt" ]; then
    mkdir -p "$HOME/workspace"
    git clone git@github.com:adharsh/stt.git "$HOME/workspace/stt"
fi
if ! "$HOME/workspace/stt/stt" check >/dev/null 2>&1; then
    "$HOME/workspace/stt/setup.sh"
fi

# Install uv: https://docs.astral.sh/uv/getting-started/installation/. UV_NO_MODIFY_PATH, since .bashrc and
# .profile (dotfiles) already put ~/.local/bin on PATH. Added here too, for uv and the tools it installs below.
export PATH="$HOME/.local/bin:$PATH"
if ! command -v uv >/dev/null 2>&1; then
    curl -LsSf https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh
fi

# Install nvitop. Checks for uv's install, not for an nvitop command: ~/bin/nvitop is the dotfiles
# wrapper that runs it, so that command exists before nvitop does.
if [ ! -x "$HOME/.local/share/uv/tools/nvitop/bin/python" ]; then
    uv tool install nvitop
fi

# Install yt-dlp with its extras: default adds the optional packages yt-dlp recommends (YouTube's
# challenge solver among them), curl-cffi lets it pass as a browser on sites that block scripts.
# Checks uv's record of the install, so a plain install without the extras gets replaced.
if ! grep -qs 'curl-cffi' "$HOME/.local/share/uv/tools/yt-dlp/uv-receipt.toml"; then
    uv tool install --force "yt-dlp[default,curl-cffi]"
fi

# Let your group read the CPU's energy counter, for nvitop's CPU POWER chart. Linux makes it
# root-only since the PLATYPUS power side channel (2020): with it, a program running as you can
# find where the kernel sits in memory, a step toward root. Little risk here, as such a program
# could already get root by waiting for your next sudo.
if [ ! -f /etc/udev/rules.d/90-rapl-energy.rules ]; then
    sudo tee /etc/udev/rules.d/90-rapl-energy.rules >/dev/null <<EOF
SUBSYSTEM=="powercap", KERNEL=="intel-rapl:*", RUN+="/bin/chgrp $(id -gn) /sys%p/energy_uj", RUN+="/bin/chmod g+r /sys%p/energy_uj"
EOF
    sudo udevadm trigger --subsystem-match=powercap --action=add
fi

# Install sgpt. Not sgpt --install-integration: .bashrc (dotfiles) already has its integration, with custom history lines.
if ! command -v sgpt >/dev/null 2>&1; then
    uv tool install shell-gpt --with litellm
    sgpt --install-functions
fi


# Installing conda via Miniforge: https://github.com/conda-forge/miniforge#unix-like-platforms-macos-linux--wsl
# -b (batch) skips the prompts and conda init, which would add its block to .bashrc; .bashrc (dotfiles) loads conda lazily.
CONDA_BIN="$HOME/miniforge3/bin/conda"
if [ ! -x "$CONDA_BIN" ]; then
    curl -L -O https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Linux-x86_64.sh
    bash Miniforge3-Linux-x86_64.sh -b -p "$HOME/miniforge3"
    rm Miniforge3-Linux-x86_64.sh
fi
"$CONDA_BIN" config --set auto_activate_base false

# Initialize conda for this script (lazy-loaded in .bashrc, so we do it explicitly here)
eval "$("$CONDA_BIN" shell.bash hook)"

## Basic
if [ ! -d "$("$CONDA_BIN" info --base)/envs/basic" ]; then
    conda create -n basic python -y
    conda activate basic
    pip_packages=(
        jupyterlab matplotlib pandas mypy shortuuid genanki loguru nbdime black isort ipywidgets gdown
        google-auth-oauthlib google-auth-httplib2 google-api-python-client tenacity
    )
    uv pip install "${pip_packages[@]}"
    nbdime config-git --enable --global
    conda deactivate
fi

## Installing cling: C++ jupyter kernel
if [ ! -d "$("$CONDA_BIN" info --base)/envs/cling" ]; then
    conda create -n cling python -y
    conda activate cling
    conda install -y xeus-cling -c conda-forge
    uv pip install jupyterlab
    conda deactivate
fi


## For VSCode Extension: Latex Sympy Calculator
if [ ! -d "$("$CONDA_BIN" info --base)/envs/latex_sympy_calculator" ]; then
    conda create -n latex_sympy_calculator python=3.11 -y
    conda activate latex_sympy_calculator
    uv pip install latex2sympy2 Flask
    conda deactivate
fi

## Installing ML libraries: PyTorch
if [ ! -d "$("$CONDA_BIN" info --base)/envs/ml" ]; then
    sudo apt install -y libcairo2-dev # for pycairo
    conda create -n ml python=3.12 -y
    conda activate ml
    uv pip install torch
    if ! python3 -c "import torch; exit(0 if torch.cuda.is_available() else 1)"; then
        read -rp "CUDA is not available."
        exit 1
    fi
    pip_packages=(
        torchmetrics torchtext torchvision torchaudio tensorboard torch-tb-profiler
        triton "kernel_tuner[cuda]"
        jupyterlab pandas tokenizers datasets altair matplotlib
        jaxtyping pycairo
    )
    uv pip install "${pip_packages[@]}"

    [ -d "$HOME/.triton-viz" ] && rm -rf "$HOME/.triton-viz"
    git clone git@github.com:Deep-Learning-Profiling-Tools/triton-viz.git "$HOME/.triton-viz"
    (cd .triton-viz && uv pip install -e .)
    conda deactivate
fi

# Install Bazel
if [ ! -f "$HOME/bin/bazel" ]; then
    wget -O "$HOME/bin/bazel" https://github.com/bazelbuild/bazelisk/releases/latest/download/bazelisk-linux-amd64
    chmod +x "$HOME/bin/bazel"
fi
# Install buildifier
if ! command -v buildifier >/dev/null 2>&1; then
    curl -L https://github.com/bazelbuild/buildtools/releases/latest/download/buildifier-linux-amd64 -o buildifier
    chmod +x buildifier
    sudo mv buildifier /usr/local/bin/
fi

# Scrcpy, screen capture for Android. Workspace 1 no longer mirrors the phone, but its adb is the one the
# day planner talks to the phone with (~/.scrcpy/adb).
# Static build bundles FFmpeg, SDL3 and adb (building from source needs FFmpeg 6+ and SDL3, not in 22.04 apt)
# bin/scrcpy wraps it with default flags, so check for the real binary instead of using command -v
if [ ! -x "$HOME/.scrcpy/scrcpy" ]; then
    scrcpy_version=v5.0.1
    mkdir -p "$HOME/.scrcpy"
    curl -fL "https://github.com/Genymobile/scrcpy/releases/download/$scrcpy_version/scrcpy-linux-x86_64-$scrcpy_version.tar.gz" \
        | tar -xz --strip-components=1 -C "$HOME/.scrcpy"
    ln -sf "$HOME/.scrcpy/adb" "$HOME/bin/adb" # scrcpy always uses its bundled adb, so use it everywhere to avoid adb server version clashes
fi

# Install anki
if ! command -v anki >/dev/null 2>&1; then
    wget https://github.com/ankitects/anki/releases/download/24.06.3/anki-24.06.3-linux-qt6.tar.zst
    tar --use-compress-program=unzstd -xvf anki-24.06.3-linux-qt6.tar.zst
    cd anki-24.06.3-linux-qt6/
    sudo ./install.sh
    cd ..
    rm anki-24.06.3-linux-qt6.tar.zst 
    read -rp "Leave anki-24.06.3-linux-qt6/uninstall.sh in case it needs to be uninstalled."

    # Make sure to install Anki plugins, descriptions in order below
    read -rp "Install Anki Plugins: 2055492159 874215009 1771074083 613684242 817108664 175794613"
    # Anki Connect: for connecting to Anki via an API
    # Advanced browser: In browse, add Time (Total) and Lapses, sort by either column
    # Review Heatmap: Heatmap similar to contribution activity on Github
    ## Useful when starting fresh: Fine Tuning -> Ignore data before date
    # True Retention: Shift+Click Stats button
    ## Adjust interval so retention is 80-90%: https://youtu.be/A56wVF9Fr0Q?si=ibnpMcC4nsgdksZu&t=564
    # Anki Simulator: Predict how long it will to master a deck
    # Anki Leaderboard: Compete online
    read -rp "Adjust Display Order->New card gather order = Random cards"
    read -rp "Adjust Display Order->New card sort order = Order gathered"
fi

# Install docker
## Add Docker's official GPG key:
if ! command -v docker >/dev/null 2>&1; then
    sudo apt install -y ca-certificates curl
    sudo install -m 0755 -d /etc/apt/keyrings
    sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    sudo chmod a+r /etc/apt/keyrings/docker.asc
    ## Add the repository to Apt sources:
    # shellcheck disable=SC1091
    echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu \
    $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
    sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
    sudo apt update
    ## Install latest
    sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    ## Linux post install
    sudo getent group docker || sudo groupadd docker # Create group only if group doesn't exist (prints stuff out)
    sudo usermod -aG docker "$USER" # docker will only work without sudo after logout
    read -rp "Reboot to run docker without sudo."
    exit 1
fi
## Installation verification
if ! docker run hello-world | grep -q "Hello from Docker!"; then
    read -rp "Docker verification failed."
    exit 1
fi

# (Optional) Install slack
if ! command -v /usr/bin/slack >/dev/null 2>&1; then
    read -rp "(optional) Slack isn't installed."
fi

# Install bruno
if ! command -v bruno >/dev/null 2>&1; then
    sudo mkdir -p /etc/apt/keyrings
    sudo gpg --list-keys
    sudo gpg --no-default-keyring --keyring /etc/apt/keyrings/bruno.gpg --keyserver keyserver.ubuntu.com --recv-keys 9FA6017ECABE0266
    echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/bruno.gpg] http://debian.usebruno.com/ bruno stable" | sudo tee /etc/apt/sources.list.d/bruno.list
    sudo apt update && sudo apt install bruno
fi

# Install fly
if ! command -v flyctl >/dev/null 2>&1; then
    curl -L https://fly.io/install.sh | sh
fi

# Install rbenv: https://github.com/rbenv/rbenv#basic-git-checkout. Not rbenv init, which edits .bashrc
# (dotfiles), which already has its line; rbenv init - only sets up this script's shell.
if [ ! -x "$HOME/.rbenv/bin/rbenv" ]; then
    git clone git@github.com:rbenv/rbenv.git "$HOME/.rbenv"
    git clone git@github.com:rbenv/ruby-build.git "$("$HOME/.rbenv/bin/rbenv" root)"/plugins/ruby-build
fi
eval "$("$HOME/.rbenv/bin/rbenv" init - bash)"
# ruby-build only knows Ruby versions out before its last update: https://github.com/rbenv/ruby-build#clone-as-rbenv-plugin-using-git
git -C "$(rbenv root)"/plugins/ruby-build pull
latest_version=$(rbenv install -l | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | tail -1)
rbenv install --skip-existing "$latest_version"
rbenv global "$latest_version"
gem install bundler

# Install the current stable LLVM release from apt.llvm.org
LLVM_VERSION=22
echo "LLVM version: $LLVM_VERSION"
if ! command -v "clang-tidy-$LLVM_VERSION" >/dev/null 2>&1; then
    curl -fsSL https://apt.llvm.org/llvm.sh -o /tmp/llvm.sh
    chmod +x /tmp/llvm.sh
    sudo /tmp/llvm.sh "$LLVM_VERSION" all
    rm -f /tmp/llvm.sh
    ## Fix known LLVM packaging issue where files move between sub-packages across versions
    sudo dpkg --configure -a
    sudo apt install -y --fix-broken -o Dpkg::Options::="--force-overwrite"
fi

# apt.llvm.org installs versioned commands, so register unversioned command names.
# The priority is only a required update-alternatives argument; this setup keeps
# a single LLVM toolchain registered as the default.
for llvm_tool in clang clang++ clangd clang-tidy clang-format; do
    sudo update-alternatives --install "/usr/bin/$llvm_tool" "$llvm_tool" "/usr/bin/${llvm_tool}-${LLVM_VERSION}" 100
done

# Install vercel
if ! command -v vercel >/dev/null 2>&1; then
    yes | pnpm add -g vercel
fi
if ! vercel whoami >/dev/null 2>&1; then
    vercel login
    if ! vercel whoami >/dev/null 2>&1; then
        read -rp "Error: Vercel login failed."
        exit 1
    fi
fi

# Install codex
if ! command -v codex >/dev/null 2>&1; then
    yes | pnpm add -g @openai/codex
fi

# Install Antigravity CLI (agy). The installer's last step runs agy install, which appends a ~/.local/bin PATH line to
# ~/.bashrc (the dotfiles copy), not seeing the one .bashrc already has. agy install has flags that skip that
# (agy install --help: --skip-path, --skip-aliases), but the installer has no way to pass them, so they're added to its call.
if [ ! -x "$HOME/.local/bin/agy" ]; then
    agy_installer=$(curl -fsSL https://antigravity.google/cli/install.sh)
    # shellcheck disable=SC2001,SC2016 # $BINARY_PATH is the installer's text, not this script's variable
    agy_installer=$(sed 's/"\$BINARY_PATH" install || true/"$BINARY_PATH" install --skip-path --skip-aliases || true/' <<<"$agy_installer")
    if ! grep -qF 'install --skip-path --skip-aliases || true' <<<"$agy_installer"; then
        read -rp "agy's installer changed, so it may add a PATH line to .bashrc. Check git diff in ~/dotfiles after it runs."
    fi
    bash <<<"$agy_installer"
fi
# Have agy title its terminal with .scripts/agy_title.sh, so the i3 bar can find a session's window when you
# two-finger tap it, and tell when you're looking at it. Leaves a "title" setting you already have alone.
agy_settings="$HOME/.gemini/antigravity-cli/settings.json"
mkdir -p "${agy_settings%/*}"
[ -s "$agy_settings" ] || echo '{}' >"$agy_settings"
if ! jq -e 'has("title")' "$agy_settings" >/dev/null 2>&1; then
    jq --arg command "$HOME/dotfiles/.scripts/agy_title.sh" '.title = {type: "command", command: $command}' \
        "$agy_settings" >"$agy_settings.tmp" && mv "$agy_settings.tmp" "$agy_settings"
fi
# Connect agy to the dev Chrome launched by i3 ($mod+Shift+n / $mod+Shift+d, --remote-debugging-port=9222).
# Built-in /browser looks for ~/.config/google-chrome/DevToolsActivePort, which dev-profile does not write.
# Leaves an existing chrome-devtools MCP registration alone.
if ! agy mcp list 2>/dev/null | grep -qE '^chrome-devtools[[:space:]]'; then
    agy mcp add chrome-devtools -- npx -y chrome-devtools-mcp@latest --browser-url=http://127.0.0.1:9222
fi
read -rp "To enable Chrome remote debugging for agy: turn on \"Allow remote debugging for this browser instance\" at chrome://inspect/#remote-debugging in default Chrome (for /browser), or launch dev Chrome (\$mod+Shift+n / \$mod+Shift+d, port 9222) for the chrome-devtools MCP."

# Check if passwords are being synced in chrome
read -rp "If password sync is not working (check chrome://sync-internals), then run bash \$HOME/dotfiles/.scripts/restart_chrome_password_sync.sh"

read -rp "Reboot to see changes."

# How to uninstall CUDA and Nvidia Driver
# https://askubuntu.com/a/206289
# sudo apt remove --purge 'libnvidia-*' 'cuda-*' 'nsight-*' 'nvidia-*'
# sudo apt autoremove
# sudo rm -rf /var/cuda-repo-ubuntu2204-12-9-local/
# sudo rm /etc/apt/sources.list.d/cuda-ubuntu2204-12-9-local.list
# sudo apt update

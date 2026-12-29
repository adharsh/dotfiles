#!/usr/bin/env bash

install_desktop() {
    install_desktop_packages
    link_desktop_dotfiles
    install_browsers
    install_vscode
    install_i3_tools
    install_desktop_services
    install_desktop_python
    install_anki
    install_scrcpy
    install_development_tools
    configure_desktop_agy
}

link_desktop_dotfiles() {
    local keys="$HOME/dotfiles/.api_keys"
    if [[ ! -f "$keys" ]]; then
        (umask 077; printf 'export OPENAI_API_KEY=\nexport CLOCKIFY_API_KEY=\n' >"$keys")
        read -rp "Fill in $keys for Shell-GPT and Clockify, then press Enter. "
    fi
    chmod 600 "$keys"
    touch "$HOME/dotfiles/.screenshot_save_config"
    "$HOME/dotfiles/bin/dfm" link
}

install_desktop_packages() {
    # vim-gtk3 lets yanks go to the system clipboard.
    sudo apt install -y stow xclip vim-gtk3 gnome-themes-extra gnome-icon-theme gnome-terminal \
        i3 policykit-1-gnome xss-lock xdotool xautomation x11-utils xinput maim udiskie usb-creator-gtk blueman arandr gpick \
        xpad dunst gnome-sound-recorder pulseaudio pulseaudio-utils pavucontrol xdot yad audacity xterm ffmpeg \
        valgrind kcachegrind heaptrack heaptrack-gui massif-visualizer hotspot stress-ng gnome-system-monitor \
        xournalpp libreoffice obs-studio cheese feh pdfarranger kdeconnect brightnessctl software-properties-common
    sudo usermod -aG video "$USER"

    # Install copyq clipboard manager
    if ! command -v copyq >/dev/null 2>&1; then
        sudo add-apt-repository -y ppa:hluk/copyq
        sudo apt update
        sudo apt install -y copyq
    fi
}

install_browsers() {
    # Install Chrome
    if ! command -v google-chrome >/dev/null 2>&1; then
        curl -fLo google-chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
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
}

install_vscode() {
    if ! command -v /usr/bin/code >/dev/null 2>&1; then
        wget -O vscode.deb "https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-x64"
        sudo apt install -y ./vscode.deb
        rm vscode.deb
        # Custom CSS and JS Loader for pretty-ts-errors-hack.css
        # - https://github.com/yoavbls/pretty-ts-errors/blob/HEAD/docs/hide-original-errors.md
        # - https://marketplace.visualstudio.com/items?itemName=yoavbls.pretty-ts-errors
        # - https://marketplace.visualstudio.com/items?itemName=be5invis.vscode-custom-css
        # SPECIAL NOTE: If Visual Studio Code complains about that it is corrupted, simply click “Don't show again”.
        # NOTE: Every time after Visual Studio Code is updated, please re-enable Custom CSS.
        # NOTE: Every time you change the configuration, please re-enable Custom CSS.
        sudo chown -R "$(whoami)" /usr/bin/code
        sudo chown -R "$(whoami)" /usr/share/code
        read -rp "Activate command in VSCode: Reload Custom CSS and JS"
    fi
}

install_i3_tools() {
    # xcape
    # Linux: https://github.com/alols/xcape
    # Windows: https://gist.github.com/tanyuan/55bca522bf50363ae4573d4bdcf06e2e
    if ! command -v xcape >/dev/null 2>&1; then
        sudo apt install -y gcc make pkg-config libx11-dev libxtst-dev libxi-dev
        [[ -d "$HOME/.xcape" ]] || git clone git@github.com:adharsh/xcape.git "$HOME/.xcape"
        (cd "$HOME/.xcape" && make && sudo make install)
    fi

    # srandrd: reruns .scripts/dynamic_monitors.sh when a monitor is plugged in or pulled out (started in .xsessionrc)
    # https://github.com/jceb/srandrd (not in apt). Its make install also rebuilds the man page, which needs asciidoc.
    if ! command -v srandrd >/dev/null 2>&1; then
        sudo apt install -y gcc make libx11-dev libxrandr-dev libxinerama-dev
        [[ -d "$HOME/.srandrd" ]] || git clone git@github.com:jceb/srandrd.git "$HOME/.srandrd"
        (cd "$HOME/.srandrd" && make && sudo install -m 755 srandrd /usr/local/bin/)
    fi

    # caffeine, activate on start
    if ! command -v caffeine >/dev/null 2>&1; then
        sudo apt install -y caffeine
        bash "$HOME/dotfiles/.scripts/caffeine-indicator-fix.sh"
    fi
}

install_desktop_services() {
    local tab_death_log_id brave_dir
    # The lid LED service has its own ThinkPad hardware check. For remote
    # sessions in the bar, list SSH hosts in ~/.config/agent-sessions/hosts.
    systemctl --user daemon-reload
    systemctl --user enable --now pnpm-update.timer pnpm-store-prune.timer \
        lid-dot-morse.service agent-sessions.service print-cancel-watch.service

    # browser-tab-watchdog.timer (kill tabs over 1 GB) is left off, since Brave manages its memory well enough.
    # To turn it back on, with the address and title of each killed tab in its log and notifications:
    #   1. systemctl --user enable --now browser-tab-watchdog.timer
    #   2. In brave://extensions, turn on "Tab death log". If it isn't listed, turn on Developer mode, click Load unpacked,
    #      and pick ~/dotfiles/.scripts/tab-death-log/extension. Its native-messaging host is registered below.
    #      It also logs tabs the kernel kills when memory runs out, to ~/.local/share/browser-tab-watchdog/tab-deaths.jsonl.
    tab_death_log_id=dcjfoojbngpfblbeimgekeclipamndbj # Fixed by the "key" in the extension's manifest.json
    brave_dir="$HOME/.config/BraveSoftware/Brave-Browser"
    mkdir -p "$brave_dir/NativeMessagingHosts"
    jq -n --arg path "$HOME/dotfiles/.scripts/tab-death-log/host.py" --arg id "$tab_death_log_id" \
        '{name: "dotfiles.tab_death_log", description: "Appends Brave tabs whose page process died to ~/.local/share/browser-tab-watchdog/tab-deaths.jsonl",
          path: $path, type: "stdio", allowed_origins: ["chrome-extension://\($id)/"]}' \
        > "$brave_dir/NativeMessagingHosts/dotfiles.tab_death_log.json"
}

install_desktop_python() {
    local pip_packages
    # Basic
    if [ ! -d "$HOME/miniforge3/envs/basic" ]; then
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

    # Cling C++ Jupyter kernel
    if [ ! -d "$HOME/miniforge3/envs/cling" ]; then
        conda create -n cling python -y
        conda activate cling
        conda install -y xeus-cling -c conda-forge
        uv pip install jupyterlab
        conda deactivate
    fi

    # VSCode extension for LaTeX SymPy Calculator
    if [ ! -d "$HOME/miniforge3/envs/latex_sympy_calculator" ]; then
        conda create -n latex_sympy_calculator python=3.11 -y
        conda activate latex_sympy_calculator
        uv pip install latex2sympy2 Flask
        conda deactivate
    fi

    # Install sgpt. Not sgpt --install-integration: .bashrc (dotfiles) already has its integration, with custom history lines.
    if ! command -v sgpt >/dev/null 2>&1; then
        uv tool install shell-gpt --with litellm
        # Keep the keys out of subsequent installer processes.
        # shellcheck source=/dev/null
        (source "$HOME/dotfiles/.api_keys" && sgpt --install-functions)
    fi
}

install_anki() {
    # Markdown to Anki custom plugin (keep its libraries in one pnpm 12 install group)
    pnpm add -g markdown-it,@iktakahiro/markdown-it-katex,highlight.js

    if ! command -v anki >/dev/null 2>&1; then
        wget https://github.com/ankitects/anki/releases/download/24.06.3/anki-24.06.3-linux-qt6.tar.zst
        tar --use-compress-program=unzstd -xvf anki-24.06.3-linux-qt6.tar.zst
        (cd anki-24.06.3-linux-qt6 && sudo ./install.sh)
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
}

install_scrcpy() {
    local scrcpy_version=v5.0.1
    # Scrcpy, screen capture for Android. Workspace 1 no longer mirrors the phone, but its adb is the one the
    # day planner talks to the phone with (~/.scrcpy/adb).
    # Static build bundles FFmpeg, SDL3 and adb (building from source needs FFmpeg 6+ and SDL3, not in 22.04 apt)
    # bin/scrcpy wraps it with default flags, so check for the real binary instead of using command -v
    if [ ! -x "$HOME/.scrcpy/scrcpy" ]; then
        mkdir -p "$HOME/.scrcpy"
        curl -fL "https://github.com/Genymobile/scrcpy/releases/download/$scrcpy_version/scrcpy-linux-x86_64-$scrcpy_version.tar.gz" \
            | tar -xz --strip-components=1 -C "$HOME/.scrcpy"
    fi
    # Always use the bundled adb to avoid server version clashes.
    ln -sf "$HOME/.scrcpy/adb" "$HOME/bin/adb"
}

install_development_tools() {
    install_speedtest
    install_bazel
    install_llvm
    install_ruby
    install_docker
    install_web_tools
}

install_speedtest() {
    # Install Ookla Speedtest CLI
    if ! dpkg-query -W -f='${Status}' speedtest 2>/dev/null | grep -q '^install ok installed$'; then
        if dpkg-query -W -f='${Status}' speedtest-cli 2>/dev/null | grep -q '^install ok installed$'; then
            sudo apt remove -y speedtest-cli
        fi
        curl -fsSL https://packagecloud.io/install/repositories/ookla/speedtest-cli/script.deb.sh | sudo bash
        sudo apt install -y speedtest
    fi
}

install_bazel() {
    if [ ! -f "$HOME/bin/bazel" ]; then
        wget -O "$HOME/bin/bazel" https://github.com/bazelbuild/bazelisk/releases/latest/download/bazelisk-linux-amd64
        chmod +x "$HOME/bin/bazel"
    fi
    # Install buildifier
    if ! command -v buildifier >/dev/null 2>&1; then
        curl -fsSL https://github.com/bazelbuild/buildtools/releases/latest/download/buildifier-linux-amd64 -o buildifier
        chmod +x buildifier
        sudo mv buildifier /usr/local/bin/
    fi
}

install_llvm() {
    local LLVM_VERSION=22 llvm_tool installer
    echo "LLVM version: $LLVM_VERSION"
    if ! command -v "clang-tidy-$LLVM_VERSION" >/dev/null 2>&1; then
        installer=$(mktemp)
        curl -fsSL https://apt.llvm.org/llvm.sh -o "$installer"
        sudo bash "$installer" "$LLVM_VERSION" all
        rm -f "$installer"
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
}

install_ruby() {
    local latest_version
    sudo apt install -y autoconf libssl-dev libyaml-dev zlib1g-dev libffi-dev libgmp-dev rustc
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
}

install_docker() {
    if ! command -v docker >/dev/null; then
        # shellcheck source=/dev/null
        source /etc/os-release
        sudo install -m 0755 -d /etc/apt/keyrings
        sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
        sudo chmod a+r /etc/apt/keyrings/docker.asc
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" |
            sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
        sudo apt update
        sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
        getent group docker >/dev/null || sudo groupadd docker
        sudo usermod -aG docker "$USER" # docker will only work without sudo after logout
        echo "Log out and back in to run Docker without sudo."
        return
    fi
    if ! docker run hello-world | grep "Hello from Docker!"; then
        echo "Docker verification failed. Check group membership and the Docker service." >&2
        return 1
    fi
}

install_web_tools() {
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
        sudo apt update
        sudo apt install -y bruno
    fi

    # Install fly
    if ! command -v flyctl >/dev/null 2>&1; then
        curl -fsSL https://fly.io/install.sh | sh
    fi

    # Install vercel
    if ! command -v vercel >/dev/null 2>&1; then
        pnpm add -g vercel
    fi
    if ! vercel whoami >/dev/null 2>&1; then
        vercel login
        if ! vercel whoami >/dev/null 2>&1; then
            read -rp "Error: Vercel login failed."
            exit 1
        fi
    fi
}

configure_desktop_agy() {
    local agy_settings="$HOME/.gemini/antigravity-cli/settings.json"
    # Have agy title its terminal with .scripts/agy_title.sh, so the i3 bar can find a session's window when you
    # two-finger tap it, and tell when you're looking at it. Leaves a "title" setting you already have alone.
    mkdir -p "${agy_settings%/*}"
    [ -s "$agy_settings" ] || echo '{}' >"$agy_settings"
    if ! jq -e 'has("title")' "$agy_settings" >/dev/null 2>&1; then
        jq --arg command "$HOME/dotfiles/.scripts/agy_title.sh" '.title = {type: "command", command: $command}' \
            "$agy_settings" >"$agy_settings.tmp" && mv "$agy_settings.tmp" "$agy_settings"
    fi
    # Connect agy to the dev Chrome launched by i3 ($mod+Shift+n / $mod+Shift+d, --remote-debugging-port=9222).
    # Built-in /browser looks for ~/.config/google-chrome/DevToolsActivePort, which dev-profile does not write.
    # Leaves an existing chrome-devtools MCP registration alone.
    if ! agy mcp list 2>/dev/null | grep -E '^chrome-devtools[[:space:]]' >/dev/null; then
        agy mcp add chrome-devtools -- npx -y chrome-devtools-mcp@latest --browser-url=http://127.0.0.1:9222
    fi
    read -rp "To enable Chrome remote debugging for agy: turn on \"Allow remote debugging for this browser instance\" at chrome://inspect/#remote-debugging in default Chrome (for /browser), or launch dev Chrome (\$mod+Shift+n / \$mod+Shift+d, port 9222) for the chrome-devtools MCP."

    # Check if passwords are being synced in chrome
    read -rp "If password sync is not working (check chrome://sync-internals), then run bash \$HOME/dotfiles/.scripts/restart_chrome_password_sync.sh"
}

configure_gpu_desktop() {
    check_cuda_tools ncu-ui nsys-ui
    if compgen -G '/sys/class/power_supply/BAT*' >/dev/null; then
        systemctl --user enable --now gpu-battery-guard.service
    fi
}

install_stt() {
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
}

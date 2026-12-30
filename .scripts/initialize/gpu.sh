#!/usr/bin/env bash

# /proc/swaps reports KiB without the one-page header of each swap area.
swap_needed_mib() {
    awk -v page_kib="$(($(getconf PAGESIZE) / 1024))" '
        NR > 1 { total += $3 + page_kib }
        END {
            missing = 16 * 1024 * 1024 - total
            print (missing > 0 ? int((missing + 1023) / 1024) : 0)
        }'
}

ensure_gpu_swap() {
    local needed available file=/swapfile-extra
    needed=$(swap_needed_mib < /proc/swaps)
    if (( needed == 0 )); then
        echo "Already have at least 16 GiB of swap."
        return
    fi

    if [[ -e "$file" || -L "$file" ]] || grep -qE '^/swapfile-extra[[:space:]]' /etc/fstab; then
        echo "Check $file and /etc/fstab before adding more swap. Leaving both alone." >&2
        return 1
    fi
    if [[ $(findmnt -n -o FSTYPE /) != ext4 ]]; then
        echo "Automatic swap setup needs ext4 on /. Configure 16 GiB of swap manually." >&2
        return 1
    fi
    available=$(df -k --output=avail / | tail -1)
    if (( available < (needed + 2048) * 1024 )); then
        echo "Adding $needed MiB of swap would leave less than 2 GiB free on /." >&2
        return 1
    fi

    echo "Adding $needed MiB of swap at $file."
    # Create exclusively and remove only our new file if activation fails.
    sudo bash -ec '
        umask 077
        set -C
        : > "$1"
        trap "rm -f -- $1" EXIT
        fallocate -l "$2"M "$1"
        mkswap "$1"
        swapon "$1"
        trap - EXIT
    ' bash "$file" "$needed"
    sudo cp -p /etc/fstab "/etc/fstab.before-swap-$(date +%Y%m%d-%H%M%S)"
    printf '\n%s none swap sw 0 0\n' "$file" | sudo tee -a /etc/fstab >/dev/null
    sudo systemctl daemon-reload
}

install_gpu() {
    install_nvidia_driver
    export CUDA_HOME="${CUDA_HOME:-/usr/local/cuda}"
    export PATH="$CUDA_HOME/bin:$PATH"
    export LD_LIBRARY_PATH="$CUDA_HOME/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    check_cuda_tools nvcc ncu nsys
    configure_nvidia_profiling
    install_cmake
    install_nvitop
    install_ml_environment
}

install_nvidia_driver() {
    if ! command -v nvidia-smi >/dev/null 2>&1 || ! nvidia-smi >/dev/null 2>&1; then
        sudo apt install -y ubuntu-drivers-common
        ubuntu-drivers devices
        sudo ubuntu-drivers install
        echo "Reboot, verify that nvidia-smi works, then rerun the same command."
        exit 0
    fi
}

check_cuda_tools() {
    local tool
    for tool in "$@"; do
        if ! command -v "$tool" >/dev/null; then
            echo "Missing $tool. Install CUDA and Nsight from https://developer.nvidia.com/cuda-downloads" >&2
            echo "Open a new shell and rerun the same command." >&2
            return 1
        fi
    done
}

configure_nvidia_profiling() {
    # Allow non-root users to use ncu (Nsight Compute) without sudo
    if [ ! -f /etc/modprobe.d/nvidia-profiling.conf ]; then
        echo 'options nvidia NVreg_RestrictProfilingToAdminUsers=0' | sudo tee /etc/modprobe.d/nvidia-profiling.conf
        sudo update-initramfs -u -k all
        echo "Reboot for nvidia-profiling.conf to take effect, then rerun the same command."
        exit 0
    fi
    if ! grep -q 'RmProfilingAdminOnly: 0' /proc/driver/nvidia/params 2>/dev/null; then
        echo "ncu still requires sudo. Check /etc/modprobe.d/nvidia-profiling.conf and reboot." >&2
        return 1
    fi
}

install_cmake() {
    # Kitware's repository keeps CMake current for CUDA.
    if [[ ! -f /etc/apt/sources.list.d/kitware.list ]]; then
        # shellcheck source=/dev/null
        source /etc/os-release
        if [[ ! -f /usr/share/keyrings/kitware-archive-keyring.gpg ]]; then
            curl -fsSL https://apt.kitware.com/keys/kitware-archive-latest.asc |
                gpg --dearmor | sudo tee /usr/share/keyrings/kitware-archive-keyring.gpg >/dev/null
        fi
        echo "deb [signed-by=/usr/share/keyrings/kitware-archive-keyring.gpg] https://apt.kitware.com/ubuntu/ $VERSION_CODENAME main" |
            sudo tee /etc/apt/sources.list.d/kitware.list >/dev/null
        sudo apt update
    fi
    sudo apt install -y kitware-archive-keyring cmake
}

install_nvitop() {
    link_dotfiles bin/nvitop
    # Check the tool itself because ~/bin/nvitop is our wrapper.
    if [[ ! -x "${XDG_DATA_HOME:-$HOME/.local/share}/uv/tools/nvitop/bin/python" ]]; then
        uv tool install nvitop
    fi

    # nvitop's CPU power chart needs access to the normally root-only RAPL counter.
    # Grant read access to the primary group of the user running this installer.
    if [ ! -f /etc/udev/rules.d/90-rapl-energy.rules ]; then
        sudo tee /etc/udev/rules.d/90-rapl-energy.rules >/dev/null <<EOF
SUBSYSTEM=="powercap", KERNEL=="intel-rapl:*", RUN+="/bin/chgrp $(id -gn) /sys%p/energy_uj", RUN+="/bin/chmod g+r /sys%p/energy_uj"
EOF
        sudo udevadm trigger --subsystem-match=powercap --action=add
    fi
}

install_ml_environment() {
    local pip_packages
    if [ ! -d "$HOME/miniforge3/envs/ml" ]; then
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

        [[ -d "$HOME/.triton-viz" ]] || git clone git@github.com:Deep-Learning-Profiling-Tools/triton-viz.git "$HOME/.triton-viz"
        uv pip install -e "$HOME/.triton-viz"
        conda deactivate
    fi
}

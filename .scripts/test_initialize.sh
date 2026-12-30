#!/usr/bin/env bash
# Check the same ordered steps used by the installer, without provisioning a machine.
set -euo pipefail

script="$(dirname "$0")/initialize.sh"

check_plan() {
    local expected="$1" actual
    shift
    actual=$(bash "$script" --dry-run "$@")
    if [[ "$actual" != "${expected// /$'\n'}" ]]; then
        printf 'Unexpected plan for [%s]\nExpected: %s\nGot: %s\n' "$*" "$expected" "$actual" >&2
        exit 1
    fi
}

base="bootstrap install_base"
server="$base install_server"
both="install_miniforge ensure_gpu_swap install_gpu install_gui configure_graphical_gpu_tools install_stt"

check_plan "$server $both"
check_plan "$base" --base
check_plan "$server" --server
check_plan "$base install_miniforge ensure_gpu_swap install_gpu" --gpu
check_plan "$base install_miniforge install_gui" --gui
check_plan "$base install_miniforge install_gui" --desktop  # Legacy flag
check_plan "$server install_miniforge ensure_gpu_swap install_gpu" --gpu --server
check_plan "$server install_miniforge install_gui" --server --gui
check_plan "$base $both" --gui --gpu
check_plan "$server $both" --gui --gpu --server --base --gpu

if bash "$script" --server --typo --dry-run >/dev/null 2>&1; then
    echo 'Invalid option accepted' >&2
    exit 1
fi
echo "Installer plans passed."

# shellcheck source=/dev/null
source "$(dirname "$0")/initialize/gpu.sh"
check_swap() {
    local expected=$1 actual
    shift
    actual=$(
        echo "Filename Type Size Used Priority"
        for size in "$@"; do
            echo "/swap file $((size * 1024 - $(getconf PAGESIZE) / 1024)) 0 -2"
        done
    )
    actual=$(swap_needed_mib <<< "$actual")
    if [[ "$actual" != "$expected" ]]; then
        echo "For swap sizes [$*] MiB, expected $expected MiB extra, got $actual." >&2
        exit 1
    fi
}

check_swap 16384
check_swap 14336 2048
check_swap 4096 8192 4096
check_swap 0 2048 14336
check_swap 0 16384
check_swap 0 32768
echo "Swap sizing passed."

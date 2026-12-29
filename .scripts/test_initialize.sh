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
both="install_miniforge install_gpu install_desktop configure_gpu_desktop install_stt"

check_plan "$server $both"
check_plan "$base" --base
check_plan "$server" --server
check_plan "$base install_miniforge install_gpu" --gpu
check_plan "$base install_miniforge install_desktop" --desktop
check_plan "$server install_miniforge install_gpu" --gpu --server
check_plan "$server install_miniforge install_desktop" --server --desktop
check_plan "$base $both" --desktop --gpu
check_plan "$server $both" --desktop --gpu --server --base --gpu

if bash "$script" --server --typo --dry-run >/dev/null 2>&1; then
    echo 'Invalid option accepted' >&2
    exit 1
fi
echo "Installer plans passed."

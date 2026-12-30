# Dotfiles

Run `initialize.sh` from your home directory on Ubuntu. **With no flags, the installer
runs all four layers.** That includes enabling SSH and disabling sleep. For a laptop, use
`--gpu --gui` to keep its existing sleep policy.

```bash
cd "$HOME"
curl -fsSLo initialize.sh https://raw.githubusercontent.com/adharsh/dotfiles/refs/heads/master/.scripts/initialize.sh
bash initialize.sh --dry-run
```

Choose one command. The first install clones the rest of the scripts into
`~/dotfiles` over SSH. Follow the GitHub prompts in the terminal.

| Machine | Command |
| --- | --- |
| Always-on PC with NVIDIA and i3 | `bash initialize.sh` |
| Laptop with NVIDIA and i3 | `bash initialize.sh --gpu --gui` |
| Graphical workstation without NVIDIA | `bash initialize.sh --gui` |
| Always-on workstation without NVIDIA | `bash initialize.sh --server --gui` |
| Headless GPU server | `bash initialize.sh --server --gpu` |
| Headless server | `bash initialize.sh --server` |
| CLI tools and Tailscale | `bash initialize.sh --base` |

Base always runs. Any layer flag selects just base and the layers you list.
Order and repeated flags make no difference. Add `--dry-run` to any command
to preview its steps without sudo, downloads or file changes.

- [Base](.scripts/initialize/base.sh) updates Ubuntu, checks firmware, sets up
  Git and GitHub, links the shell and terminal dotfiles and installs tools including
  Vim, tmux, fzf, Node, pnpm, uv, yt-dlp, Codex and agy. Existing shell files get
  numbered backups. Sign in with `agy login` when you're ready to use it.
  Base also installs Tailscale. On a new installation without the server layer,
  `--shields-up` blocks incoming Tailscale connections while allowing outgoing SSH.
- [Server](.scripts/initialize/server.sh) enables OpenSSH with the host's SSH
  configuration and makes your user the Tailscale operator. It enables
  daily unattended updates and user services at boot, and masks sleep targets.
  For recovery after an outage, enable restore on AC power loss in the BIOS.
- [GPU](.scripts/initialize/gpu.sh) sets up NVIDIA drivers and profiling, checks
  for CUDA and the Nsight CLI tools, and installs CMake, nvitop and the ML environment.
  It keeps existing swap and adds enough to reach 16 GiB on an ext4 root
  filesystem. It activates `/swapfile-extra` immediately, backs up `/etc/fstab`
  and adds a boot entry. It skips this step when active swap already totals
  16 GiB or more. If adding swap would leave less than 2 GiB free, or the
  file already exists, setup stops before changing it.
  If prompted to reboot or install CUDA, rerun the same command afterwards.
- [GUI](.scripts/initialize/gui.sh) links the full desktop configuration
  with `dfm` and sets up i3, browsers, VS Code, Anki and workstation tools
  including Docker, Ruby, LLVM and Bazel. Run it from a graphical session for
  the interactive setup steps.

The server layer (also included by default with no flags) leaves shields down
on new installs. Reruns preserve existing Tailscale settings for incoming
connections. When converting a laptop to a server, run
`sudo tailscale set --shields-up=false` if it should accept Tailscale connections.

GPU and GUI share Miniforge. Select both in the same run for the Nsight
GUI checks, GPU dictation (STT) and the battery guard on laptops.

To add a layer later, run `bash ~/dotfiles/.scripts/initialize.sh` from home
with the desired flags. Omitting a layer leaves previous installations and
settings in place, including the server's sleep policy. Deploy applications
and their timers separately.

Run `bash .scripts/test_initialize.sh` from the repo to check the layer combinations.

## GPU on battery

The [battery guard](.scripts/gpu_battery_guard.sh) skips STT's `transcribe-server` and
`llama-server` in `~/workspace/stt/build/` because STT stops them when the job finishes.
If another app keeps the GPU awake, the popup still lists it. **End them** only affects
the listed processes.

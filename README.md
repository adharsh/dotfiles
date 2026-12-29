# Dotfiles

To reproduce my exact environment:

```bash   
curl -o initialize.sh https://raw.githubusercontent.com/adharsh/dotfiles/refs/heads/master/.scripts/initialize.sh && bash initialize.sh
```

## GPU on battery

The [battery guard](.scripts/gpu_battery_guard.sh) skips STT's `transcribe-server` and
`llama-server` in `~/workspace/stt/build/` because STT stops them when the job finishes.
If another app keeps the GPU awake, the popup still lists it. **End them** only affects
the listed processes.

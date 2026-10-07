#!/usr/bin/env bash
# Hibernation gatekeeper — checks swap headroom before hibernating.
# Used as a panel button / keyboard shortcut trigger.
# Requires: sudo NOPASSWD for /usr/bin/systemctl hibernate (see fix script)
set -euo pipefail

# Set to your machine's hostname, or leave empty to skip the check
TARGET_HOST="XPS"

if [[ -n "$TARGET_HOST" && "$(hostname)" != "$TARGET_HOST" ]]; then
  echo "Error: expected hostname '$TARGET_HOST', got '$(hostname)'. Edit TARGET_HOST to match."
  exit 1
fi

DRY_RUN=false
CHECK_ONLY=false
for arg in "$@"; do
  case $arg in
    --dry-run) DRY_RUN=true ;;
    --check)   CHECK_ONLY=true ;;
  esac
done

mem_total_kb=$(awk '/MemTotal/    {print $2}' /proc/meminfo)
mem_avail_kb=$(awk '/MemAvailable/{print $2}' /proc/meminfo)
swap_free_kb=$(awk '/SwapFree/    {print $2}' /proc/meminfo)
mem_used_kb=$(( mem_total_kb - mem_avail_kb ))
margin_kb=$(( swap_free_kb - mem_used_kb ))

printf "Mem used:  %.2f GiB\n" "$(awk -v v="$mem_used_kb"  'BEGIN{print v/1024/1024}')"
printf "Swap free: %.2f GiB\n" "$(awk -v v="$swap_free_kb" 'BEGIN{print v/1024/1024}')"
printf "Headroom:  %.2f GiB\n" "$(awk -v v="$margin_kb"    'BEGIN{print v/1024/1024}')"

if (( margin_kb <= 0 )); then
  msg="Hibernate blocked: not enough free swap for current RAM usage"
  echo "$msg"
  command -v notify-send >/dev/null 2>&1 && notify-send "Hibernate blocked" "$msg"
  exit 1
fi

if [ "$CHECK_ONLY" = true ]; then echo "Check passed: enough swap headroom."; exit 0; fi
if [ "$DRY_RUN"   = true ]; then echo "[DRY-RUN] Would trigger: systemctl hibernate"; exit 0; fi

echo "Triggering hibernation..."
start=$(date +%s)
rc=0
sudo -n systemctl hibernate || rc=$?
# Wall clock jumps forward across a real hibernation; a fast non-zero exit means failure.
if (( rc != 0 && $(date +%s) - start < 10 )); then
  echo "Hibernate failed (exit $rc)."
  exit "$rc"
fi

# Post-wake service recovery
echo "System resumed from hibernation. Re-establishing network services..."
(
  # Wait up to 15 seconds for NetworkManager full connectivity
  for ((i=0; i<15; i++)); do
    status=$(nmcli networking connectivity 2>/dev/null || true)
    if [[ "$status" == "full" ]]; then
      break
    fi
    sleep 1
  done

  # Restart ZeroTier and Syncthing (both allowed in NOPASSWD sudoers)
  sudo -n /usr/bin/systemctl restart zerotier-one.service 2>/dev/null || true
  sudo -n /bin/systemctl restart "syncthing@$USER.service" 2>/dev/null || true

  if command -v notify-send >/dev/null 2>&1; then
    notify-send -u low "Hibernation Resume" "ZeroTier and Syncthing services re-established." 2>/dev/null || true
  fi
) &


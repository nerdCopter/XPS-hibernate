# Dell XPS 9500 — Sequential Hibernate Fix (NVIDIA 595 + Xubuntu 24.04)

**Hardware:** Dell XPS 15 9500 · GTX 1650 Ti (TU117M) · Intel i915 Optimus · kernel 6.14.8 · Xubuntu 24.04

**Problem:** `hibernate → wake → hibernate` hard-freezes on NVIDIA driver 595. First hibernate works; second always hard-freezes requiring a power cycle.

**Status:** ✅ Confirmed working as of 2026-06-12.

---

## Prerequisites — Swap / Resume Setup

Hibernation requires a swap partition (not swapfile) at least as large as your RAM. This is machine-specific and must be done once before running the fix script.

### 1. Verify swap is active and large enough

```bash
swapon --show        # must show a partition (TYPE=partition), not a file
free -h              # swap Total should be >= RAM Total
```

### 2. Configure GRUB resume parameter

```bash
# Find your swap partition UUID
SWAP_UUID=$(blkid -o value -s UUID $(swapon --show=NAME --noheadings | head -1))
echo $SWAP_UUID      # verify it looks like a UUID

# Add as a GRUB drop-in (survives grub-common upgrades)
echo "GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT resume=UUID=$SWAP_UUID\"" \
  | sudo tee /etc/default/grub.d/99-hibernate-resume.cfg

sudo update-grub
```

### 3. Configure initramfs resume

```bash
SWAP_UUID=$(blkid -o value -s UUID $(swapon --show=NAME --noheadings | head -1))
echo "resume=UUID=$SWAP_UUID" | sudo tee /etc/initramfs-tools/conf.d/resume
sudo update-initramfs -u -k all
```

### 4. Verify after reboot

```bash
# Should show major:minor of your swap device (e.g. 259:3), not 0:0
cat /sys/power/resume

# Should show the swap UUID
grep resume /proc/cmdline
```

> **Note:** The fix script (`fix-xps-i915-nvidia-595-hibernate.sh`) automatically detects and configures swap/resume if not already set, so steps 2–3 above are handled for you on a fresh install.

---

## Quick Fix

```bash
sudo bash scripts/fix-xps-i915-nvidia-595-hibernate.sh
```

No reboot required for the NVIDIA fix. If swap/resume was just configured for the first time, reboot first, then test with `sudo systemctl hibernate`.

---

## Root Cause

After wake from first hibernate, the Linux kernel runtime PM puts the NVIDIA GPU into D3 power state (`power/control=auto`). On the second hibernate, `nvidia-hibernate.service` calls `nvidia-sleep.sh` which writes to `/proc/driver/nvidia/suspend` while the GPU is still in D3 — the driver returns `-EIO`, `nvidia-hibernate.service` fails, the kernel then tries to freeze an un-prepared GPU, and the system hard-freezes.

**Fix:** A systemd `ExecStartPre` drop-in writes `on` to the GPU's `power/control` sysfs entry immediately before `nvidia-sleep.sh` runs. This synchronously wakes the GPU from D3 to D0. The drop-in fires at hibernate time (after the driver is fully initialized), not at boot — the boot-time equivalent via `tmpfiles.d` corrupts driver initialization and breaks even the first hibernate.

---

## Working Configuration

### What's enabled

| Component | State | Notes |
|---|---|---|
| `nvidia-hibernate.service` | enabled | Drop-in `force-d0.conf` / `d0-prewake.conf` wakes GPU to D0 prior to proc write |
| `nvidia-suspend.service` | enabled | Drop-in `force-d0.conf` / `d0-prewake.conf` wakes GPU to D0 prior to proc write |
| `nvidia-resume.service` | enabled | Handles resume orchestration |
| `/usr/lib/systemd/system-sleep/nvidia` sleep hook | Present (755) | Upstream package hook restored via apt on 2026-07-28; currently coexists stably |
| `/usr/lib/systemd/system-sleep/pre-post-sleep.sh` | Present (644) | Inactive (non-executable); standard OS recovery paths handle network/services |

*Note on the sleep hook:* The sleep hook ships with the NVIDIA package and handles `post` resume by calling `nvidia-sleep.sh resume`. In June 2026 testing it was renamed to avoid a duplicate resume call with `nvidia-resume.service`. Package updates reinstated it on July 28, 2026; in practice on driver 595 with `force-d0.conf` active, the system hibernates and resumes cleanly without regression.

### File map

| Repo path | System path | Notes |
|---|---|---|
| `configs/modprobe.d/zzz-nvidia-hibernate.conf` | `/etc/modprobe.d/zzz-nvidia-hibernate.conf` | `zzz-` prefix beats `/usr/lib/modprobe.d/nvidia-runtimepm.conf` |
| `configs/systemd/nvidia-hibernate.service.d/force-d0.conf` | `/etc/systemd/system/nvidia-hibernate.service.d/d0-prewake.conf` | **The fix** (wakes GPU to D0 at sleep time) |
| `configs/systemd/nvidia-suspend.service.d/force-d0.conf` | `/etc/systemd/system/nvidia-suspend.service.d/d0-prewake.conf` | Same fix for suspend |
| `configs/grub.d/99-hibernate-iommu.cfg` | `/etc/default/grub.d/99-hibernate-iommu.cfg` | Survives GRUB upgrades (`iommu=pt`) |
| `configs/grub.d/99-hibernate-override.cfg` | `/etc/default/grub.d/99-hibernate-override.cfg` | Survives GRUB upgrades (`nvidia-drm.fbdev=1`) |
| sudoers rule | `/etc/sudoers` or `/etc/sudoers.d/hibernate-user` | `<username> ALL=(root) NOPASSWD: /usr/bin/systemctl hibernate` |
| `configs/system-sleep/pre-post-sleep.sh` | `/usr/lib/systemd/system-sleep/pre-post-sleep.sh` | Mode 644 (inactive) |
| `scripts/hibernate-safe.sh` | `~/scripts/hibernate-safe.sh` | Shortcut trigger (`bash -lc '~/scripts/hibernate-safe.sh'`) — swap headroom check |

---

## What Does NOT Work on Driver 595 / TU117M

| Attempt | Result |
|---|---|
| `NVreg_DynamicPowerManagement=0x00/0x02` | Ignored — driver shows `0` regardless |
| `NVreg_UseKernelSuspendNotifiers=1` | Ignored — driver shows `0` regardless |
| `tmpfiles.d` `power/control=on` at boot | Breaks **first** hibernate (driver init corruption) |
| Sleep hook only, services disabled | Clean abort — hook has no `pre-hibernate` case |
| `ExecStart` replaced with no-VT wrapper | Hard freeze — VT switch is needed to stop Xorg rendering to GPU |
| Services enabled, no drop-in | Second hibernate hard-freezes (GPU in D3) |

---

## Driver 580 Fallback

Driver 580 uses `NVreg_DynamicPowerManagement=0x00` to keep the GPU at D0 always, which also fixes sequential hibernation but at a cost of ~2-5W extra idle GPU draw.

```bash
sudo bash scripts/fix-hibernate-stable-dpm0.sh
```

---

## Expected Kernel Messages

These appear in dmesg and are **normal / non-fatal**:

```
nvidia 0000:01:00.0: PM: pci_pm_freeze(): nv_pmops_freeze [nvidia] returns -5
nvidia 0000:01:00.0: PM: failed to freeze async: error -5
psmouse serio1: elantech: failed to query capabilities
```

The nvidia `-5` (EIO) errors come from the kernel's secondary PM path — they are async and non-fatal; hibernation completes via the services path. The elantech errors are a PS/2 timing issue on resume; the touchpad remains functional.

---

## References

- [NVIDIA/open-gpu-kernel-modules issue #922](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/922) — 580 PM regression
- [Arch Linux wiki: NVIDIA power management](https://wiki.archlinux.org/title/NVIDIA/Tips_and_tricks#Preserve_video_memory_after_suspend)

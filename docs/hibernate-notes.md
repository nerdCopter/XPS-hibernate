# Hibernation History & Post-Mortem (Dell XPS 15 9500)

## Current Status: WORKING on driver 595 (June 12, 2026)

Sequential hibernation (hibernate → wake → hibernate again) confirmed working.
Restore script: `sudo bash scripts/fix-xps-i915-nvidia-595-hibernate.sh`

---

## Working Configuration — Driver 595 (CURRENT)

Sequential hibernate confirmed working 2026-06-12, kernel 6.14.8, Xubuntu 24.04.

### Root cause of sequential hibernate failure on 595
After wake from first hibernate, kernel runtime PM (`power/control=auto`) puts GPU
into D3. `nvidia-sleep.sh` then writes "hibernate" to `/proc/driver/nvidia/suspend`
while GPU is in D3 → driver returns error → `nvidia-hibernate.service` fails →
kernel tries to freeze an un-prepared GPU → hard freeze.

**Fix:** `ExecStartPre` drop-in sets `power/control=on` right before the proc write.
This wakes the GPU synchronously from D3 to D0. Fires at hibernate time (after driver
is fully initialized), unlike the broken tmpfiles.d boot-time approach.

### NVIDIA module parameters (`/etc/modprobe.d/zzz-nvidia-hibernate.conf`)
```
options nvidia NVreg_EnableGpuFirmware=0
options nvidia-drm modeset=1 fbdev=1
```
Note: `NVreg_DynamicPowerManagement` and `NVreg_UseKernelSuspendNotifiers` are
**ignored by driver 595 on TU117M** — both show 0 in `/proc/driver/nvidia/params`
regardless of what is set. Do not add them; they have no effect.

### systemd services (must be ENABLED)
```
nvidia-hibernate.service  — enabled
nvidia-suspend.service    — enabled
nvidia-resume.service     — enabled
```

### Service drop-ins (THE FIX — must exist)
`/etc/systemd/system/nvidia-hibernate.service.d/force-d0.conf`
`/etc/systemd/system/nvidia-suspend.service.d/force-d0.conf`
```ini
[Service]
ExecStartPre=/bin/sh -c 'echo on > /sys/bus/pci/devices/0000:01:00.0/power/control'
```

### Sleep hook (`/usr/lib/systemd/system-sleep/nvidia`) — must be ABSENT
The 595 package hook has **no pre-hibernate case** — it only handles resume.
With services disabled and hook present, hibernate aborts cleanly (1-second black
screen). Hook must stay renamed to `nvidia.bak-reinstall`.
If re-enabled alongside services, the hook adds a duplicate resume call (double-resume).

### GRUB drop-ins in `/etc/default/grub.d/`
- `99-hibernate-iommu.cfg` — adds `iommu=pt`
- `99-hibernate-override.cfg` — adds `nvidia.NVreg_PreserveVideoMemoryAllocations=0 nvidia-drm.fbdev=1`

### Other files
- `/etc/sudoers.d/hibernate-&lt;username&gt;` — passwordless `systemctl hibernate` and `nvidia-smi` for &lt;username&gt;
- `/usr/lib/systemd/system-sleep/pre-post-sleep.sh` — network/service recovery on post-sleep (root:root 755)
- `~/scripts/hibernate-safe.sh` — swap headroom check + `sudo -n systemctl hibernate`

---

## What Does NOT Work on Driver 595 / TU117M

- `NVreg_DynamicPowerManagement=0x00/0x02` — **ignored**, shows 0 in params regardless
- `NVreg_UseKernelSuspendNotifiers=1` — **ignored**, shows 0 in params regardless
- Sleep hook alone (services disabled) — hook has no pre-hibernate case → clean abort
- `tmpfiles.d` setting `power/control=on` at boot — corrupts driver initialization, first hibernate hard-freezes
- Service drop-in replacing `ExecStart` with no-VT wrapper — hard freeze (VT switch IS needed; it stops Xorg from rendering to GPU during suspend, even on Optimus)
- Driver 595 with no drop-in and services enabled — second hibernate hard-freezes (GPU in D3)

---

## Expected Kernel Messages (Normal / Non-Fatal)

```
[ 172.x] nvidia 0000:01:00.0: PM: pci_pm_freeze(): nv_pmops_freeze [nvidia] returns -5
[ 172.x] nvidia 0000:01:00.0: PM: failed to freeze async: error -5
[1816.x] psmouse serio1: elantech: elantech_send_cmd query 0x02 failed
[1816.x] psmouse serio1: elantech: failed to query capabilities
```

The nvidia `-5` errors come from the kernel's secondary async PM path — non-fatal, hibernate completes via the services path. The elantech errors are PS/2 timing on resume; touchpad remains functional.

---

## Working Configuration — Driver 580 (ROLLBACK TARGET)

If driver 595+ causes regressions, revert to this exact state.

### NVIDIA module parameters (`/etc/modprobe.d/zzz-nvidia-hibernate.conf`)
```
options nvidia NVreg_DynamicPowerManagement=0x00
options nvidia NVreg_EnableGpuFirmware=0
options nvidia-drm modeset=1 fbdev=1
```

### systemd services (must be ENABLED)
```
nvidia-hibernate.service  — enabled
nvidia-suspend.service    — enabled
nvidia-resume.service     — enabled
```

### GRUB drop-ins in `/etc/default/grub.d/`
- `99-hibernate-iommu.cfg` — adds `iommu=pt`
- `99-hibernate-override.cfg` — adds `nvidia.NVreg_PreserveVideoMemoryAllocations=0 nvidia-drm.fbdev=1`

---

## Driver 595 vs 580 on TU117M

| | 580 | 595 |
|---|---|---|
| DPM=0x00 works | Yes — GPU stays at D0 | Ignored |
| UseKernelSuspendNotifiers | Not valid on 580 | Ignored on TU117M |
| Sequential hibernate fix | DPM=0x00 | ExecStartPre force-d0 drop-in |
| Idle GPU power | +2-5W (D0 always) | Normal (D3 allowed, woken only at hibernate) |

---

## Root Causes Diagnosed and Fixed

### Fix 1 — Removed conflicting nvidia sleep hook
`/usr/lib/systemd/system-sleep/nvidia` duplicated `nvidia-hibernate.service` and
`nvidia-resume.service`, causing `nvidia-sleep.sh "resume"` to be called twice on
wake → driver state corruption. **Action:** Removed (renamed to `.bak-reinstall`).

### Fix 2 — Sudoers for hibernate-safe.sh
No `/etc/sudoers.d/hibernate-&lt;username&gt;` existed. `hibernate-safe.sh` uses `sudo -n`
and was silently aborting. **Action:** Created `/etc/sudoers.d/hibernate-&lt;username&gt;`.

### Fix 3 — EnableGpuFirmware=0 (fixed first hibernate freeze)
Driver 580 regression (issue #922): GSP firmware on TU117M causes kernel PM freeze
deadlock. **Action:** `NVreg_EnableGpuFirmware=0` with `zzz-` prefix to beat
`/usr/lib/modprobe.d/nvidia-runtimepm.conf`.

### Fix 4 — DynamicPowerManagement=0x00 (fixed sequential hibernate on 580)
With DPM=0x01/0x02, GPU enters D3 between hibernations. On second hibernate,
`nv_pmops_freeze` attempts to save VRAM from an inaccessible GPU → -EIO → hard lockup.
DPM=0x00 keeps GPU at D0 always. **Action:** `NVreg_DynamicPowerManagement=0x00` (580 only).

### Fix 5 — ExecStartPre force-d0 drop-in (fixed sequential hibernate on 595)
DPM parameter ignored on 595/TU117M. GPU enters D3 via kernel runtime PM between
hibernations. ExecStartPre sets `power/control=on` at hibernate time to wake GPU
synchronously before the proc write. **Action:** Service drop-ins in
`nvidia-hibernate.service.d/` and `nvidia-suspend.service.d/`.

### Fix 6 — iommu=pt
Prevents IOMMU re-mapping hangs during PCI power state transitions.
**Action:** `/etc/default/grub.d/99-hibernate-iommu.cfg`.

---

## References
- [NVIDIA/open-gpu-kernel-modules issue #922](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/922)
- [Arch Linux wiki: NVIDIA power management](https://wiki.archlinux.org/title/NVIDIA/Tips_and_tricks#Preserve_video_memory_after_suspend)

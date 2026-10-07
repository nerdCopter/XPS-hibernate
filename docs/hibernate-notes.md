# Hibernation History, Status & Configuration Reference (Dell XPS 15 9500)

## Current Status: WORKING on Driver 595 (Audited September 18, 2026)

- **Operational Method:** Triggered reliably via keyboard/desktop shortcut:
  ```bash
  bash -lc '~/scripts/hibernate-safe.sh'
  ```
- **Stability:** Sequential hibernation (`hibernate → wake → hibernate again`) is confirmed stable and working well under prolonged usage (multi-day uptimes).
- **Environment:**
  - **OS:** Ubuntu 24.04 LTS (Xubuntu / XFCE)
  - **Kernel:** `6.14.8-061408-generic`
  - **Hardware:** Dell XPS 15 9500
  - **Graphics:** Intel UHD Graphics (i915 Optimus) + NVIDIA GeForce GTX 1650 Ti Mobile (TU117M, PCI `0000:01:00.0`)
  - **NVIDIA Driver:** Kernel module `595.84`, userspace libraries `595.91.07`

---

## 1. Hibernation Gatekeeper Script (`~/scripts/hibernate-safe.sh`)

### Behavior & Workflow
1. **Hostname Guard:** Confirms `$(hostname) == "XPS"`, aborting immediately on any other host.
2. **Flags Supported:**
   - `--check`: Runs memory/swap validation and reports headroom without triggering sleep.
   - `--dry-run`: Prints computed memory statistics and simulates hibernation without executing it.
3. **Swap Headroom Pre-flight Check:**
   - Reads `/proc/meminfo`: `MemTotal`, `MemAvailable`, `SwapFree`.
   - Computes `mem_used = MemTotal - MemAvailable`.
   - Computes `margin = SwapFree - mem_used`.
   - If `margin <= 0`, aborts with error: *"Hibernate blocked: not enough free swap for current RAM usage"*.
4. **Execution:**
   - Executes: `sudo -n systemctl hibernate`
   - **Architectural Design Note:** The script intentionally **does not** touch NVIDIA GPU power states, runtime PM, or call `nvidia-smi` directly. All GPU freeze and wake orchestration is delegated cleanly to systemd units.
5. **Post-Wake Service Recovery:**
   - Immediately upon waking from hibernation, `hibernate-safe.sh` launches a background subshell that:
     - Polls `nmcli networking connectivity` until NetworkManager reports `full` connectivity (up to 15s timeout).
     - Restarts `zerotier-one.service` via `sudo -n /usr/bin/systemctl restart zerotier-one.service`.
     - Restarts `syncthing@$USER.service` via `sudo -n /bin/systemctl restart "syncthing@$USER.service"`.
     - Sends a lightweight desktop notification confirming service re-establishment.
6. **Sudoers Permissions:**
   - Passwordless execution is permitted via rules in `/etc/sudoers`:
     - `<username> ALL=(root) NOPASSWD: /usr/bin/systemctl hibernate`
     - `<username> ALL=(root) NOPASSWD: /usr/bin/systemctl restart zerotier-one.service`
     - `<username> ALL=(root) NOPASSWD: /bin/systemctl restart syncthing@<username>.service`

---

## 2. Active OS-Level Settings & Kernel Parameters

### Kernel Command-Line (`/proc/cmdline`)
```text
BOOT_IMAGE=/boot/vmlinuz-6.14.8-061408-generic root=UUID=eabcd191-3bda-4a99-8049-5d1f99b1b352 ro nouveau.modeset=0 resume=UUID=1906b2fa-1a35-4e15-80a9-7bd847dfcfdf quiet splash iommu=pt nvidia.NVreg_PreserveVideoMemoryAllocations=0 nvidia-drm.fbdev=1 nvidia.NVreg_PreserveVideoMemoryAllocations=1 vt.handoff=7
```

Key parameters:
- `resume=UUID=1906b2fa-1a35-4e15-80a9-7bd847dfcfdf`: Points to dedicated swap partition (~18.0 GiB).
- `iommu=pt`: Set via `/etc/default/grub.d/99-hibernate-iommu.cfg`. Prevents IOMMU re-mapping hangs during PCI power state transitions on Optimus hardware.
- `nvidia-drm.fbdev=1`: Set via `/etc/default/grub.d/99-hibernate-override.cfg`. Required on kernel 6.11+ for stable display/console restoration after resume.
- `nvidia.NVreg_PreserveVideoMemoryAllocations=1`: Set via `/etc/default/grub.d/nvidia-power-management.cfg`. Alphabetically sorts after `99-hibernate-override.cfg`, so `=1` applies at runtime.

### NVIDIA Modprobe Configurations
- **/etc/modprobe.d/zzz-nvidia-hibernate.conf**:
  ```ini
  options nvidia NVreg_EnableGpuFirmware=0
  options nvidia-drm modeset=1 fbdev=1
  ```
  - `NVreg_EnableGpuFirmware=0`: **CRITICAL** on TU117M (Turing). Disables GSP firmware which causes kernel PM freeze deadlock on hibernate.
- **/etc/modprobe.d/nvidia-graphics-drivers-kms.conf**:
  ```ini
  options nvidia_drm modeset=1
  options nvidia NVreg_PreserveVideoMemoryAllocations=1
  options nvidia NVreg_TemporaryFilePath=/var
  ```
- **/usr/lib/modprobe.d/nvidia-runtimepm.conf**:
  ```ini
  options nvidia "NVreg_DynamicPowerManagement=0x02"
  ```

### Live Runtime Module Parameters (`/proc/driver/nvidia/params`)
- `EnableGpuFirmware: 0` (GSP disabled)
- `PreserveVideoMemoryAllocations: 1` (VRAM saved/restored across sleep)
- `DynamicPowerManagement: 2` (D3cold runtime PM active when idle)
- `UseKernelSuspendNotifiers: 0`

*(Note: On driver 595 with TU117M, `NVreg_DynamicPowerManagement=0x00` and `NVreg_UseKernelSuspendNotifiers=1` are ignored by the driver; runtime PM operates under the kernel sysfs control).*

---

## 3. NVIDIA Systemd Services & Drop-In Configuration

All three standard NVIDIA sleep services are **ENABLED**:
- `nvidia-hibernate.service` (Runs Before=`systemd-hibernate.service`)
- `nvidia-suspend.service` (Runs Before=`systemd-suspend.service`)
- `nvidia-resume.service` (Runs After=`systemd-suspend.service`, `systemd-hibernate.service`)

### The Pre-Wake Fix Drop-Ins
- `/etc/systemd/system/nvidia-hibernate.service.d/d0-prewake.conf`
- `/etc/systemd/system/nvidia-suspend.service.d/d0-prewake.conf`

```ini
[Service]
ExecStartPre=/bin/sh -c 'echo on > /sys/bus/pci/devices/0000:01:00.0/power/control'
```

### Mechanism
- After the first resume from hibernate, kernel runtime PM (`power/control=auto`) places the idle GPU into power state **D3**.
- Without this drop-in, `nvidia-hibernate.service` runs `nvidia-sleep.sh "hibernate"` which attempts to write to `/proc/driver/nvidia/suspend` while the GPU is in D3. The driver returns `-EIO`, the unit fails, the kernel freezes an unprepared GPU, and the system hard-locks.
- With `ExecStartPre`, `power/control` is set to `on` immediately before the proc write, waking the GPU synchronously to **D0**.
- Because this executes at hibernate time rather than boot time, it completely avoids the driver initialization breakage caused by boot-time `tmpfiles.d` approaches.

---

## 4. System-Sleep Hooks Status (Triggers Breakdown)

Audited `/usr/lib/systemd/system-sleep/`:

| Hook File | Status / Permissions | Function & Notes |
|---|---|---|
| `/usr/lib/systemd/system-sleep/nvidia` | **PRESENT (755 executable)**<br>*(Restored Jul 28, 2026 by package update)* | Package hook. Contains a `post` resume trigger: calls `/usr/bin/nvidia-sleep.sh "resume"`. Back in June 2026, this was renamed to `.bak-reinstall` to eliminate duplicate resume calls with `nvidia-resume.service`. Package updates reinstated it. Currently, it coexists alongside `nvidia-resume.service` without causing regressions or lockups on this system. |
| `/usr/lib/systemd/system-sleep/nvidia.bak-reinstall` | **PRESENT (755)**<br>*(Dated Apr 24, 2026)* | Historical backup created during June fix. |
| `/usr/lib/systemd/system-sleep/pre-post-sleep.sh` | **PRESENT (644 non-executable)** | Custom network & service recovery script (NetworkManager bounce, Syncthing/ZeroTier restart). Because it is mode 644 (not executable), **systemd-sleep does NOT execute it**. Networking and background services currently recover through native OS mechanisms. |
| Other hooks | `fixbacklight`, `hdparm`, `sysstat.sleep`, `tlp`, `unattended-upgrades` | Standard system/distro maintenance hooks. |

---

## 5. Expected Kernel Diagnostic Messages (Normal / Non-Fatal)

These kernel log entries are known and **non-fatal**:
```text
nvidia 0000:01:00.0: PM: pci_pm_freeze(): nv_pmops_freeze [nvidia] returns -5
nvidia 0000:01:00.0: PM: failed to freeze async: error -5
psmouse serio1: elantech: elantech_send_cmd query 0x02 failed
psmouse serio1: elantech: failed to query capabilities
```
- **NVIDIA `-5` (EIO) error:** Originates from the kernel's secondary asynchronous PM freeze pass. It is non-fatal; hibernation completes properly through the systemd service path.
- **Elantech error:** PS/2 bus timing jitter upon resume; the touchpad recovers and functions normally.

---

## 6. What Does NOT Work on Driver 595 / TU117M (Dead Ends Reference)

- `NVreg_DynamicPowerManagement=0x00/0x02` — Ignored by driver 595 on TU117M.
- `NVreg_UseKernelSuspendNotifiers=1` — Ignored by driver 595 on TU117M.
- Sleep hook alone with services disabled — Hook has no `pre-hibernate` case; causes clean abort (1-second black screen).
- `tmpfiles.d` forcing `power/control=on` at boot — Corrupts driver initialization; first hibernate hard-freezes.
- Replacing `ExecStart` with no-VT wrapper — Causes hard freeze (VT switch is necessary to prevent Xorg from writing to GPU memory during suspend).
- Services enabled without `d0-prewake.conf` drop-in — Second hibernate hard-freezes due to GPU remaining in D3.

---

## 7. Rollback Reference: Driver 580 Baseline

If ever downgrading to driver 580:
1. Set `/etc/modprobe.d/zzz-nvidia-hibernate.conf`:
   ```ini
   options nvidia NVreg_DynamicPowerManagement=0x00
   options nvidia NVreg_EnableGpuFirmware=0
   options nvidia-drm modeset=1 fbdev=1
   ```
   *(On 580, `DPM=0x00` keeps the GPU in D0 permanently, drawing ~2-5W extra idle power but preventing the second-hibernate lockup).*
2. Systemd services `nvidia-hibernate`, `nvidia-suspend`, `nvidia-resume` remain enabled.
3. Keep `iommu=pt` in `/etc/default/grub.d/99-hibernate-iommu.cfg`.

---

## 8. File Reference Map

| File Path | Description | Current State |
|---|---|---|
| `~/scripts/hibernate-safe.sh` | Main user trigger script (swap check + hibernate) | Active (mode 755) |
| `/etc/sudoers` | Passwordless hibernate rule | Active (`NOPASSWD: /usr/bin/systemctl hibernate`) |
| `/etc/systemd/system/nvidia-hibernate.service.d/d0-prewake.conf` | D0 pre-wake drop-in for hibernate | Active |
| `/etc/systemd/system/nvidia-suspend.service.d/d0-prewake.conf` | D0 pre-wake drop-in for suspend | Active |
| `/etc/modprobe.d/zzz-nvidia-hibernate.conf` | Module options (`EnableGpuFirmware=0`, `fbdev=1`) | Active |
| `/etc/default/grub.d/99-hibernate-iommu.cfg` | GRUB drop-in for `iommu=pt` | Active |
| `/etc/default/grub.d/99-hibernate-override.cfg` | GRUB drop-in for `fbdev=1` | Active |
| `/usr/lib/systemd/system-sleep/nvidia` | Upstream package sleep hook | Active (755, coexisting) |
| `/usr/lib/systemd/system-sleep/pre-post-sleep.sh` | Post-sleep recovery script | Inactive (mode 644) |
| `~/temp/hibernate/` | Standalone configuration backup directory | Preserved |
| `~/temp/xps-9500-hibernate/` | Git repository for XPS hibernate configuration | Preserved |

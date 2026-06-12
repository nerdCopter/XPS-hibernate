#!/usr/bin/env bash
# CONFIRMED FIX — driver 595, sequential hibernate on XPS 9500 / GTX 1650 Ti (TU117M)
# Run as root (sudo bash fix-xps-i915-nvidia-595-hibernate.sh). No reboot required unless swap/resume
# was not previously configured (script will tell you if a reboot is needed).
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REAL_USER="${SUDO_USER:-$USER}"
REBOOT_NEEDED=false

# ── Swap / resume setup ────────────────────────────────────────────────────────
SWAP_DEV=$(swapon --show=NAME --noheadings 2>/dev/null | head -1)
if [ -z "$SWAP_DEV" ]; then
    echo "ERROR: No active swap found. Hibernation requires a swap partition >= RAM size."
    echo "       Activate swap first: swapon /dev/sdXN  or  swapon /path/to/swapfile"
    exit 1
fi

SWAP_UUID=$(blkid -o value -s UUID "$SWAP_DEV" 2>/dev/null || true)
if [ -z "$SWAP_UUID" ]; then
    echo "ERROR: Could not determine UUID for swap device $SWAP_DEV"
    exit 1
fi
echo "Swap device: $SWAP_DEV  UUID: $SWAP_UUID"

# GRUB resume= drop-in (skip if any grub config already has resume=)
if ! grep -rq "resume=" /etc/default/grub /etc/default/grub.d/ 2>/dev/null; then
    cat > /etc/default/grub.d/99-hibernate-resume.cfg << EOF
GRUB_CMDLINE_LINUX_DEFAULT="\$GRUB_CMDLINE_LINUX_DEFAULT resume=UUID=$SWAP_UUID"
EOF
    update-grub
    echo "GRUB resume= configured."
    REBOOT_NEEDED=true
else
    echo "GRUB resume= already configured — skipping."
fi

# initramfs resume (skip if already set to this UUID)
INITRAMFS_RESUME_FILE=/etc/initramfs-tools/conf.d/resume
if ! grep -qs "resume=UUID=$SWAP_UUID" "$INITRAMFS_RESUME_FILE" 2>/dev/null; then
    echo "resume=UUID=$SWAP_UUID" > "$INITRAMFS_RESUME_FILE"
    update-initramfs -u -k all
    echo "initramfs resume= configured."
    REBOOT_NEEDED=true
else
    echo "initramfs resume= already configured — skipping."
fi

# ── Disable sleep hook — it has no pre-hibernate case (resume only); services handle pre
if [ -f /usr/lib/systemd/system-sleep/nvidia ]; then
    mv /usr/lib/systemd/system-sleep/nvidia \
       /usr/lib/systemd/system-sleep/nvidia.bak-reinstall
    echo "Sleep hook disabled."
fi

# modprobe: EnableGpuFirmware=0 required on TU117M; DPM/UseKernelSuspendNotifiers ignored on 595
install -m 644 "$REPO_DIR/configs/modprobe.d/zzz-nvidia-hibernate.conf" \
    /etc/modprobe.d/zzz-nvidia-hibernate.conf

# ExecStartPre drop-ins: wake GPU from D3 to D0 before proc write (the fix)
mkdir -p /etc/systemd/system/nvidia-hibernate.service.d
install -m 644 "$REPO_DIR/configs/systemd/nvidia-hibernate.service.d/force-d0.conf" \
    /etc/systemd/system/nvidia-hibernate.service.d/force-d0.conf

mkdir -p /etc/systemd/system/nvidia-suspend.service.d
install -m 644 "$REPO_DIR/configs/systemd/nvidia-suspend.service.d/force-d0.conf" \
    /etc/systemd/system/nvidia-suspend.service.d/force-d0.conf

# GRUB drop-ins (survive grub-common upgrades)
install -m 644 "$REPO_DIR/configs/grub.d/99-hibernate-iommu.cfg" \
    /etc/default/grub.d/99-hibernate-iommu.cfg
install -m 644 "$REPO_DIR/configs/grub.d/99-hibernate-override.cfg" \
    /etc/default/grub.d/99-hibernate-override.cfg

# Network recovery hook on wake
install -m 755 "$REPO_DIR/configs/system-sleep/pre-post-sleep.sh" \
    /usr/lib/systemd/system-sleep/pre-post-sleep.sh
chown root:root /usr/lib/systemd/system-sleep/pre-post-sleep.sh

# Sudoers: passwordless hibernate for the invoking user
cat > /etc/sudoers.d/hibernate-user << EOF
$REAL_USER ALL=(root) NOPASSWD: /usr/bin/systemctl hibernate
$REAL_USER ALL=(root) NOPASSWD: /usr/bin/nvidia-smi
EOF
chmod 440 /etc/sudoers.d/hibernate-user
echo "Sudoers written for user: $REAL_USER"

# Enable services
systemctl enable nvidia-hibernate.service nvidia-suspend.service nvidia-resume.service
systemctl daemon-reload

echo
if [ "$REBOOT_NEEDED" = true ]; then
    echo "Done. REBOOT REQUIRED (swap/resume was just configured)."
    echo "After reboot, verify: cat /sys/power/resume  (should not be 0:0)"
    echo "Then test: sudo systemctl hibernate"
else
    echo "Done. No reboot required — test with: sudo systemctl hibernate"
fi
echo "Services: $(systemctl is-enabled nvidia-hibernate.service nvidia-suspend.service nvidia-resume.service | tr '\n' ' ')"

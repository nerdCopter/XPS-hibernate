#!/usr/bin/env bash
# CONFIRMED FIX — driver 595, sequential hibernate on XPS 9500 / GTX 1650 Ti (TU117M)
# Run as root (sudo bash fix-595-d0-prewake.sh). No reboot required.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REAL_USER="${SUDO_USER:-$USER}"

# Disable sleep hook — it has no pre-hibernate case (resume only); services handle pre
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
install -m 644 "$REPO_DIR/configs/systemd/nvidia-hibernate.service.d/d0-prewake.conf" \
    /etc/systemd/system/nvidia-hibernate.service.d/d0-prewake.conf

mkdir -p /etc/systemd/system/nvidia-suspend.service.d
install -m 644 "$REPO_DIR/configs/systemd/nvidia-suspend.service.d/d0-prewake.conf" \
    /etc/systemd/system/nvidia-suspend.service.d/d0-prewake.conf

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
echo "Done. No reboot required — test with: sudo systemctl hibernate"
echo "Services: $(systemctl is-enabled nvidia-hibernate.service nvidia-suspend.service nvidia-resume.service | tr '\n' ' ')"

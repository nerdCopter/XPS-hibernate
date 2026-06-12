#!/usr/bin/env bash
# FALLBACK — driver 580, DPM=0x00 keeps GPU at D0 always (~2-5W extra idle draw)
# Use if driver 595 ever fully regresses.
set -euo pipefail

cat > /etc/modprobe.d/zzz-nvidia-hibernate.conf << 'EOF'
options nvidia NVreg_DynamicPowerManagement=0x00
options nvidia NVreg_EnableGpuFirmware=0
options nvidia-drm modeset=1 fbdev=1
EOF

systemctl enable nvidia-hibernate.service nvidia-suspend.service nvidia-resume.service
update-initramfs -u -k all

echo "Done. Reboot required."
echo "After reboot verify:"
echo "  cat /sys/module/nvidia/parameters/DynamicPowerManagement  # expect 0"
echo "  cat /sys/module/nvidia/parameters/EnableGpuFirmware       # expect 0"

#!/usr/bin/env bash
# Makes the Medion laptop behave like a server:
#  - closing the lid does nothing
#  - suspend/hibernate are impossible (masked)
#  - auto-reboot on kernel panic/oops
#  - hardware watchdog reboots the box if the system hangs
# Run with: sudo bash server-power-setup.sh
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run with sudo"; exit 1; }

# 1. Ignore the lid switch and never act on idle
install -d /etc/systemd/logind.conf.d
cat > /etc/systemd/logind.conf.d/10-server.conf <<'EOF'
[Login]
HandleLidSwitch=ignore
HandleLidSwitchExternalPower=ignore
HandleLidSwitchDocked=ignore
HandleSuspendKey=ignore
HandleHibernateKey=ignore
IdleAction=ignore
EOF

# 2. Make sleep impossible, whatever asks for it
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target

# 3. Reboot 10s after a kernel panic; treat oopses as panics
cat > /etc/sysctl.d/90-server-autoreboot.conf <<'EOF'
kernel.panic = 10
kernel.panic_on_oops = 1
EOF
sysctl --system >/dev/null

# 4. Hardware watchdog: if systemd stops responding for 30s, the board resets
install -d /etc/systemd/system.conf.d
cat > /etc/systemd/system.conf.d/10-watchdog.conf <<'EOF'
[Manager]
RuntimeWatchdogSec=30s
RebootWatchdogSec=2min
EOF
systemctl daemon-reexec

# 5. WireGuard: start at boot, only once the network and DNS are up,
#    and keep retrying (e.g. endpoint hostname not resolvable yet)
install -d /etc/systemd/system/wg-quick@.service.d
cat > /etc/systemd/system/wg-quick@.service.d/10-autostart.conf <<'EOF'
[Unit]
Wants=network-online.target
After=network-online.target NetworkManager-wait-online.service systemd-resolved.service
StartLimitIntervalSec=0

[Service]
Restart=on-failure
RestartSec=15
EOF
systemctl daemon-reload
shopt -s nullglob
WG_CONFS=(/etc/wireguard/*.conf)
if (( ${#WG_CONFS[@]} == 0 )); then
    echo "WARNING: no /etc/wireguard/*.conf found, WireGuard not enabled"
fi
for conf in "${WG_CONFS[@]}"; do
    iface=$(basename "$conf" .conf)
    echo "Enabling wg-quick@$iface"
    systemctl enable "wg-quick@$iface"
    # if it was started by hand, restart it under systemd so it is tracked
    if ip link show "$iface" &>/dev/null && ! systemctl is-active -q "wg-quick@$iface"; then
        wg-quick down "$iface" || true
    fi
    systemctl restart "wg-quick@$iface"
done

# 6. Apply logind change (does not end SSH sessions on current systemd)
systemctl restart systemd-logind

echo "Done. Check with:"
echo "  systemctl status 'wg-quick@*'   # active, enabled"
echo "  sudo wg show                    # recent handshake"
echo "  systemd-analyze cat-config systemd/logind.conf | grep Lid"
echo "  systemctl status sleep.target   # should say masked"
echo "  sysctl kernel.panic"
echo "  systemctl show -p RuntimeWatchdogUSec"

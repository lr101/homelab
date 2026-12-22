#!/usr/bin/env bash
# Creates the Dokploy VM on the Dell and connects it to Traefik. Safe to run again: it never touches an existing VM.
#   sudo ./setup-host.sh ~/.ssh/id_ed25519.pub
set -euo pipefail
cd "$(dirname "$0")"

memory_mb=${MEMORY_MB:-4096}
vcpus=${VCPUS:-4}
disk_gb=${DISK_GB:-60}
images=/var/lib/libvirt/images
release=https://cloud-images.ubuntu.com/noble/current
image=noble-server-cloudimg-amd64.img

die() { echo "Error: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "run with sudo"
[ -f "${1:-}" ] || die "pass the path of your SSH public key"
ssh_key=$(head -n 1 "$1")
[[ $ssh_key =~ ^(ssh-|ecdsa-|sk-) ]] || die "$1 is not an SSH public key"
[ -e /dev/kvm ] || die "/dev/kvm is missing: enable virtualization in the BIOS"
for cmd in virsh virt-install qemu-img iptables curl; do
  command -v "$cmd" >/dev/null || die "$cmd is missing: sudo dnf install libvirt virt-install qemu-kvm qemu-img iptables-nft"
done

echo "==> Firewall and proxies"
install -m 755 host/dokploy-firewall /usr/local/sbin/dokploy-firewall
install -m 644 host/*.service host/*.socket /etc/systemd/system/
if command -v getsebool >/dev/null && getsebool systemd_socket_proxyd_connect_any >/dev/null 2>&1; then
  setsebool -P systemd_socket_proxyd_connect_any on
fi
systemctl daemon-reload
systemctl enable dokploy-firewall.service dokploy-web.socket dokploy-ui.socket
systemctl restart dokploy-firewall.service
systemctl restart dokploy-web.socket dokploy-ui.socket

echo "==> libvirt"
if systemctl cat virtqemud.service >/dev/null 2>&1; then
  for unit in virtqemud virtnetworkd virtstoraged virtnodedevd; do
    systemctl enable --now "$unit.socket"
  done
  # The services, not only the sockets, start the VM and its network at boot.
  systemctl enable virtqemud.service virtnetworkd.service
else
  systemctl enable --now libvirtd.service
fi
export LIBVIRT_DEFAULT_URI=qemu:///system
virsh net-info dokploy >/dev/null 2>&1 || virsh net-define vm/network.xml
virsh net-autostart dokploy
virsh net-list --name | grep -qx dokploy || virsh net-start dokploy

if virsh dominfo dokploy >/dev/null 2>&1; then
  echo "The VM exists already; left unchanged."
  exit 0
fi

echo "==> VM"
disk=$images/dokploy.qcow2
[ ! -e "$disk" ] || die "$disk exists without a VM: move it away first"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fL "$release/$image" -o "$work/$image"
curl -fsSL "$release/SHA256SUMS" -o "$work/SHA256SUMS"
(cd "$work" && grep " \*$image\$" SHA256SUMS | sha256sum -c -)
qemu-img convert -O qcow2 "$work/$image" "$disk"
qemu-img resize "$disk" "${disk_gb}G"

template=$(<vm/user-data.tmpl)
template=${template//@SSH_KEY@/"$ssh_key"}
template=${template//@PROVISION_B64@/"$(base64 -w0 vm/provision.sh)"}
printf '%s\n' "$template" > "$work/user-data"
printf 'instance-id: dokploy-1\nlocal-hostname: dokploy\n' > "$work/meta-data"

virt-install --name dokploy --osinfo ubuntu24.04 --import --autostart --noautoconsole \
  --memory "$memory_mb" --vcpus "$vcpus" --cpu host-passthrough \
  --disk "path=$disk,bus=virtio,discard=unmap" \
  --network network=dokploy,model=virtio,mac=52:54:00:d0:c1:0a \
  --cloud-init "user-data=$work/user-data,meta-data=$work/meta-data"

echo
echo "The VM installs Dokploy now (about 5 to 10 minutes). Follow it with:"
echo "  ssh ubuntu@10.231.150.10 sudo tail -f /var/log/cloud-init-output.log"

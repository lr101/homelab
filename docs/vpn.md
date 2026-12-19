# VPN (WireGuard)

The homelab uses **WireGuard** to connect all servers, phones, and laptops into one encrypted private network (`10.217.236.0/24`). The WireGuard server runs on the **Ionos VPS** at `10.217.236.1` (UDP port `51820`).

## Why a VPN?

- **Security:** Admin dashboards, photo libraries, smart home controls, and coding servers are never exposed to the public internet.
- **Works from anywhere:** Whether you are on hotel Wi-Fi or mobile data, turning on WireGuard makes your device behave as if it is on the homelab network.
- **No home router port forwarding:** Home servers dial *out* to Ionos and keep the tunnel open with `PersistentKeepalive = 25`.

## Network summary

| Setting | Value | Notes |
| :--- | :--- | :--- |
| Subnet | `10.217.236.0/24` | Private VPN IP range |
| Server IPs | `.1` Ionos, `.3` ThinkPad, `.12` Medion, `.18` NAS, `.22` Dell | Static VPN addresses for core hosts |
| DNS Server | `10.217.236.1` | AdGuard Home on Ionos |
| Listen port | `51820/udp` | WireGuard endpoint on Ionos |
| Keepalive | `25` seconds | Keeps NAT connections open from the basement |
| MTU | `1400` (or lower, e.g., `1280`–`1380`) | **Must stay low** on fiber (see Lessons learned) |
| Management UI | `https://wg.ionos.lr-projects.de` | WG-Portal v2 (VPN-only, Pocket ID SSO) |

## How WireGuard management works (WG-Portal)

WireGuard peers are managed through **WG-Portal** ([`ionos/wg-portal/`](../ionos/wg-portal/README.md)) without giving up standard WireGuard client configs or making VPN boot depend on Docker:

- **Live peer changes (no restarts):** WG-Portal talks directly to the Linux kernel `wg0` interface via netlink (`wgctrl`), so adding, editing, or revoking peers applies immediately without dropping active VPN or SSH tunnels.
- **Docker-independent boot:** Host systemd `wg-quick@wg0` remains enabled (`restore_state: false` in WG-Portal). Even if Docker hangs or fails on reboot, the host brings `wg0` up directly from `/etc/wireguard/wg0.conf`.
- **Validated atomic sync:** WG-Portal writes staged configs to `ionos/wg-portal/data/wg-staged/wg0.conf`; a host systemd path watcher (`wg-portal-sync-wg0.path`) strips `SaveConfig`, validates syntax and kernel parsing (`wg-quick strip` + `wg setconf` in a disposable namespace), and atomically swaps `/etc/wireguard/wg0.conf` (`0600`) so a crash or bad write cannot corrupt the boot config.
- **Backups & break-glass access:** Autorestic backs up a consistent online SQLite snapshot (`sqlite.db.snapshot`), the last validated `wg0.conf`, and `.env`. A local admin account remains enabled in `.env` as a fallback if Pocket ID on Medion is unreachable.

## Example: Connect a phone or laptop

### Option 1: Phone (Android / iOS)

1. Install the official **WireGuard** app from the App Store or Google Play.
2. Ask the homelab admin to generate a client config on Ionos (see below) and display its QR code.
3. In the WireGuard app, tap **+ → Scan from QR code**, give the tunnel a name (for example, `Homelab`), and toggle it **On**.
4. Test it by opening `https://home.thinkpad.lr-projects.de` or `https://immich.medion.lr-projects.de`.

### Option 2: Create a new client config (via WG-Portal)

Peers are managed through **WG-Portal** at `https://wg.ionos.lr-projects.de` (VPN-only, Pocket ID SSO; see [`ionos/wg-portal/README.md`](../ionos/wg-portal/README.md)). Adding or revoking a peer updates the live `wg0` interface immediately without restarting WireGuard and atomically syncs `/etc/wireguard/wg0.conf`.

1. Open `https://wg.ionos.lr-projects.de` over the VPN and sign in with Pocket ID.
2. Under `wg0`, create a new peer — WG-Portal allocates the next free `10.217.236.x/32` IP, applies the default DNS (`10.217.236.1`), MTU (`1400`), and keepalive (`25`), and generates a downloadable `.conf` file and QR code.

Example generated client config:

```ini
[Interface]
Address = 10.217.236.30/32
PrivateKey = <generated-private-key>
DNS = 10.217.236.1
MTU = 1400

[Peer]
PublicKey = <ionos-server-public-key>
PresharedKey = <generated-preshared-key>
Endpoint = <ionos-public-ip>:51820
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
```

> **Tip:** To route *only* homelab traffic through the VPN (split-tunnel) instead of all internet traffic, change `AllowedIPs` on the client from `0.0.0.0/0, ::/0` to `10.217.236.0/24`.

## Lessons learned

### 1. Keep MTU low on fiber internet

**Symptom:** The VPN connects, `ping` works, and small pages load—but HTTPS websites hang halfway, Nextcloud uploads freeze, or SSH freezes right after login.

**Why it happens:** Standard Ethernet packets are `1500` bytes (the **MTU**, or Maximum Transmission Unit). Our house's **optic fiber connection** adds encapsulation overhead (such as PPPoE, VLAN tags, or carrier tunneling), shrinking the usable packet size before it even reaches the internet. WireGuard then adds another 60–80 bytes of UDP and encryption headers on top. When a packet exceeds the real path MTU and gets silently dropped, large TLS handshakes and data transfers stall.

**Fix:** Set a lower `MTU` in `[Interface]` on **both** the server and client configs. WG-Portal's `wg0` interface defaults new peers to `MTU = 1400`, and if you still see hangs on a restrictive fiber or mobile network, lower it to `1360` or `1280` (the safe IPv6 minimum).

**How to test the maximum working packet size from Linux:**

```bash
# Send an unfragmentable packet over the tunnel (-M do = don't fragment).
# Payload 1352 + 28 bytes IP/ICMP header = 1380 byte packet.
ping -c 3 -M do -s 1352 10.217.236.1
```

If you see `Frag needed` or `100% packet loss`, lower `-s` in steps of 20 until pings succeed, then set `MTU` to `(working -s value) + 28`.

### 2. DNS resets after a Linux server reboots

On Medion, rebooting can overwrite `/etc/resolv.conf` so the host stops using WireGuard's DNS (`10.217.236.1`). Restarting WireGuard restores it:

```bash
sudo systemctl restart wg-quick@wg0
```

### 3. Check tunnel health quickly

If a server is unreachable over VPN, SSH in over the local LAN and check the latest handshake time:

```bash
sudo wg show
```

A healthy peer shows `latest handshake: <under 2 minutes ago>`. If no handshake appears, verify the endpoint, firewall (UDP `51820`), and MTU.

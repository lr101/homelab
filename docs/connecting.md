# Connecting to Devices

There are two ways to manage a homelab machine: through a **web browser** (easiest for everyday tasks) or over **SSH** (best for deploying Git changes and running commands). Before connecting to any private machine, turn on **WireGuard VPN** (see [VPN](./vpn.md)) or connect to the home Wi-Fi.

## Quick reference

| Device | VPN IP | Web admin (Browser) | Terminal (SSH) | Notes |
| :--- | :--- | :--- | :--- | :--- |
| **Ionos** | `10.217.236.1` | `https://admin.ionos.lr-projects.de` (Cockpit) | `ssh ionos` | Requires VPN + Pocket ID SSO for Cockpit |
| **ThinkPad** | `10.217.236.3` | — (SSH only) | `ssh thinkpad` | No Cockpit panel; connect with SSH |
| **Medion** | `10.217.236.12` | `https://admin.medion.lr-projects.de` (Cockpit) | `ssh medion` | Requires VPN + Pocket ID SSO for Cockpit |
| **Synology NAS** | `10.217.236.18` | `https://nas.lr-projects.de` (DSM) | `ssh nas` | Web UI for files/storage; SSH for admin/SFTP |
| **Dell** | `10.217.236.22` | `https://admin.dell.lr-projects.de` (Cockpit) | `ssh dell` | Requires VPN + Pocket ID SSO for Cockpit |

> **Tip:** To use apps (like Immich, Jellyfin, Home Assistant, or Dad's T3 Code), you don't need Cockpit or SSH—just open `https://home.lr-projects.de` and click the app link.

## Option 1: Connect in the browser (easiest)

### Linux servers (Cockpit)

Medion, Dell, and Ionos run **Cockpit**, a web dashboard that lets you check CPU/RAM, read logs, reboot the machine, and open a built-in terminal without installing an SSH client.

1. Turn on **WireGuard VPN**.
2. Open the server's admin URL (for example, `https://admin.medion.lr-projects.de`).
3. Sign in with your **Pocket ID** passkey (first gate).
4. Sign in with the server's **Linux username and password** (second gate).
5. Use the left sidebar to open **Overview**, **Logs**, **Storage**, or **Terminal**.

### Synology NAS (DSM)

1. Open `https://nas.lr-projects.de` (over VPN or home network).
2. Sign in with your Synology account.
3. Use **File Station** to browse files or **Storage Manager** to check disk health.

## Option 2: Connect with SSH (Terminal)

**SSH** (Secure Shell) opens a command line on a remote server. It works from Linux, macOS Terminal, or Windows PowerShell (`ssh` is built into Windows 10/11).

### Step 1: Create an SSH key (one-time setup)

On your own computer, generate an `ed25519` key pair:

```bash
ssh-keygen -t ed25519 -C "dad-laptop"
```

Press **Enter** to accept the default file path (`~/.ssh/id_ed25519`) and optionally set a passphrase. This creates two files:

- `~/.ssh/id_ed25519` — Your **private key** (never share it).
- `~/.ssh/id_ed25519.pub` — Your **public key** (safe to copy to servers).

### Step 2: Copy your public key to each server

Run `ssh-copy-id` for each Linux host (or send your `~/.ssh/id_ed25519.pub` text to the homelab admin to add to `~/.ssh/authorized_keys`):

```bash
ssh-copy-id <user>@<server-vpn-ip>
```

For the **Synology NAS**, follow the manual `authorized_keys` permissions steps in [`shared/backup/SETUP_SYNOLOGY.md`](../shared/backup/SETUP_SYNOLOGY.md).

### Step 3: Add shortcuts in `~/.ssh/config`

Save short host aliases in `~/.ssh/config` so you don't have to remember IP addresses or usernames:

```sshconfig
Host ionos
    HostName 10.217.236.1
    User <user>
    IdentityFile ~/.ssh/id_ed25519

Host thinkpad
    HostName 10.217.236.3
    User <user>
    IdentityFile ~/.ssh/id_ed25519

Host medion
    HostName 10.217.236.12
    User <user>
    IdentityFile ~/.ssh/id_ed25519

Host nas
    HostName 10.217.236.18
    User <nas-user>
    IdentityFile ~/.ssh/id_ed25519

Host dell
    HostName 10.217.236.22
    User <user>
    IdentityFile ~/.ssh/id_ed25519
```

Lock down permissions on Linux/macOS:

```bash
chmod 600 ~/.ssh/config
```

### Example: Connect and check running containers

Now connecting to any machine takes two words:

```bash
ssh medion
```

Once connected, check what containers are running:

```bash
docker ps
```

Type `exit` (or press `Ctrl+D`) to disconnect.

### Example: Copy a file to or from a server

Use `scp` (Secure Copy) with the same `~/.ssh/config` shortcut:

```bash
# Copy a file from your computer to Medion
scp notes.txt medion:~/notes.txt

# Copy a log file from ThinkPad to your current folder
scp thinkpad:~/homelab_templates/shared/backup/logs/backup.log .
```

## Troubleshooting

| Error | Likely cause | Fix |
| :--- | :--- | :--- |
| `Operation timed out` / browser won't load | WireGuard VPN is off, or wrong IP | Turn WireGuard **On** and test `ping 10.217.236.1`. |
| `Permission denied (publickey)` | Public key not yet authorized on that host | Check `IdentityFile` in `~/.ssh/config` and confirm your `.pub` key is in `~/.ssh/authorized_keys` on the server. |
| SSH connects, then freezes when printing lots of text | WireGuard MTU is too high on fiber | Lower `MTU` in your WireGuard config (see [VPN lessons learned](./vpn.md#1-keep-mtu-low-on-fiber-internet)). |
| `Could not resolve hostname` | Device isn't using AdGuard DNS (`10.217.236.1`) | Reconnect WireGuard or use the machine's VPN IP directly. |

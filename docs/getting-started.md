# Getting Started

New to the homelab? Follow these steps in order. You do **not** need to read every guide—**Part 1** gets you using all apps in five minutes, and **Part 2** walks you through logging into servers when you want to tinker.

## The 30-second overview

Most apps (photos, movies, smart home, coding) run on machines at home and are hidden from the public internet behind a private **VPN**. Once your VPN is on, you sign in once with a **Passkey** and reach everything from one homepage: **`https://home.lr-projects.de`**.

---

## Part 1: Get access and use the apps

### Step 1: Connect to the VPN (WireGuard)

Private services only open when your phone or computer is connected to our WireGuard VPN.

1. Install the **WireGuard** app on your phone or computer.
2. Ask the homelab admin for your config file (or QR code) and import it.
3. Toggle the tunnel **On**.

- Full setup & fiber tips: [VPN (WireGuard)](./vpn.md#example-connect-a-phone-or-laptop)
- Pages hang while VPN is connected? Lower your MTU: [Fiber MTU fix](./vpn.md#1-keep-mtu-low-on-fiber-internet)

### Step 2: Set up your Passkey login (SSO)

We use **Pocket ID** so one fingerprint or Face ID unlocks every app—no passwords to remember.

1. Open the one-time invite link from the homelab admin on your phone or laptop.
2. Save a **Passkey** when prompted (iCloud Keychain, Google Password Manager, or Bitwarden will sync it across your devices).

- Walkthrough & how groups work: [SSO (Pocket ID)](./sso.md#example-1-sign-in-for-the-first-time-with-a-passkey)

### Step 3: Open the homepage and try an app

Open **`https://home.lr-projects.de`**. Every app is listed there with a live green/red status dot:

- **Photos:** `https://immich.medion.lr-projects.de`
- **Movies & TV:** `https://jellyfin.medion.lr-projects.de`
- **Smart Home:** `https://ha.thinkpad.lr-projects.de`
- **Dad's T3 Code:** `https://code-dad.dell.lr-projects.de`
- **Maxim's T3 Code:** `https://maxim-ai.dell.lr-projects.de`

> **Reading URLs:** Private URLs follow `<app>.<device>.lr-projects.de`. For example, `immich.medion.lr-projects.de` runs on **Medion**. See [Devices and architecture](./devices.md) to learn what each machine does.

---

## Part 2: Log into servers and make changes

You only need these steps if you want to check server health, restart apps, copy files, or change configurations.

### Step 4: Try browser admin first (no terminal needed)

Before touching a command line, you can manage Medion, Dell, Ionos, and the NAS right in your browser:

- **Medion / Dell / Ionos (Cockpit):** Open `https://admin.medion.lr-projects.de` (or `.dell` / `.ionos`), sign in with Pocket ID + your Linux login, and view CPU, logs, or an in-browser Terminal.
- **Synology NAS (DSM):** Open `https://nas.lr-projects.de` to browse files and check drive health.

- Details for every machine: [Browser access (Cockpit & DSM)](./connecting.md#option-1-connect-in-the-browser-easiest)

### Step 5: Set up SSH for terminal access

To log in from Linux, macOS Terminal, or Windows PowerShell:

1. **Create an SSH key** on your computer (one time):
   ```bash
   ssh-keygen -t ed25519 -C "my-laptop"
   ```
2. **Authorize your key:** Copy `~/.ssh/id_ed25519.pub` to the servers (`ssh-copy-id <user>@10.217.236.12`) or send the `.pub` file to the homelab admin.
3. **Add shortcuts** in `~/.ssh/config` using the ready-to-paste template in [SSH config shortcuts](./connecting.md#step-3-add-shortcuts-in-sshconfig).
4. **Test it:**
   ```bash
   ssh medion
   docker ps
   ```

- Full SSH & `scp` file copy guide: [Connecting to devices](./connecting.md#option-2-connect-with-ssh-terminal)

### Step 6: Make your first safe change (or restart a stuck app)

Every app's setup lives in this Git repo under `<device>/<app>/`.

- **Restart a stuck app** (example: Jellyfin on Medion):
  ```bash
  ssh medion
  cd ~/homelab_templates/medion/jellyfin
  docker compose restart
  ```
- **Deploy a Git change:** Edit and push the file in Git, then on the server run `git pull` and `docker compose up -d`.

Don't worry about breaking things—critical services are backed up nightly to the NAS.

- Step-by-step workflow: [Making changes (Git & deploy)](./making-changes.md)
- Where passwords live (`.env` files): [Secret management](./secrets.md)
- How to restore if something breaks: [Backup strategy](./backups.md#step-by-step-example-restore-a-folder-from-backup)

---

## What do you want to do next?

| If you want to... | Go here |
| :--- | :--- |
| Fix an app that won't load or feels slow | [Troubleshooting playbook](./updates-and-operations.md#quick-troubleshooting-playbook) & [Monitoring triage](./monitoring.md#example-diagnosing-a-slow-or-broken-app-3-step-triage) |
| Unblock a website blocked by the ad blocker | [Unblock a site in AdGuard Home](./dns.md#example-2-unblock-a-website-that-adguard-blocked) |
| Understand which laptop runs what | [Devices and architecture](./devices.md) |
| Unban someone blocked on Nextcloud | [Unban an IP in CrowdSec](./reverse-proxy-and-security.md#example-2-unban-someone-blocked-by-crowdsec) |
| Browse all documentation | [Documentation index](./README.md) |

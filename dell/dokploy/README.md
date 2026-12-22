# Dokploy for family apps

Dad and Maxim ask their T3 Code agent to put an app online, and it appears at a permanent address:

| Address | Who can open it (Pocket ID group) |
| :--- | :--- |
| `https://<app>.papa.dell.lr-projects.de` | `apps-papa` |
| `https://<app>.bruder.dell.lr-projects.de` | `apps-bruder` |
| `https://dokploy.dell.lr-projects.de` (dashboard) | `homelab-admin`, then a Dokploy login |

Like everything on `*.dell`, these addresses work only at home or over the VPN.

## How it fits together

```text
browser ─▶ Dell Traefik ─▶ Pocket ID group check ─┐
agent   ─▶ Dell Traefik ─▶ API key, few calls ────┴▶ 10.231.151.1 ─▶ VM 10.231.150.10 (Dokploy, its Traefik, apps)
```

- **Dokploy runs in a VM**, because a Dokploy user who can create services can take over the Docker host they run on.
- **Group checks happen in the Dell's Traefik** (`../traefik/dynamic/dokploy.yml`), outside the VM. Nothing deployed in
  Dokploy can switch them off. The group is checked on every request, so removing someone works at once.
- **API keys reach only the calls the deploy skill needs.** Compose stacks and deleting apps are blocked.
- **The VM reaches the internet but not the LAN, the VPN, or the Dell** (`host/dokploy-firewall`).

| File | Purpose |
| :--- | :--- |
| `setup-host.sh` | Installs the files in `host/`, creates the network and the VM |
| `host/` | Firewall rules, and systemd proxies from Traefik into the VM |
| `vm/` | libvirt network, first-boot config, Dokploy installation (pinned version) |

## Setup

### 1. Pocket ID

At <https://sso.lr-projects.de>:

1. Create the groups `apps-papa` and `apps-bruder` and add the right person to each. Add yourself to both if you want to
   see their apps.
2. Open the OIDC client of the **Dell's Traefik** (the one behind `admin.dell`) and add these callback URLs:
   ```text
   https://*.papa.dell.lr-projects.de/oidc/callback
   https://*.bruder.dell.lr-projects.de/oidc/callback
   https://dokploy.dell.lr-projects.de/oidc/callback
   ```
3. If that client is limited to certain groups, allow the two new groups as well.

### 2. The Dell

The VM uses 4 GB of memory, 4 CPU cores and up to 60 GB of disk. To change that, put for example `MEMORY_MB=6144` after
`sudo` in the last command.

```sh
sudo dnf install libvirt virt-install qemu-kvm qemu-img iptables-nft
cd ~/homelab_templates && git pull
(cd dell/traefik && docker compose up -d)     # adds the dokploy-edge network; Traefik restarts briefly
cd dell/dokploy && sudo ./setup-host.sh ~/.ssh/id_ed25519.pub
```

The key is only for your own SSH access to the VM. Dokploy installs itself in about 5 to 10 minutes. Wait for
`Dokploy is ready`:

```sh
ssh ubuntu@10.231.150.10 sudo tail -f /var/log/cloud-init-output.log
```

### 3. Dokploy

Open <https://dokploy.dell.lr-projects.de>. **The first account becomes the owner**, so create yours right away.

1. Create the projects `papa` and `bruder`.
2. **Settings → Users → Invite member**, once per person: role **Member**, **Initial password**. No mail is sent, so any
   address works as the login name.
3. Edit each member's **Permissions**:
   - **Capabilities**: Services → create, and API & CLI. Leave everything else off.
   - **Projects**: only their own project and its environment.
4. Create a key per member: sign out, sign in as that member, **Settings → Profile → Add API key**. Never use your own
   owner key for an agent.

### 4. Check the isolation

```sh
# On the Dell. Both must fail: only Traefik may use the proxies.
docker run --rm --network frontend curlimages/curl -m 5 http://10.231.151.1:3000
docker run --rm --network frontend curlimages/curl -m 5 http://10.231.150.10:3000
# From the VM: the first must succeed, the others must fail.
ssh ubuntu@10.231.150.10 'curl -m 5 -sSo /dev/null https://example.com && echo internet ok
  curl -m 5 -sSk https://10.217.236.1; curl -m 5 -sSk https://10.231.150.1:9090'
```

Then open `https://test.papa.dell.lr-projects.de` in a private window. An account outside `apps-papa` must be refused; a
member sees `404 page not found` until an app exists.

## The deploy skill

The skill `deploy-app` reads its connection from `/workspace/.deploy-app/config.json` inside the T3 container
(`chmod 600`, owned by UID 1000):

```json
{
  "url": "https://dokploy.dell.lr-projects.de",
  "api_key": "KEY_OF_THE_MEMBER",
  "apps_domain": "papa.dell.lr-projects.de"
}
```

To give it to someone, on the Dell. For Dad use `t3-code-dad` and `papa.dell.lr-projects.de`, for Maxim `t3-code-maxim`
and `bruder.dell.lr-projects.de`, each with that person's own key:

```sh
cd ~/homelab_templates/dell
box=t3-code-maxim
for agent in claude codex; do
  sudo mkdir -p $box/$agent-data/skills
  sudo cp -r t3-code/skills/deploy-app $box/$agent-data/skills/
  sudo chown -R 1000:1000 $box/$agent-data/skills
done
sudo install -d -m 700 -o 1000 -g 1000 $box/workspace/.deploy-app
sudo install -m 600 -o 1000 -g 1000 /dev/null $box/workspace/.deploy-app/config.json
sudo nano $box/workspace/.deploy-app/config.json
```

## Good to know

- **Backups:** none yet. Apps, their data and Dokploy's settings live in `/var/lib/libvirt/images/dokploy.qcow2`.
- **Apps are not isolated from each other.** All apps share one Docker network in the VM, so the code of one app can
  call another directly, without Pocket ID. Give an app with sensitive data its own login.
- **Shared origin:** Dokploy lets a member enter any address, so one could place an app under the other's domain. The
  group check still applies there. The skill only uses its own domain.
- **Deleting an app** is done in the dashboard. Its data volume stays until it is removed under Docker → Volumes.
- **Updating Dokploy:** use the update button in the dashboard. `vm/provision.sh` only sets the first version.

## Remove

```sh
sudo systemctl disable --now dokploy-web.socket dokploy-ui.socket dokploy-firewall.service
sudo dokploy-firewall down
sudo virsh destroy dokploy; sudo virsh undefine dokploy --remove-all-storage   # deletes all apps and their data
sudo virsh net-destroy dokploy; sudo virsh net-undefine dokploy
sudo rm /etc/systemd/system/dokploy-* /usr/local/sbin/dokploy-firewall
```

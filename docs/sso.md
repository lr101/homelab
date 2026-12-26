# SSO (Single Sign-On with Pocket ID)

Instead of memorizing a separate username and password for every homelab app, the homelab uses **Pocket ID** (`https://sso.lr-projects.de`, running in [`medion/pocket-id/`](../medion/pocket-id/)) for **Single Sign-On (SSO)**. Pocket ID signs you in with **passkeys** (Face ID, Touch ID, Windows Hello, or a hardware security key)—no reusable passwords to type or leak.

## How login works

When you open a protected service:

1. The app (or Traefik in front of it) redirects your browser to `https://sso.lr-projects.de`.
2. You approve the sign-in with your phone or laptop passkey.
3. Pocket ID confirms who you are (and which groups you belong to) via **OIDC** (OpenID Connect) and sends you back, logged in.

## Two ways apps use Pocket ID

| Integration type | How it works | Apps using it |
| :--- | :--- | :--- |
| **Native OIDC** | The app speaks OIDC directly and can map Pocket ID groups to app roles (such as admin vs. user). | Nextcloud, Immich, Grafana, Home Assistant (`home_assistant_admin` / `home_assistant_users`), RustFS |
| **Traefik OIDC middleware** | The `traefik-oidc-auth` plugin sits in front of apps that have no built-in OIDC and blocks unauthenticated requests before they even reach the app. | AdGuard Home, Uptime Kuma, Traefik dashboards, CrowdSec Manager, Cockpit admin panels, **T3 Code** (own, Dad's and Maxim's) |

## Group-based access control (Example: Dad's T3 Code)

Not every logged-in Pocket ID user should access every app. Pocket ID groups let us lock down specific services cleanly.

For example, look at [`dell/traefik/dynamic/oidc-middleware.yml`](../dell/traefik/dynamic/oidc-middleware.yml) for `https://code-dad.dell.lr-projects.de`:

1. Traefik checks the `oidc-auth-t3-dad` middleware, which requires the user to belong to the Pocket ID group **`t3-code-papa`**.
2. It uses its own session cookie (`TraefikOidcAuthT3Dad`) lasting **180 days**, so Dad doesn't have to sign in every morning.
3. Once verified, Traefik automatically injects the T3 session token (`t3-token-dad`), so Dad goes straight into his coding workspace without manual device pairing.

## Example 1: Sign in for the first time with a passkey

1. Ask the homelab admin for a one-time Pocket ID sign-up link.
2. Open the link on the phone or computer you use most.
3. Follow the prompt to create a **Passkey** (for example, using iCloud Keychain, Google Password Manager, or Bitwarden so it syncs across your devices).
4. Open a protected service like `https://immich.medion.lr-projects.de` or `https://code-dad.dell.lr-projects.de`, click **Sign in with Pocket ID**, and approve with your fingerprint or Face ID.

## Example 2: Protect a new Docker service with SSO

To put Pocket ID in front of a new private container on Medion, ThinkPad, or Dell:

1. In Pocket ID (`https://sso.lr-projects.de`), make sure the device's Traefik OIDC client allows the new callback URL:
   `https://<new-app>.<device>.lr-projects.de/oidc/callback`
2. Add one Traefik label to the service in its `docker-compose.yml`:
   ```yaml
   labels:
     - traefik.http.routers.myapp.middlewares=oidc-auth@file
   ```
3. Apply the change:
   ```bash
   docker compose up -d
   ```

The next time anyone visits `https://<new-app>.<device>.lr-projects.de`, Traefik requires a valid Pocket ID login first.

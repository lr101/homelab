---
title: Homelab networking
description: Follow a file request from the internet to Medion.
featured: true
weight: 1
---
When I open Nextcloud away from home, my phone needs to reach a laptop in a basement. The laptop has no public address of its own. Here’s the path a request takes.

## From the phone to IONOS

Public DNS points the Nextcloud hostname at my IONOS VPS. Traefik listens for HTTPS traffic there and uses the hostname to select the route for Nextcloud. The Nextcloud route uses OpenID Connect for sign-in. Several services can share the same public IP address.

## Across WireGuard

The VPS and the machines at home are peers on a private WireGuard network. Traefik can reach Medion across that tunnel. The laptop’s own proxy routes the request to Nextcloud on its Docker network. Nextcloud can talk to its database without exposing the database to the internet.

## From inside the VPN

A device already connected to WireGuard can reach private addresses directly. For a service that only needs private access, I can leave out the public route on IONOS entirely.

If a service works over the VPN but fails through its public name, I check public DNS and the route on IONOS first. If both paths fail, I check the destination host and the container.

[Explore the other machines](../../projects/2-homelab/) or [read the proxy configuration](https://github.com/lr101/homelab/tree/main/ionos/traefik).

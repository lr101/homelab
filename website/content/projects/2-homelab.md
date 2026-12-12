---
title: Homelab
description: Two laptops, a public VPS and a private network.
weight: 1
---
The machines that store my photos and run my home automation sit in my parents’ basement. A small IONOS server gives them a single public address. This site lives on GitHub Pages, so I can still read these notes when the lab is offline.

![IONOS connects to two laptops and Synology storage over WireGuard](../../lab.svg)

## What runs where

* **ThinkPad** runs Home Assistant, my temperature service and the backend for Stick-It. PostGIS handles geographic queries, while RustFS provides object storage.
* **Medion** holds my photo library in Immich, serves media through Jellyfin and runs Nextcloud. It also runs the job search workers and the monitoring stack.
* **Dell** hosts T3 Code and the development previews I use while working on projects.
* **IONOS** runs the public Traefik proxy, WireGuard and CrowdSec. AdGuard Home runs here and on Medion.
* **Synology** provides storage and a destination for backups.

[Follow a request through the network](../../posts/1-homelab-networking/)

## From a Compose file to a running service

I keep a directory for each host. Inside it, each application has its own Docker Compose stack. For example, the [Immich stack](https://github.com/lr101/homelab/tree/main/medion/immich-app) groups the photo server with its database, Redis and machine learning service. Shared jobs such as backups live in a separate directory so the laptops can use the same code.

When a Compose file changes, GitHub Actions rebuilds the [service inventory](https://github.com/lr101/homelab#applications). Its columns show which services have backups, automatic updates and single sign-on. It describes the configuration, so I use Uptime Kuma to check whether a service actually responds.

## When something breaks

I check Grafana for changes in host metrics around the time of a failed check. Telegraf collects measurements from the machines. Prometheus also scrapes exporters, including the one for AdGuard Home.

Recreating a container from Git only restores its configuration. For persistent data, each host has an Autorestic plan that selects what to save and where to send it. The [backup configuration](https://github.com/lr101/homelab/tree/main/shared/backup) includes hooks and instructions for connecting to Synology over SFTP.

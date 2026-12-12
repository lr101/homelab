---
title: Stick-It
description: A shared map of stickers and street art, built with Flutter.
featured: true
weight: 2
---
My friends and I used Stick-It to photograph stickers, pin them to a map and follow groups. The collection grew to more than 4,000 images across 70 groups.

## Posting without a signal

A photo is easiest to take when you’re standing next to the sticker. The Flutter app saves the post locally so you can keep walking. On the next launch it can sync with the server. Riverpod keeps the feed and map in sync with the local repository.

## Behind the map

The Kotlin backend uses Spring Boot and PostgreSQL with PostGIS to work out which administrative area contains a pin. The app and server share an OpenAPI definition that generates their client code.

I also tried classifying stickers from photos. Groups with one distinctive design were easy to recognise. Stickers in a group collecting an entire category of street art could have almost nothing in common visually, so the classifier stayed an experiment.

[Flutter app](https://github.com/lr101/stick-it) · [Server](https://github.com/lr101/MonaServer) · [API](https://github.com/lr101/MonaServerApi) · [Classifier](https://github.com/lr101/stick-it-ai)

---
title: Temppi
description: Temperature readings from my first Raspberry Pi project.
featured: true
weight: 4
---
My dad called my first Raspberry Pi “Temppi”, short for Temperature Raspberry Pi. I was about twelve. The name stuck.

The server answers two different questions. What kind of sensor is this, and what did it measure over the last week? PostgreSQL stores the sensor names, types and categories. InfluxDB stores the stream of readings over time.

A small HTML, CSS and JavaScript frontend displays those readings. The server now runs on the ThinkPad alongside Home Assistant.

[Explore TempServer on GitHub](https://github.com/lr101/TempServer)

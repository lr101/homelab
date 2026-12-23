# Runs one person's apps. Used by ../t3-code, ../t3-code-dad and ../t3-code-maxim; see README.md.
FROM caddy:2 AS caddy

# Same Node, Python and PostgreSQL client versions as ../t3-code, so apps behave as they did during development.
FROM node:26-trixie-slim
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        build-essential ca-certificates git postgresql-client-17 python3 python3-venv tini && \
    rm -rf /var/lib/apt/lists/*
COPY --from=caddy /usr/bin/caddy /usr/local/bin/caddy
COPY --from=ghcr.io/astral-sh/uv:0.12 /uv /usr/local/bin/uv
COPY server.mjs approval-page.mjs confine.py relay.mjs /opt/family-apps/

EXPOSE 8080 9000
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s \
    CMD ["node", "-e", "fetch('http://127.0.0.1:9000/health').then(r => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
ENTRYPOINT ["tini", "--"]
CMD ["node", "/opt/family-apps/server.mjs"]

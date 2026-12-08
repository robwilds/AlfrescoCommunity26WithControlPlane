# Control Plane runtime image.
#
# This image is a *runtime only*: it provides the Python interpreter, the
# `requests` library, the Docker CLI, and the Docker Compose plugin. The
# control-plane source code is NOT baked in — it is bind-mounted at runtime
# from the host project directory (see docker-compose.control-plane.yaml).
#
# That keeps a single source of truth for the code: whatever you edit on the
# host is exactly what runs, and there is no stale copy inside the image.
FROM python:3.12-slim

# --- Docker CLI + Compose plugin (from Docker's official apt repo) ----------
# The server shells out to `docker` and `docker compose`, so both must be
# present. We install the CLI and the compose v2 plugin only (no daemon).
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl gnupg; \
    install -m 0755 -d /etc/apt/keyrings; \
    curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc; \
    chmod a+r /etc/apt/keyrings/docker.asc; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
        > /etc/apt/sources.list.d/docker.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends docker-ce-cli docker-buildx-plugin docker-compose-plugin; \
    rm -rf /var/lib/apt/lists/*

# --- Python dependencies ---------------------------------------------------
# Only `requests` is required at import time (see AGENTS.md: no manifest).
RUN pip install --no-cache-dir requests

# Run as the unprivileged default user of the slim image (root). The server
# only needs the Docker socket, which is group-accessible via the mount.
CMD ["python3", "mgr/server.py"]

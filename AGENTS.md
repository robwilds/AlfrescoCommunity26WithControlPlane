# Alfresco Community 26.x — Agent Context

## Quick start

```bash
./start.sh                                # Ask bare/docker, then launch the control plane (http://localhost:9700; macOS opens browser)
./start.sh --bare                       # Launch the control-plane server directly on the host
./start.sh --docker                     # Launch the control-plane server in a container
python3 mgr/server.py                     # Control plane only (no auto-open, no prompt)
docker compose up -d                      # Start all 12 default (non-profile-gated) services
docker compose --profile donotstart up -d # Also start the 6 profile-gated services (see below)
```

There is **no test suite, lint, CI, or build step**. Verification is: launch the server and exercise endpoints / the UI. No `requirements.txt` — see Dependencies.

## Control plane launch modes

`start.sh` launches the control-plane server itself either **bare** (default) or **dockerized**. Both modes talk to the same Docker daemon and manage the same stack; the difference is only where the control-plane server runs.

- **Bare**: `python3 mgr/server.py` runs directly on the host; the script blocks on it, so Ctrl+C and the lifecycle stay tied to the terminal.
- **Dockerized** (`./start.sh --docker`): `docker compose -f docker-compose.control-plane.yaml up -d --build` builds `mgr/Dockerfile` and runs the server in a container. The container is managed by the Docker daemon, so it keeps running after the script exits.

With no mode flag and a terminal on stdin, the script prompts interactively (`1` = bare, `2` = docker; empty input = bare). Explicit flags `--bare`/`-b` and `--docker`/`-d` skip the prompt; non-interactive runs (piped stdin) default to bare.

The dockerized mode is deliberately kept separate from the managed `docker-compose.yaml` so the manager and the managed stack never share a lifecycle (the UI could otherwise stop/restart the very container serving the UI).

- **Path strategy**: the project is bind-mounted into the container at the **same absolute path** it has on the host (`${PROJECT_DIR}`, exported by `start.sh` before the compose file is read). That is what lets the in-container `docker compose` CLI resolve the managed stack's relative bind paths (`./data/...`, `./installs/...`) to paths the daemon recognises.
- **Image**: runtime-only (`python:3.12-slim` + Docker CLI/compose plugin + `requests`); the control-plane source is **not** baked in — it is bind-mounted at runtime, so edits on the host are exactly what runs.
- **Docker access**: `/var/run/docker.sock` is mounted; the server controls sibling containers via `docker exec`/`docker compose`, not through published ports. Only port `9700` is published.
- **Docker login state**: a named volume `control-plane-docker-config` persists the quay.io `docker login` config inside the container, isolated from the host's own `~/.docker`.

## Architecture

- **Python backend** (`mgr/server.py`, 1343 lines): `http.server` stdlib + third-party `requests`; all Docker via `subprocess.run`. No framework, no build.
- **JS frontend** (`mgr/static/index.html`, 2958 lines): vanilla JS, zero deps, dark/light CSS variables. Renders via `innerHTML`.
- **Compose files**: `docker-compose.yaml` (18 services, the managed stack) + `commons/base.yaml` (traefik routing labels) + `docker-compose.control-plane.yaml` (runs the control-plane server itself as a container; see launch modes above) + `mgr/Dockerfile` (runtime-only image for it). No compiled assets.
- **MCP server**: `wildsalfmcp` container exposes SSE at `http://localhost:8000/sse` (`.vscode/mcp.json`). `.openmcp/connection.json` is a separate machine-local streamable-HTTP client (`http://localhost:8000/mcp`).
- **Install directories map to containers**: `installs/content/` → alfresco (`amps/`, `webapps/alfresco`); `installs/share/` → share (`amps_share/`, `webapps/share`). The `old/`, `installs/old/`, `installs/aux/` dirs hold legacy/unreferenced test scripts — not maintained, not scanned by the server.

## Dependencies (`mgr/requirements.txt`)

- `requests` — required at import time by `mgr/server.py`. Pinned in `mgr/requirements.txt`, which `start.sh` (bare mode) installs via `pip3`/`pip` before launching the server.
- `pyyaml` — **not** in requirements.txt and **not installed** in the default `python3`. Only needed by the legacy `mgr/update_compose.py` / `GET /api/update-compose` path (`_compare_base_yaml()` degrades to a no-op without it). The **Update Versions** button / Compose Config tab in the UI does **not** need it (`syncComposeVersions()`/`syncComposeFile()` → pure frontend diff → `POST /api/compose`). Confirm with `python3 -c "import yaml"`; `python3 -m pip install pyyaml` if needed.
- No other third-party packages. Frontend is dependency-free.

## Docker service model

`docker-compose.yaml` defines 18 services; default `docker compose up -d` starts 12 non-profile-gated ones. Six services carry `profiles: [donotstart]` (omitted by default: `content-app`, `control-center`, `open-webui`, `wildsalfmcp`, `email`, `webmail`).

- Services are discovered dynamically (`docker compose ps --format json` + `docker inspect`, project-name agnostic). Container name globals: `ALFRESCO_CONTAINER`, `SHARE_CONTAINER` in `mgr/server.py`.
- `docker compose config --services` lists the 12 default ones; `docker compose --profile donotstart config --services` lists all 18.
- `do_start()` runs `docker compose up -d --pull missing` as a batch (no per-service args when starting all), then inspects post-start state for per-service results.

## Gotchas

- **AMP install needs `--user root`**: MMT install target `webapps/WEB-INF` is root-owned; the container runs as non-root. `docker exec --user root` is mandatory (see `do_install_amp()`).
- **MMT jar path is dynamic**: resolved at runtime by globbing `/usr/local/tomcat/alfresco-mmt/*.jar` inside the container — image upgrades are picked up automatically; `DEFAULT_MMT_JAR` is only a fallback.
- **AMP lifecycle**: copy to container → MMT install → rename `.amp` → `.applied`. Uninstall runs MMT uninstall, then removes the `.applied` marker (or reverts it to `.amp` if no local source exists), so the AMP shows **Available** again for reinstall.
- **JAR tracking**: only JARs installed via the UI are removable. Persisted to `mgr/data/installed_jars.json` (`alfresco`/`share` arrays). `backfill_tracked_jars()` auto-detects already-deployed JARs on startup.
- **Start error reporting**: don't assume the batch failed because one service reported an error — check the per-service results (`do_start()` inspects post-start state).
- **Background pull**: `docker compose pull` streams line-by-line via a background thread; state tracked in `_pull_state` protected by `_pull_lock`. Frontend polls `GET /api/pull-status` every 600 ms.
- **Compose paths**: `COMPOSE_PATHS` in `server.py` whitelists `docker-compose.yaml` and `commons/base.yaml` for `POST /api/compose`.
- **Delete path validation**: `path.resolve().relative_to(installs_dir.resolve())` prevents directory traversal.

## Version sync & rollback

- **Gotcha**: despite the repo name, `docker-compose.yaml` pins the **Governance** images (`alfresco-governance-repository-community:26.2.0`, `alfresco-governance-share-community:26.2.0`), while the upstream sync templates (`community-compose.yaml`) carry plain **Community** images. Running the version sync for `alfresco`/`share` will therefore always propose a governance → community replacement — don't apply those rows blindly.
- Frontend (`syncComposeVersions()` in `index.html`, header button and Compose Config tab) fetches the upstream `community-compose.yaml` / `commons/base.yaml` templates directly in the browser, diffs `image:` lines of name-matched services (after stripping `docker.io/` prefix), and writes only the applied rows via `POST /api/compose` (per-service `{service, before, after}` changes).
- Every write snapshots into `mgr/data/compose_rollback.json` (last 20 entries, with full `prevContent`). `GET /api/rollback` lists history; `POST /api/rollback` restores one service or the whole snapshot — image-line lookup is done against the **current** file, so it stays correct after hand-edits.
- `mgr/update_compose.py` + `GET /api/update-compose` is the legacy/unwired path (the UI does not call it). It rewrites local `docker-compose.yaml` from the remote template while preserving local-only custom services, writes `docker-compose.yaml.bak` first, and requires `pyyaml` + `requests`.

## Key implementation details

- **Refresh**: auto-refresh every 5 s, accelerating to 1 s during pending start/stop/restart via `startFastRefreshUntil()`.
- **Health probes**: Alfresco → `curl ... http://localhost:8080/alfresco/api/-default-/public/alfresco/versions/1/probes/-ready-`; Share → `curl ... http://localhost:8080/share`.
- **Quay.io login**: `docker login quay.io --password-stdin`. Images checked via `docker compose config --images` filtered to `quay.io/`.
- **Properties editor**: reads/writes `data/services/content/alfresco-global.properties` (bind-mounted into the container). `data/services/` also holds bind-mounted config for other services: `openwebui/webui.db`, `bitnamildap/init.ldif`, `email/` — editing those files affects profile-gated services.
- **File upload**: base64 in JSON body (no multipart parser — `http.server` limitation).
- **CORS**: all responses include `Access-Control-Allow-Origin: *`.
- **Services ordering**: `alfresco` (0) then `share` (1) first, then alphabetical.

## Reference files

| File | Contents |
|------|----------|
| `CLAUDE.md` | Full API endpoint table (still the canonical reference), frontend state model, service listing — **stale**: says 1080/2394 lines, "Community 26.1", and lists only 2 `donotstart` services (there are 6); prefer this file's numbers |
| `README.md` | UI walkthrough, feature docs, tech notes (says 12 demo scenes; `DEMO_SCRIPT.md` actually has 14) |
| `DEMO_SCRIPT.md` | 14-scene video demo walkthrough |
| `MEMORY.md` | Development history and decisions (session memory — not authoritative) |

Read `CLAUDE.md` for the API endpoint table; it is the canonical endpoint reference.

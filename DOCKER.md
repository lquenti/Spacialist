# Running Spacialist with Docker

Multi-instance Spacialist behind one Traefik proxy, with one shared PostgreSQL
container and one database per instance. Each instance runs its own app and
Reverb containers. The application source is unmodified.

```text
https://HOST/project1/    -> app + reverb for project1
https://HOST/project2/    -> app + reverb for project2
```

## Layout

```text
https://HOST/project1/ -> Traefik -> strip /project1 -> app-project1:80
wss://HOST/app/<key1>  -> Traefik -> app-project1:80 -> reverb-project1:8080
https://HOST/project2/ -> Traefik -> strip /project2 -> app-project2:80
wss://HOST/app/<key2>  -> Traefik -> app-project2:80 -> reverb-project2:8080
                                  |
                                  +-> shared spacialist-db:5432
                                      (one database per instance)
```

- `traefik` and `db` start once from `docker-compose.infra.yml`.
- Each instance is its own Compose project from `docker-compose.yml`.
- Reverb is never published. Apache proxies `/app/` to `reverb-<instance>:8080`.
- `docker/traefik/dynamic.yml` is the complete, static route table.

Versions: PHP 8.3 (Debian 12), Node 22 for the frontend build, PostgreSQL 16 /
PostGIS 3.5, Traefik v3.5. These match the project’s CI. `INSTALL.md` is
outdated; the Docker files and CI are the source of truth here.

## First start

```bash
cd Spacialist

# 1. Generate the shared self-signed certificate.
./docker/tls/generate.sh 203.0.113.10

# 2. Copy and edit both environment files.
cp .env.infra.example .env.infra
cp .env.instance.example .env.project1
# edit .env.infra: database credentials and INSTANCE_DATABASES
# edit .env.project1: PUBLIC_HOST and the Reverb key pair

# 3. Start Traefik + the shared PostgreSQL.
docker compose --env-file .env.infra -f docker-compose.infra.yml up -d

# 4. Build and start the first instance.
docker compose --env-file .env.project1 up -d --build
```

Open **https://203.0.113.10/project1/** and log in with
`admin@localhost` / `admin`.

The first build compiles the frontend, installs PHP dependencies, migrates the
database and seeds the admin account. Later starts are fast. Keep `INSTANCE`
stable: it is the URL path, image tag, and Compose project name.

## Adding an instance

Each instance needs a unique `INSTANCE` and Reverb key pair. The database name
defaults to `INSTANCE`. `REVERB_APP_ID` and `STORAGE_VOLUME` are also derived,
so the env file only needs the values below.

```bash
cp .env.instance.example .env.project2
# edit:
#   INSTANCE=project2
#   PUBLIC_HOST=203.0.113.10
#   REVERB_APP_KEY=$(openssl rand -hex 16)
#   REVERB_APP_SECRET=$(openssl rand -hex 16)

# Add project2 to INSTANCE_DATABASES in .env.infra, then create the database.
docker compose --env-file .env.infra -f docker-compose.infra.yml run --rm db-init

# Copy the project1 router/service/middleware block in
# docker/traefik/dynamic.yml, rename it to project2, and put project2's
# REVERB_APP_KEY in the router rule.

# Build with the new path prefix and WebSocket key.
docker compose --env-file .env.project2 up -d --build
```

Open **https://203.0.113.10/project2/**. The image is tagged per instance
(`spacialist:project2`) because `VITE_APP_PATH` and the Reverb key are compiled
into the frontend bundle. Docker’s build cache is shared.

Traefik reads `docker/traefik/dynamic.yml` and watches it for changes. There is
no Docker socket mount and no route-generation step.

## Path prefixes

The application already supports subfolder deployments upstream; no source
patch is involved:

| Setting | Value | Purpose |
| --- | --- | --- |
| `APP_URL` | `https://HOST/project1` | Root URL used by `route()` and `asset()` |
| `APP_FORCE_URL` | `true` | Forces that root behind Traefik |
| `APP_PATH` | `/project1` | Session and `XSRF-TOKEN` cookie path |
| `VITE_APP_PATH` | `/project1` | Vite asset base (`/project1/build/...`) |
| `VITE_REVERB_AUTH_ENDPOINT` | `/project1/broadcasting/auth` | Private-channel auth URL |

Traefik strips `/project1` before forwarding, so Laravel sees `/`, `/api/v1`,
`/broadcasting/auth`, and `/open` exactly as usual. `APP_PATH` keeps cookies
scoped per instance; without it, instances on the same host would share them.

## TLS and ports

Apache listens on **80 inside** the app container. Only Traefik publishes host
ports:

```text
80  -> redirect to HTTPS
443 -> Traefik (self-signed certificate)
```

`docker/tls/generate.sh` writes `fullchain.pem` and `privkey.pem`; the SAN
includes the supplied host, `localhost` and `127.0.0.1`. Browsers warn because
it is self-signed. Accept the exception or import `fullchain.pem` into the trust
store. Regenerate and restart Traefik after changing the host:

```bash
FORCE=true ./docker/tls/generate.sh 203.0.113.10
docker compose --env-file .env.infra -f docker-compose.infra.yml restart traefik
```

Open TCP `443` (and `80` if you want the redirect) in the host/cloud firewall.
The old `8090` port is no longer published. To use a CA-issued certificate,
replace the two PEM files and restart Traefik.

## WebSockets (Reverb)

The stock frontend always connects to `wss://HOST/app/<key>` with no path
prefix. The router for each instance matches its path prefix, its exact path,
and its Reverb key:

```text
browser  wss://HOST/app/<key1> -> app-project1:80 -> reverb-project1:8080
```

`REVERB_APP_KEY` is compiled into the JS bundle and is therefore **public**;
keep `REVERB_APP_SECRET` server-side. If you change a key, also update that
instance’s router rule in `docker/traefik/dynamic.yml` and rebuild the image.
The app broadcasts through Laravel’s default `reverb` connection, so no
application source or config patch is needed.

```bash
docker compose --env-file .env.project1 logs -f reverb
```

## Shared database

One PostgreSQL container serves all instances, with one database per instance.
`db-init` creates missing databases idempotently; existing databases are never
modified. `POSTGRES_USER` is a superuser because the initial migration needs it
for `CREATE EXTENSION postgis`.

```env
# .env.infra
DB_USERNAME=spacialist
DB_PASSWORD=spacialist
INSTANCE_DATABASES=spacialist,project2
```

All instances share these credentials. Isolation is logical (separate
databases), not credential-level. Use strong credentials and restrict network
access for anything beyond a local demo.

### Migrating the previous single-instance stack

- `SPACIALIST_DB_VOLUME=spacialist_spacialist-db` mounts the existing database
  volume, and `project1` keeps `DB_DATABASE=spacialist`.
- Set `STORAGE_VOLUME=spacialist_spacialist-storage` in `.env.project1` to keep
  the existing uploads and generated `APP_KEY`.

Stop the old stack before starting the new one; `down` keeps volumes:

```bash
docker compose down
```

For a clean deployment, set a new `SPACIALIST_DB_VOLUME` in `.env.infra` and a
new `STORAGE_VOLUME` in the instance env file instead.

## Seeding

The seeders insert fixed IDs and are **not** idempotent, so they run only when
the `roles` table is empty. Control this per instance with `SPACIALIST_SEED`:

```yaml
SPACIALIST_SEED: "true"   # default admin account only (default)
SPACIALIST_SEED: "demo"   # demo dataset instead (fresh database only)
SPACIALIST_SEED: "false"  # no seeding
```

To switch to demo data after the database already exists, drop and recreate
that instance’s database (or start from a fresh database volume), then start
the instance with `SPACIALIST_SEED=demo`.

> `docker compose --env-file .env.project1 down -v` deletes **that instance’s**
> storage volume, including uploads and its generated `APP_KEY`.
> `docker compose --env-file .env.infra -f docker-compose.infra.yml down -v`
> deletes the **shared database**. Use `down` without `-v` to stop safely.

## Runtime environment

- `APP_ENV` (`production` by default) and `APP_DEBUG` (`false`) control Laravel
  behaviour. Set `APP_DEBUG=true` in the instance env file for stack traces.
  Use `APP_ENV=local` in the env file only for development; in production,
  destructive Artisan commands require `--force`.
- `APP_KEY` is generated on first boot and stored in the instance’s storage
  volume at `storage/app/.app_key`, so sessions survive restarts. Set `APP_KEY`
  explicitly to use your own.
- `APP_URL` must match the browser-facing HTTPS URL, including the path prefix.
- `SESSION_SECURE_COOKIE=true` keeps session/CSRF cookies HTTPS-only.
- `SANCTUM_STATEFUL_DOMAINS` defaults to `PUBLIC_HOST,localhost,127.0.0.1`.
  Override it if you open the app from another host. Do not include the path;
  include `:port` only if HTTPS is not on 443.

Apache serves the files and proxies the WebSocket; Traefik terminates TLS.

## Data and rebuilds

Named resources:

- `spacialist_spacialist-db` – shared PostgreSQL data
- `spacialist-<instance>-storage` – uploads and the generated `APP_KEY`
- `spacialist-proxy`, `spacialist-dbnet` – shared Docker networks
- `spacialist-traefik` – shared Traefik container
- `spacialist-<instance>` – per-instance app/reverb containers

```bash
docker compose --env-file .env.project1 logs -f app
docker compose --env-file .env.project1 logs -f reverb
docker compose --env-file .env.project1 up -d --build   # rebuild and restart
docker compose --env-file .env.project1 down            # stop (keeps volumes)

docker compose --env-file .env.infra -f docker-compose.infra.yml logs -f traefik
docker compose --env-file .env.infra -f docker-compose.infra.yml ps
```

Source changes are **not** live-reloaded. Rebuild with the command above. The
frontend is compiled at image build time. If you change `INSTANCE`,
`PUBLIC_HOST` or a Reverb key, rebuild too, because those values are baked into
the bundle.

Start instances before stopping the infrastructure: `docker compose --env-file
.env.infra -f docker-compose.infra.yml down` removes the shared networks.

## Security note: `laravel-lang/lang`

Composer 2.10+ blocks `laravel-lang/lang` because of a real supply-chain attack
in May 2026. This image is not affected: `composer.lock` pins the old commit
`5a6a3e7` (2023-07-25), and the build uses `composer install`, not
`composer update`. The installed tree was verified byte-identical to the clean
tag `12.24.2`, with none of the attack’s known files or indicators. The
Dockerfile ignores only this package via `policy.malware.ignore` and asserts the
pinned commit at build time (`docker/verify-lang-package.php`), so a future lock
update fails the build instead of silently pulling a compromised tag.

## Scope

Not included: a queue worker (the app uses the `sync` driver), Redis/Memcached
(file cache and sessions are sufficient), GeoServer, a CA-issued certificate,
and the Traefik dashboard.

This is an Apache + `mod_php` app container plus a Reverb container per
instance, for local/private use. TLS is included, but only with a self-signed
certificate. For a real deployment, replace it with a CA-issued certificate,
keep `APP_DEBUG=false`, use unique Reverb secrets and a strong database
password, configure backups and log rotation, and consider nginx + php-fpm or a
dedicated runtime.

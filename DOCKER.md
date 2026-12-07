# Running Spacialist with Docker

A self-contained local demo: an application container (PHP + Apache), a
Laravel Reverb container (WebSockets), and a PostGIS database. Everything is
built from source by Compose, and the application source is unmodified.

```bash
cd Spacialist
docker compose up --build
```

Then open **http://localhost:8090** and log in with:

- **Email**: `admin@localhost`
- **Password**: `admin`

The first start builds the frontend bundle, installs the PHP dependencies,
initialises the database, runs the migrations and seeds the admin account.
This takes a few minutes; later starts are fast.

## Versions

Chosen to match the project's CI (`.github/workflows/phpunit.yml`):

| Component | Version | Why |
| --- | --- | --- |
| PHP | 8.3 (Debian 12 "bookworm") | CI tests 8.2 and 8.3; `composer.json` requires `>= 8.2` |
| Node (build only) | 22 | Lockfile supports it; not needed at runtime |
| PostgreSQL / PostGIS | 16 / 3.5 (`postgis/postgis:16-3.5`) | One of the pairs CI tests (`16-3.5-alpine` / `17-3.5-alpine`), Debian variant |

`INSTALL.md` is outdated (it still mentions PHP 7.1.3 and Debian 9.5); the code
and CI are the source of truth here.

## Ports

Apache listens on port **80 inside** the container. Only the host port is
configurable:

```bash
APP_PORT=9000 docker compose up --build
```

The entrypoint derives `APP_URL=http://localhost:${APP_PORT}` from it, which is
required for Sanctum's origin check (login/CSRF). If you serve the app under a
different hostname, set `APP_URL` explicitly.

For a public/VPS install also set `PUBLIC_HOST` to the browser-facing
hostname/IP. It is compiled into the frontend bundle for the WebSocket URL:

```bash
PUBLIC_HOST=203.0.113.10 APP_URL=http://203.0.113.10:8090 docker compose up --build
```

Changing `PUBLIC_HOST`, `APP_PORT`, `APP_NAME` or `VITE_REVERB_SCHEME` requires
`--build`.

## Websockets (Reverb)

Reverb runs as a separate container from the same image. Apache proxies
`/app/` to it, so only the app port is published:

```text
browser  ws://<PUBLIC_HOST>:<APP_PORT>/app/<key>
   -> Apache in app container
   -> reverb:8080 (Docker network only)
```

Relevant settings (defaults are for the local demo; override in `.env`):

```env
PUBLIC_HOST=localhost
REVERB_APP_ID=spacialist
REVERB_APP_KEY=spacialist-key
REVERB_APP_SECRET=spacialist-secret
```

`REVERB_APP_KEY` is compiled into the JS bundle and is therefore **public**;
keep `REVERB_APP_SECRET` server-side. Change both for anything beyond a demo.

The app broadcasts through Laravel's default `reverb` connection, which Laravel
11 merges into the app config, so **no application source or config patch is
needed**. Logs:

```bash
docker compose logs -f reverb
```

## Seeding

The seeders insert fixed IDs and are **not** idempotent, so they run only when
the `roles` table is empty. Control this with `SPACIALIST_SEED`:

```yaml
SPACIALIST_SEED: "true"   # default admin account only (default)
SPACIALIST_SEED: "demo"   # demo dataset instead (fresh database volume only)
SPACIALIST_SEED: "false"  # no seeding
```

To disable seeding, either set the variable or comment out the clearly marked
`if` block in `docker/entrypoint.sh`.

To switch to demo data after the database already exists, wipe it first:

```bash
docker compose down -v
SPACIALIST_SEED=demo docker compose up --build
```

> `docker compose down -v` deletes **all** containers' volumes, including
> uploads. Use `docker compose down` if you only want to stop the stack.

## APP_ENV, APP_KEY and friends

These are **Laravel** environment variables (read via `config/app.php`), not
Apache settings:

- `APP_ENV` (`local` by default for this demo) and `APP_DEBUG` (`false`) control
  Laravel behaviour. Set `APP_DEBUG=true` in `.env` (or your `--env-file`) for
  stack traces. TODO: switch to `APP_ENV=production` and keep `APP_DEBUG=false`
  for a real deployment.
- `APP_KEY` is generated on first boot and stored in the storage volume at
  `storage/app/.app_key`, so sessions survive restarts. Set `APP_KEY`
  explicitly to use your own.
- `APP_URL` must match the published port (see above).

Apache only serves the files; its own configuration lives in the image.

## Data and rebuilds

Named volumes:

- `spacialist-db` – PostgreSQL data
- `spacialist-storage` – uploaded files and the generated `APP_KEY`

```bash
docker compose logs -f app     # follow the app logs
docker compose logs -f reverb  # follow the WebSocket server logs
docker compose up --build      # rebuild after code changes
docker compose down            # stop (keeps data)
docker compose down -v         # stop and delete the database + uploads
```

Source changes are **not** live-reloaded: rebuild with `--build`. The frontend
is compiled at image build time. If you change `APP_NAME`, rebuild too, because
the value is baked into the bundle (it must match the server-side CSRF cookie
name).

Optional persistent overrides (port, public host, Reverb keys, DB, seeding):

```bash
cp .env.docker.example .env.docker
docker compose --env-file .env.docker up --build
```

## Dependency security note: `laravel-lang/lang`

Composer 2.10+ blocks `laravel-lang/lang` because of a **real** supply-chain
attack (May 2026): 233 version tags across `laravel-lang/lang`, `attributes` and
`http-statuses` were repointed at malicious fork commits containing a credential
stealer (`src/helpers.php`, C2 `flipboxstudio.info`). This is not a false
positive.

The app is not affected in this image because `composer.lock` pins the old commit
`5a6a3e7` (2023-07-25), and the build uses `composer install` (lock), not
`composer update`. This was verified explicitly:

- the installed tree is **byte-identical** to the official tag `12.24.2`
  (490/490 file hashes match the GitHub tarball);
- it contains **no** `src/helpers.php`, no `autoload.files` entry, and none of
  the known IoCs (`flipboxstudio.info`, `.laravel_locale`);
- commit `5a6a3e7` is a PGP-verified merge commit from 2023, before the attack.

The Dockerfile therefore ignores **only this package** via
`policy.malware.ignore` (not `--no-blocking`) and **asserts the pinned commit at
build time** (`docker/verify-lang-package.php`), so a future lock update fails
the build instead of silently pulling a compromised tag. Do **not** run
`composer update` for it without re-checking the new commit. The dependency
appears unused by the app at runtime; removing it in a separate change would be
the cleanest fix.

## What is intentionally missing

- **Queue worker** – not needed: the app uses the `sync` queue driver, so
  broadcast events are sent inline.
- **Redis/Memcached** – file cache and file sessions are sufficient for a demo.
- **GeoServer** – maps that rely on a local GeoServer are not included.
- **TLS / reverse proxy** – see below if you expose it beyond localhost.

## Not production-grade

This is an Apache + `mod_php` app container plus a Reverb container, for local
demos. For a real deployment, put a TLS-terminating reverse proxy in front, set
`APP_ENV=production` and `APP_DEBUG=false`, use `HTTPS` in `APP_URL`, set
`VITE_REVERB_SCHEME=wss` and proxy the WebSocket endpoint over TLS, and consider
nginx + php-fpm or a dedicated runtime. Run `docker compose down -v` and start
from a fresh volume if you change the database or seeding strategy.

# PostgreSQL 18 with pg_search, pgvector, and Apache AGE

A ready-to-build PostgreSQL 18 image for search, vector, and graph workloads.

The default image contains:

| Component | Version |
| --- | --- |
| PostgreSQL | 18 (Debian trixie; tracks the latest 18.x minor) |
| [pgvector](https://github.com/pgvector/pgvector) | 1.0.0 |
| [ParadeDB pg_search](https://github.com/paradedb/paradedb) | 0.28.0 |
| [Apache AGE](https://github.com/apache/age) | 1.8.0 |

The image supports `linux/amd64` and `linux/arm64`.

## Requirements

- Docker with BuildKit and Buildx. The Dockerfile uses `RUN --mount` and remote `ADD` sources.
- Docker Compose v2 for the example stack.

BuildKit is enabled by default in current Docker releases. Use `docker buildx build` rather than the legacy builder.

## Quick start with Docker Compose

```bash
docker compose up -d --build
docker compose exec postgres psql -U postgres -d postgres
```

The example stack:

- publishes PostgreSQL on `127.0.0.1:5432` (localhost only);
- stores data in the `postgres-data` volume, mounted at `/var/lib/postgresql`;
- mounts `initdb/01-extensions.sql`, so `vector`, `age`, and `pg_search` are created on first initialization;
- sets the sample credentials `postgres` / `postgres`.

Reset the stack and data:

```bash
docker compose down -v   # destructive: deletes the database volume
```

## Build

```bash
docker buildx build --load -t postgresql-extensions:18 .
```

For a multi-architecture image that is pushed to a registry:

```bash
docker buildx build \
  --platform linux/amd64,linux/arm64 \
  --push \
  -t ghcr.io/zhicwu/docker-postgresql:18 \
  .
```

Build arguments:

| Argument | Default |
| --- | --- |
| `PG_MAJOR` | `18` |
| `DEBIAN_CODENAME` | `trixie` |
| `PGVECTOR_VERSION` | `1.0.0` |
| `PGVECTOR_COMMIT` | `5ffa949c3f286ec8fe3b37ec4c17dd24d2522afc` |
| `PG_SEARCH_VERSION` | `0.28.0` |
| `AGE_VERSION` | `1.8.0` |
| `AGE_COMMIT` | `e43dc1a12b78fba4acef9835b2b10379b8d243b4` |

Override a default with `--build-arg NAME=value` when you intentionally need a different base or extension version. When changing `PG_SEARCH_VERSION`, update the matching `PG_SEARCH_SHA256_AMD64` and `PG_SEARCH_SHA256_ARM64` values in the Dockerfile; the build verifies the downloaded `.deb` before installing it. The smoke test asserts the pinned default extension versions.

The `postgres:18-trixie` base tag is intentionally not digest-pinned. `pg_search` 0.28.0 requires PostgreSQL 18.7 or newer, and its prebuilt packages are compiled against the latest PostgreSQL 18 minor release, so rebuild with a current base image when PostgreSQL publishes a new minor:

```bash
docker buildx build --pull --load -t postgresql-extensions:18 .
```

## Runtime configuration

The image starts PostgreSQL with both extensions preloaded:

```text
postgres -c shared_preload_libraries=age,pg_search
```

`pg_search` requires preloading. AGE is also preloaded in this image. If you override the container command, keep both libraries in the list:

```bash
docker run --rm -it \
  -e POSTGRES_PASSWORD=postgres \
  -p 5432:5432 \
  postgresql-extensions:18 \
  postgres -c shared_preload_libraries=age,pg_search
```

The image does **not** create extensions automatically. The Compose example does that through `initdb/01-extensions.sql`; for a plain `docker run`, create them manually:

```sql
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS age;
CREATE EXTENSION IF NOT EXISTS pg_search;
```

Init scripts only run when the data directory is empty. For an existing volume, run the statements above manually.

## Usage

### pgvector

```sql
CREATE TABLE items (
    id bigserial PRIMARY KEY,
    embedding vector(3)
);

INSERT INTO items (embedding)
VALUES ('[1,2,3]'), ('[1,2,4]');

SELECT id, embedding <-> '[1,2,4]' AS distance
FROM items
ORDER BY distance
LIMIT 5;
```

### pg_search

```sql
CREATE TABLE documents (
    id bigint PRIMARY KEY,
    body text NOT NULL
);

INSERT INTO documents (id, body)
VALUES (1, 'hello postgres'), (2, 'hello world');

CREATE INDEX documents_search
    ON documents
    USING paradedb (id, body);

SELECT id, body
FROM documents
WHERE body ||| 'postgres';
```

`pg_search` 0.28 uses the `paradedb` access method. The older `bm25` name remains an alias.

### Apache AGE

```sql
SET search_path = ag_catalog, "$user", public;

SELECT create_graph('demo');

SELECT *
FROM cypher('demo', $$
    CREATE (:Person {name: 'Ada'})
    RETURN *
$$) AS (v agtype);

SELECT *
FROM cypher('demo', $$
    MATCH (p:Person)
    RETURN p.name
$$) AS (name agtype);
```

Because AGE is preloaded, `LOAD 'age'` is not required inside this image. The `search_path` setting is still required for the `ag_catalog` functions.

## Publish to GitHub Container Registry

Publishing is manual through the **Publish** workflow:

1. Open **Actions → Publish → Run workflow**.
2. Set `tag` (default `18`) and whether to also tag the image as `latest`.
3. Run the workflow. The `verify` job builds and smoke-tests an amd64 image before the `publish` job builds and pushes amd64 + arm64 images.

The workflow uses the repository `GITHUB_TOKEN` with `packages: write`; no Docker Hub or GHCR secrets are required.

Published image:

```text
ghcr.io/zhicwu/docker-postgresql:<tag>
```

The workflow also publishes a `sha-<short>` tag for traceability. The first published package is private by default; change its visibility in the GitHub package settings if you want anonymous pulls.

`workflow_dispatch` workflows are available from the default branch. Merge this change before running **Publish**.

## Continuous integration

The **Build** workflow runs on pushes to `main`, pull requests, and manual dispatches. It:

1. builds the image for `linux/amd64` with Buildx and GitHub Actions cache;
2. validates `docker-compose.yml` with `docker compose config --quiet`;
3. runs `scripts/smoke-test.sh`, which verifies the pinned extension versions, pgvector distance calculations, a pg_search `paradedb` index and query, and an AGE graph/Cypher query.

The workflows use current node24-based action majors: `actions/checkout@v7`, `docker/setup-buildx-action@v4`, `docker/setup-qemu-action@v4`, `docker/login-action@v4`, `docker/metadata-action@v6`, and `docker/build-push-action@v7`.

## Notes and caveats

- **AGE 1.8.0 source pin.** Upstream does not publish a `PG18/v1.8.0` Git tag. The formal 1.8.0 release is the `release/PG18/1.8.0` branch; this image pins the release commit `e43dc1a12b78fba4acef9835b2b10379b8d243b4` so builds are reproducible. Update `AGE_VERSION` and `AGE_COMMIT` together.
- **Image size.** `pg_search` ships a large native library (roughly 300 MB uncompressed). The resulting image is large; this is expected for a PostgreSQL image with pg_search.
- **Licenses.** pgvector is PostgreSQL-licensed, `pg_search` is AGPL-3.0-or-later, and Apache AGE is Apache-2.0. The image retains the license files installed by each component.
- **Sample credentials.** The Compose password is for local development only. Do not expose this stack publicly without changing credentials, network policy, and TLS settings.
- **Production use.** This repository provides a buildable starting point, not a hardened production deployment. Review PostgreSQL, pg_search, and AGE configuration for your workload.

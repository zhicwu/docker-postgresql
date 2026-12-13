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

The Compose file accepts these environment overrides:

| Variable | Default |
| --- | --- |
| `POSTGRES_IMAGE` | `ghcr.io/zhicwu/postgresql:18` |
| `POSTGRES_HOST` | `127.0.0.1` |
| `POSTGRES_PORT` | `5432` |

For example, to use a locally built image on a free port:

```bash
POSTGRES_IMAGE=postgresql-extensions:18 POSTGRES_PORT=55432 docker compose up -d --build
```

Reset the stack and data:

```bash
docker compose down -v   # destructive: deletes the database volume
```

## Build

```bash
docker buildx build --load -t postgresql-extensions:18 .
```

The final stage installs pg_search, copies the source-built extensions, strips
native symbols, and removes the temporary binutils in a single layer. The
resulting image has 13 layers today: 12 from the `postgres` base plus one. BuildKit's
legacy `--squash` option is a no-op and is intentionally not used; a truly
single-layer image would require a scratch flatten stage or a tool such as
podman/buildah with `--squash-all`.

For a multi-architecture image that is pushed to a registry:

```bash
docker buildx build \
  --platform linux/amd64,linux/arm64 \
  --push \
  -t ghcr.io/zhicwu/postgresql:18 \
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

The image starts PostgreSQL with both extensions preloaded and the LLVM JIT explicitly enabled:

```text
postgres -c shared_preload_libraries=age,pg_search -c jit=on
```

`pg_search` requires preloading. AGE is also preloaded in this image, and the base image's LLVM JIT packages are retained. The CMD pins `jit=on` explicitly; command-line `-c` settings override `postgresql.conf` and `ALTER SYSTEM`, so use `-c jit=off` if you want to disable JIT. If you override the container command, keep both libraries and the JIT setting you want:

```bash
docker run --rm -it \
  -e POSTGRES_PASSWORD=postgres \
  -p 5432:5432 \
  postgresql-extensions:18 \
  postgres -c shared_preload_libraries=age,pg_search -c jit=on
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

### Chinese search with pg_search

`pg_search` 0.28 includes a Jieba tokenizer, so `pg_jieba` is not required for BM25 search. Use the `pdb.jieba` tokenizer in the index expression:

```sql
CREATE TABLE chinese_docs (
    id bigint PRIMARY KEY,
    body text NOT NULL
);

INSERT INTO chinese_docs (id, body)
VALUES (1, '南京市长江大桥'), (2, '上海浦东新区');

CREATE INDEX chinese_docs_search
    ON chinese_docs
    USING paradedb (id, (body::pdb.jieba));

SELECT id, body
FROM chinese_docs
WHERE body ||| '长江大桥';
```

Tokenization can be inspected directly:

```sql
SELECT '南京市长江大桥'::pdb.jieba::text[];
-- {南京,京市,南京市,长江,大桥,长江大桥}
```

For Traditional/Simplified normalization, pass `chinese_convert`:

```sql
CREATE INDEX chinese_docs_search
    ON chinese_docs
    USING paradedb (id, (body::pdb.jieba('chinese_convert=t2s')));
```

`pdb.chinese_compatible` is a faster character-level alternative. `pdb.lindera(chinese)` is another dictionary-based option. `pg_jieba` is a separate native `to_tsvector`/`to_tsquery` extension with older PostgreSQL compatibility; it does not accelerate `paradedb` indexes and is not installed in this image. If you need native PostgreSQL full-text search for Chinese instead of `pg_search`, evaluate `zhparser` separately.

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

Publishing is manual through the **Publish** workflow and is restricted to the `main` branch:

1. Open **Actions → Publish → Run workflow** on `main`.
2. Optionally set `tag`. Leave it empty to use the PostgreSQL major version from the Dockerfile (currently `18`); set it to publish a custom tag such as `18.1.0`.
3. Choose whether to also tag the image as `latest` (default on).
4. Run the workflow. The `verify` job builds and smoke-tests an amd64 image before the `publish` job builds and pushes amd64 + arm64 images.

When `tag` is empty, the workflow publishes the PostgreSQL major version and `latest`. When a custom `tag` is set, it publishes that tag plus `latest` (unless `latest` is disabled). No commit-SHA tags are published.

The workflow uses the repository `GITHUB_TOKEN` with `packages: write`; no Docker Hub or GHCR secrets are required.

Published image:

```text
ghcr.io/zhicwu/postgresql:<tag>
```

The first published package is private by default; change its visibility in the GitHub package settings if you want anonymous pulls.

`workflow_dispatch` workflows are available from the default branch. Merge this change before running **Publish**.

## Continuous integration

The **Build** workflow runs on pushes to `main`, pull requests, and manual dispatches. It never pushes images; publishing is handled only by the **Publish** workflow. It uses a matrix of native GitHub runners:

1. builds the image for `linux/amd64` on `ubuntu-24.04` and `linux/arm64` on `ubuntu-24.04-arm` with Buildx and GitHub Actions cache;
2. validates `docker-compose.yml` with `docker compose config --quiet`;
3. runs `scripts/smoke-test.sh`, which reports the image size and layer count, verifies that JIT is enabled and `pg_jit_available()` is true, checks the pinned extension versions, pgvector distance calculations, a pg_search `paradedb` index and query, Chinese Jieba index/query behavior, and an AGE graph/Cypher query;
4. runs `scripts/compose-smoke-test.sh`, which starts the Compose stack, verifies the PG18 data directory and all three extensions, then recreates the container and confirms data persisted.

The workflows use current node24-based action majors: `actions/checkout@v7`, `docker/setup-buildx-action@v4`, `docker/setup-qemu-action@v4`, `docker/login-action@v4`, `docker/metadata-action@v6`, and `docker/build-push-action@v7`.

## Notes and caveats

- **AGE 1.8.0 source pin.** Upstream does not publish a `PG18/v1.8.0` Git tag. The formal 1.8.0 release is the `release/PG18/1.8.0` branch; this image pins the release commit `e43dc1a12b78fba4acef9835b2b10379b8d243b4` so builds are reproducible. Update `AGE_VERSION` and `AGE_COMMIT` together.
- **Image size.** The image is about 788 MB and 13 layers today. `pg_search.so` is the largest file (about 245 MiB after stripping); AGE and pgvector are stripped too. The final stage keeps all of its changes in one layer, so the total is 12 base layers plus one. `--squash` is not used because BuildKit ignores it; a single-layer image would require a scratch flatten stage or podman/buildah with `--squash-all`.
- **JIT.** The base image's LLVM JIT packages are retained, and the CMD explicitly pins `jit=on`; command-line `-c` settings override `postgresql.conf` and `ALTER SYSTEM`. The smoke test asserts both `SHOW jit` and `pg_jit_available()`. To disable JIT, override the command with `-c jit=off` (or remove the pin and set `jit=off` in configuration).
- **Stripped libraries.** The build runs `strip --strip-unneeded` on pg_search, pgvector, and AGE. This changes the installed package's file checksums; `dpkg --verify` will report the modified `pg_search.so`, but the extension still loads and is covered by the smoke test.
- **Licenses.** pgvector is PostgreSQL-licensed, `pg_search` is AGPL-3.0-or-later, and Apache AGE is Apache-2.0. The image retains the license files installed by each component. If you publish the image, review AGPL-3.0-or-later source-offer obligations for `pg_search`.
- **Sample credentials.** The Compose password is for local development only. Do not expose this stack publicly without changing credentials, network policy, and TLS settings.
- **Production use.** This repository provides a buildable starting point, not a hardened production deployment. Review PostgreSQL, pg_search, and AGE configuration for your workload.

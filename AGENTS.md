# AGENTS.md

## Build

```bash
docker buildx build --load -t postgresql-extensions:18 .
```

The Dockerfile requires BuildKit/Buildx because it uses `RUN --mount` and remote `ADD` sources. Defaults: `PG_MAJOR=18`, `DEBIAN_CODENAME=trixie`, `PGVECTOR_VERSION=1.0.0`, `PGVECTOR_COMMIT=5ffa949c3f286ec8fe3b37ec4c17dd24d2522afc`, `PG_SEARCH_VERSION=0.28.0`, `AGE_VERSION=1.8.0`, `AGE_COMMIT=e43dc1a12b78fba4acef9835b2b10379b8d243b4`. The Dockerfile embeds SHA256 checksums for the amd64 and arm64 pg_search packages.

The final stage installs pg_search, copies the stripped source-built extensions, strips `pg_search.so`, and removes binutils in one `RUN`. The image has 13 layers today: 12 from the `postgres` base plus one. BuildKit ignores the legacy `--squash` flag; do not add it. A single-layer image would require a scratch flatten stage or podman/buildah with `--squash-all`.

## Test

```bash
bash scripts/smoke-test.sh postgresql-extensions:18
docker compose config --quiet
POSTGRES_IMAGE=postgresql-extensions:18 POSTGRES_PORT=55432 bash scripts/compose-smoke-test.sh
```

The smoke test starts the image with `initdb/` mounted, waits for PostgreSQL, prints the image size and layer count, and verifies:

- JIT is enabled (`jit=on`) and `pg_jit_available()` is true;
- `vector`, `age`, and `pg_search` are installed at the pinned versions (1.0.0, 1.8.0, 0.28.0);
- pgvector's distance operator works;
- a pg_search `USING paradedb` index can be created and queried with `|||`;
- Chinese Jieba tokenization and a `pdb.jieba` index/query work;
- an AGE graph can be created and queried with Cypher.

The Compose smoke test uses a unique project name and verifies the PG18 data directory, all three extensions, and persistence across container recreation.

## Compose

```bash
docker compose up -d --build
docker compose exec postgres psql -U postgres -d postgres
docker compose down -v   # destructive: removes the data volume
```

`POSTGRES_IMAGE` (default `ghcr.io/zhicwu/postgresql:18`), `POSTGRES_HOST` (default `127.0.0.1`), and `POSTGRES_PORT` (default `5432`) override the Compose defaults.

## Gotchas

- **Preload libraries and JIT.** The image CMD is `postgres -c shared_preload_libraries=age,pg_search -c jit=on`. `pg_search` requires preloading. The `jit=on` flag is an explicit pin; the base default is also on, and command-line `-c` settings override `postgresql.conf`/`ALTER SYSTEM`, so use `-c jit=off` to disable JIT. Do not override the command without including both libraries and the JIT setting you want. The Compose init script creates all three extensions only on first initialization.
- **PostgreSQL 18 volume path.** PG18 stores data at `/var/lib/postgresql/18/docker`, and the base image declares `VOLUME /var/lib/postgresql`. The Compose volume must target `/var/lib/postgresql`, not the pre-18 `/var/lib/postgresql/data`.
- **pg_search is a prebuilt package.** It is installed from a ParadeDB `.deb` for `amd64` or `arm64` on Debian trixie (or bookworm if `DEBIAN_CODENAME` is overridden). The package requires PostgreSQL 18.7 or newer; keep the base image current and use `--pull` when rebuilding. It also depends on `libopenblas0`, which is installed by apt. The Dockerfile verifies the package's SHA256 before installation; update both per-architecture checksums whenever `PG_SEARCH_VERSION` changes.
- **pgvector commit pin.** `PGVECTOR_VERSION` and `PGVECTOR_COMMIT` must stay in sync. The build checks `vector.control`'s `default_version` and fails if the pinned commit does not match the declared version. AGE has the equivalent `AGE_VERSION`/`AGE_COMMIT` control-file check.
- **Chinese search.** Use pg_search's built-in `pdb.jieba` tokenizer (`body::pdb.jieba`) for BM25 Chinese search. Do not add `pg_jieba` for this path: it targets native `to_tsvector`/`to_tsquery`, has older PostgreSQL compatibility, and does not accelerate `paradedb` indexes. `pdb.chinese_compatible` and `pdb.lindera(chinese)` are alternatives.
- **AGE 1.8.0 source pin.** There is no `PG18/v1.8.0` Git tag. The formal release is the `release/PG18/1.8.0` branch; the Dockerfile pins commit `e43dc1a12b78fba4acef9835b2b10379b8d243b4`. Bump `AGE_VERSION` and `AGE_COMMIT` together.
- **pgvector build flags.** `make OPTFLAGS=""` is intentional and is preserved from the previous image. Do not remove or change it without verifying pgvector still builds and loads.
- **Build artifacts.** pgvector and AGE are compiled in builder stages and stripped there; only their `.so`, extension SQL/control files, and license files are staged in `extension-files`. The final `RUN` bind-mounts that tree and copies it, so those files land in the same layer as pg_search. pgvector's README is intentionally not copied. The 86 MB pg_search `.deb` is bind-mounted during installation so it does not remain in an image layer.
- **Image size.** The stripped `pg_search.so` is roughly 245 MiB; the final image is about 788 MB and 13 layers today. `--squash` is not used because BuildKit ignores it. Do not add whiteout cleanup for base-image locales, i18n data, man pages, or docs: deleting files from lower layers does not reduce the image size, and removing i18n or locale data breaks `locale-gen`.
- **Stripped libraries.** `strip --strip-unneeded` runs on pg_search, pgvector, and AGE. This makes `dpkg --verify` report the installed `pg_search.so` as modified, but the extension loads and the smoke test covers it. Reinstall/rebuild the package if package-level checksum integrity is required.
- **JIT.** `postgresql-18-jit` and its `libllvm19`/`libz3-4` dependencies are retained; the final `RUN` marks the JIT package manual before purging binutils with `--auto-remove`. The smoke test fails if `pg_jit_available()` is false. Keep the JIT packages in the image if the CMD keeps `-c jit=on`.
- **Licenses.** pg_search is AGPL-3.0-or-later, pgvector is PostgreSQL-licensed, and AGE is Apache-2.0. License files are installed under `/usr/share/doc/` in the image.
- **CI.** `.github/workflows/build.yml` runs an amd64 job on `ubuntu-24.04` and a native arm64 job on `ubuntu-24.04-arm`, each building the image, running the smoke test, and verifying Compose persistence. Build runs never push images (`push: false`, no `packages: write`). `.github/workflows/publish.yml` is manual-only, restricted to `main`, and pushes multi-arch images to `ghcr.io/<owner>/postgresql` using `GITHUB_TOKEN` with `packages: write`; the image name is lowercased before metadata generation. Published tags default to the Dockerfile's `PG_MAJOR` plus `latest`; custom tags are supported and no commit-SHA tags are published. The publish workflow must exist on the default branch before it can be dispatched.
- **Image name.** The published GHCR image is `ghcr.io/<owner>/postgresql`, not `ghcr.io/<owner>/docker-postgresql`. The repository name keeps the `docker-` prefix, but the image name intentionally does not.

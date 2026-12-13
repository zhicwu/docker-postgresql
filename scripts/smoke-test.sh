#!/usr/bin/env bash
set -euo pipefail

image="${1:?usage: $0 <image>}"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"
container="postgresql-extensions-smoke-$$"

docker image inspect "${image}" \
    --format 'Image {{.Id}}; layers={{len .RootFS.Layers}}; size={{.Size}} bytes'

cleanup() {
    status=$?
    if [ "${status}" -ne 0 ]; then
        echo "--- container logs ---" >&2
        docker logs "${container}" >&2 || true
    fi
    docker rm -f -v "${container}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker run -d --name "${container}" \
    -e POSTGRES_USER=postgres \
    -e POSTGRES_PASSWORD=postgres \
    -e POSTGRES_DB=postgres \
    -v "${repo_root}/initdb:/docker-entrypoint-initdb.d:ro" \
    "${image}" >/dev/null

ready=0
i=0
while [ "${i}" -lt 60 ]; do
    if docker exec "${container}" pg_isready -h 127.0.0.1 -U postgres -d postgres >/dev/null 2>&1; then
        ready=1
        break
    fi
    i=$((i + 1))
    sleep 1
done

if [ "${ready}" -ne 1 ]; then
    echo "PostgreSQL did not become ready within 60 seconds" >&2
    exit 1
fi

docker exec -i -u postgres "${container}" \
    psql -v ON_ERROR_STOP=1 -U postgres -d postgres <<'SQL'
SHOW shared_preload_libraries;
SHOW jit;
SELECT pg_jit_available();

DO $do$
BEGIN
    IF current_setting('jit') IS DISTINCT FROM 'on' THEN
        RAISE EXCEPTION 'jit is not enabled (jit=%)', current_setting('jit');
    END IF;
    IF NOT pg_jit_available() THEN
        RAISE EXCEPTION 'llvmjit is not available';
    END IF;
END
$do$;

SELECT extname, extversion
FROM pg_extension
WHERE extname IN ('vector', 'age', 'pg_search')
ORDER BY extname;

DO $do$
DECLARE
    missing text;
BEGIN
    SELECT string_agg(e, ',')
    INTO missing
    FROM unnest(ARRAY['vector', 'age', 'pg_search']) AS e
    WHERE NOT EXISTS (
        SELECT 1 FROM pg_extension WHERE extname = e
    );

    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'missing extensions: %', missing;
    END IF;
END
$do$;

DO $do$
BEGIN
    IF (SELECT extversion FROM pg_extension WHERE extname = 'vector') IS DISTINCT FROM '1.0.0' THEN
        RAISE EXCEPTION 'pgvector version assertion failed';
    END IF;
    IF (SELECT extversion FROM pg_extension WHERE extname = 'age') IS DISTINCT FROM '1.8.0' THEN
        RAISE EXCEPTION 'AGE version assertion failed';
    END IF;
    IF (SELECT extversion FROM pg_extension WHERE extname = 'pg_search') IS DISTINCT FROM '0.28.0' THEN
        RAISE EXCEPTION 'pg_search version assertion failed';
    END IF;
END
$do$;

DO $do$
BEGIN
    IF ('[1,2,3]'::vector <-> '[1,2,4]'::vector) <> 1 THEN
        RAISE EXCEPTION 'pgvector distance assertion failed';
    END IF;
END
$do$;

SET search_path = ag_catalog, "$user", public;

SELECT create_graph('smoke_graph');

SELECT *
FROM cypher(
    'smoke_graph',
    $cypher$ CREATE (n:Smoke {name: 'ok'}) RETURN n $cypher$
) AS (n agtype);

DO $do$
DECLARE
    n bigint;
BEGIN
    SELECT count(*)
    INTO n
    FROM cypher(
        'smoke_graph',
        $cypher$ MATCH (n:Smoke) RETURN n $cypher$
    ) AS (node agtype);

    IF n <> 1 THEN
        RAISE EXCEPTION 'AGE assertion failed: expected 1 vertex, got %', n;
    END IF;
END
$do$;

SET search_path = public;

CREATE TABLE search_smoke (
    id bigint PRIMARY KEY,
    body text NOT NULL
);

INSERT INTO search_smoke (id, body) VALUES (1, 'hello postgres');

CREATE INDEX search_smoke_idx
    ON search_smoke
    USING paradedb (id, body);

DO $do$
DECLARE
    n bigint;
BEGIN
    SELECT count(*)
    INTO n
    FROM search_smoke
    WHERE body ||| 'hello';

    IF n <> 1 THEN
        RAISE EXCEPTION 'pg_search assertion failed: expected 1 row, got %', n;
    END IF;
END
$do$;

SET search_path = public;

CREATE TABLE chinese_docs (
    id bigint PRIMARY KEY,
    body text NOT NULL
);

INSERT INTO chinese_docs (id, body)
VALUES (1, '南京市长江大桥'), (2, '上海浦东新区');

CREATE INDEX chinese_docs_idx
    ON chinese_docs
    USING paradedb (id, (body::pdb.jieba));

DO $do$
DECLARE
    tokens text[];
    n bigint;
BEGIN
    SELECT '南京市长江大桥'::pdb.jieba::text[] INTO tokens;
    IF NOT ('长江大桥' = ANY (tokens)) THEN
        RAISE EXCEPTION 'jieba tokenizer assertion failed: %', tokens;
    END IF;

    SELECT count(*)
    INTO n
    FROM chinese_docs
    WHERE body ||| '长江大桥';

    IF n <> 1 THEN
        RAISE EXCEPTION 'Chinese search assertion failed: expected 1 row, got %', n;
    END IF;
END
$do$;
SQL

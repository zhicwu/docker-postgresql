#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"
cd "${repo_root}"

image="${POSTGRES_IMAGE:?POSTGRES_IMAGE is required}"
host="${POSTGRES_HOST:-127.0.0.1}"
port="${POSTGRES_PORT:-55432}"
project="postgresql-extensions-compose-smoke-$$"

export POSTGRES_IMAGE="${image}"
export POSTGRES_HOST="${host}"
export POSTGRES_PORT="${port}"

compose() {
    docker compose -p "${project}" "$@"
}

cleanup() {
    compose down -v --remove-orphans >/dev/null 2>&1 || true
}
trap cleanup EXIT

wait_for_healthy() {
    local cid hs i
    cid="$(compose ps -q postgres)"
    if [ -z "${cid}" ]; then
        echo "postgres container not found" >&2
        return 1
    fi

    i=0
    while [ "${i}" -lt 60 ]; do
        hs="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${cid}" 2>/dev/null || echo missing)"
        case "${hs}" in
            healthy)
                return 0
                ;;
            unhealthy)
                echo "postgres container is unhealthy" >&2
                return 1
                ;;
        esac
        i=$((i + 1))
        sleep 1
    done

    echo "timed out waiting for a healthy container (last status: ${hs:-unknown})" >&2
    return 1
}

fail() {
    echo "$*" >&2
    compose logs --tail=100 postgres >&2 || true
    exit 1
}

echo "Starting Compose project ${project} with ${image} on ${host}:${port}"
compose up -d --no-build
wait_for_healthy || fail "PostgreSQL did not become healthy"

data_dir="$(compose exec -T -u postgres postgres psql -U postgres -d postgres -tAc "SHOW data_directory;" | tr -d '[:space:]')"
expected_data_dir="/var/lib/postgresql/${PG_MAJOR:-18}/docker"
if [ "${data_dir}" != "${expected_data_dir}" ]; then
    fail "unexpected data_directory: ${data_dir} (expected ${expected_data_dir})"
fi

ext_count="$(compose exec -T -u postgres postgres psql -U postgres -d postgres -tAc "SELECT count(*) FROM pg_extension WHERE extname IN ('vector', 'age', 'pg_search');" | tr -d '[:space:]')"
if [ "${ext_count}" != "3" ]; then
    fail "expected 3 extensions, found ${ext_count}"
fi

compose exec -T -u postgres postgres psql -v ON_ERROR_STOP=1 -U postgres -d postgres \
    -c "CREATE TABLE compose_persistence (id integer PRIMARY KEY); INSERT INTO compose_persistence VALUES (42);" >/dev/null

compose down
compose up -d --no-build
wait_for_healthy || fail "PostgreSQL did not become healthy after recreation"

persisted_id="$(compose exec -T -u postgres postgres psql -U postgres -d postgres -tAc "SELECT id FROM compose_persistence;" | tr -d '[:space:]')"
if [ "${persisted_id}" != "42" ]; then
    fail "persistence check failed: got '${persisted_id}'"
fi

echo "Compose persistence check: OK"

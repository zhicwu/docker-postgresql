ARG PG_MAJOR=18
ARG DEBIAN_CODENAME=trixie

# Shared build dependencies for the source-built extensions.
FROM postgres:${PG_MAJOR}-${DEBIAN_CODENAME} AS build-deps
ARG PG_MAJOR

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        bison \
        build-essential \
        flex \
        libreadline-dev \
        postgresql-server-dev-${PG_MAJOR} \
        zlib1g-dev; \
    rm -rf /var/lib/apt/lists/*

FROM build-deps AS pgvector-build
ARG PGVECTOR_VERSION=1.0.0
ARG PGVECTOR_COMMIT=5ffa949c3f286ec8fe3b37ec4c17dd24d2522afc

# Pin the v1.0.0 commit instead of the mutable tag, and fail the build if the
# source no longer matches the version used in labels and documentation.
ADD https://github.com/pgvector/pgvector.git#${PGVECTOR_COMMIT} /tmp/pgvector

RUN set -eux; \
    grep -F "default_version = '${PGVECTOR_VERSION}'" /tmp/pgvector/vector.control; \
    make -C /tmp/pgvector clean; \
    make -C /tmp/pgvector OPTFLAGS=""; \
    make -C /tmp/pgvector install

FROM build-deps AS age-build
ARG AGE_VERSION=1.8.0
ARG AGE_COMMIT=e43dc1a12b78fba4acef9835b2b10379b8d243b4

ADD https://github.com/apache/age/archive/${AGE_COMMIT}.tar.gz /tmp/age.tar.gz

RUN set -eux; \
    mkdir -p /tmp/age; \
    tar -xzf /tmp/age.tar.gz -C /tmp/age --strip-components=1; \
    grep -F "default_version = '${AGE_VERSION}'" /tmp/age/age.control; \
    make -C /tmp/age; \
    make -C /tmp/age install

# Download the ParadeDB prebuilt package for the target architecture. The
# package is bind-mounted into the final stage below so the .deb itself does
# not become part of the image.
FROM postgres:${PG_MAJOR}-${DEBIAN_CODENAME} AS pgsearch-download
ARG PG_MAJOR
ARG DEBIAN_CODENAME
ARG PG_SEARCH_VERSION=0.28.0
ARG PG_SEARCH_SHA256_AMD64=e73a6ded7c121b2b314161ac44caee3950fd9c79e9ea598cb7dd34080a59d737
ARG PG_SEARCH_SHA256_ARM64=1b9abdde85ae84eb90efbe6101a1a3293be334153c91e715db888335c6632091
ARG TARGETARCH

RUN set -eux; \
    test -n "${TARGETARCH}"; \
    case "${TARGETARCH}" in \
        amd64) expected_sha256="${PG_SEARCH_SHA256_AMD64}" ;; \
        arm64) expected_sha256="${PG_SEARCH_SHA256_ARM64}" ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    test -n "${expected_sha256}"; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl; \
    curl -fsSL -o /tmp/pg_search.deb \
        "https://github.com/paradedb/paradedb/releases/download/v${PG_SEARCH_VERSION}/postgresql-${PG_MAJOR}-pg-search_${PG_SEARCH_VERSION}-1PARADEDB-${DEBIAN_CODENAME}_${TARGETARCH}.deb"; \
    echo "${expected_sha256}  /tmp/pg_search.deb" | sha256sum -c -; \
    rm -rf /var/lib/apt/lists/*

FROM postgres:${PG_MAJOR}-${DEBIAN_CODENAME}
ARG PG_MAJOR
ARG PGVECTOR_VERSION=1.0.0
ARG AGE_VERSION=1.8.0

RUN --mount=type=bind,from=pgsearch-download,source=/tmp/pg_search.deb,target=/tmp/pg_search.deb \
    set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends /tmp/pg_search.deb; \
    rm -rf /var/lib/apt/lists/*

COPY --from=pgvector-build /usr/lib/postgresql/${PG_MAJOR}/lib/vector.so /usr/lib/postgresql/${PG_MAJOR}/lib/
COPY --from=pgvector-build /usr/share/postgresql/${PG_MAJOR}/extension/vector.control /usr/share/postgresql/${PG_MAJOR}/extension/
COPY --from=pgvector-build /usr/share/postgresql/${PG_MAJOR}/extension/vector--*.sql /usr/share/postgresql/${PG_MAJOR}/extension/
COPY --from=pgvector-build /tmp/pgvector/LICENSE /tmp/pgvector/README.md /usr/share/doc/pgvector/

COPY --from=age-build /usr/lib/postgresql/${PG_MAJOR}/lib/age.so /usr/lib/postgresql/${PG_MAJOR}/lib/
COPY --from=age-build /usr/share/postgresql/${PG_MAJOR}/extension/age.control /usr/share/postgresql/${PG_MAJOR}/extension/
COPY --from=age-build /usr/share/postgresql/${PG_MAJOR}/extension/age--*.sql /usr/share/postgresql/${PG_MAJOR}/extension/
COPY --from=age-build /tmp/age/LICENSE /tmp/age/NOTICE /usr/share/doc/age/

LABEL org.opencontainers.image.title="PostgreSQL ${PG_MAJOR} with pg_search, pgvector, and Apache AGE"
LABEL org.opencontainers.image.description="PostgreSQL ${PG_MAJOR} with ParadeDB pg_search, pgvector ${PGVECTOR_VERSION}, and Apache AGE ${AGE_VERSION}"
LABEL org.opencontainers.image.licenses="Apache-2.0 AND PostgreSQL AND AGPL-3.0-or-later"

# Both AGE and pg_search must be preloaded. Keep this in sync with README.md:
# overriding CMD without these libraries will make the extensions unusable.
CMD ["postgres", "-c", "shared_preload_libraries=age,pg_search"]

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

ADD https://github.com/pgvector/pgvector.git#v${PGVECTOR_VERSION} /tmp/pgvector

RUN set -eux; \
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
    make -C /tmp/age; \
    make -C /tmp/age install

# Download the ParadeDB prebuilt package for the target architecture. The
# package is bind-mounted into the final stage below so the .deb itself does
# not become part of the image.
FROM postgres:${PG_MAJOR}-${DEBIAN_CODENAME} AS pgsearch-download
ARG PG_MAJOR
ARG DEBIAN_CODENAME
ARG PG_SEARCH_VERSION=0.28.0
ARG TARGETARCH

RUN set -eux; \
    test -n "${TARGETARCH}"; \
    case "${TARGETARCH}" in \
        amd64|arm64) ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl; \
    curl -fsSL -o /tmp/pg_search.deb \
        "https://github.com/paradedb/paradedb/releases/download/v${PG_SEARCH_VERSION}/postgresql-${PG_MAJOR}-pg-search_${PG_SEARCH_VERSION}-1PARADEDB-${DEBIAN_CODENAME}_${TARGETARCH}.deb"; \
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
LABEL org.opencontainers.image.licenses="Apache-2.0 AND PostgreSQL AND AGPL-3.0"

# Both AGE and pg_search must be preloaded. Keep this in sync with README.md:
# overriding CMD without these libraries will make the extensions unusable.
CMD ["postgres", "-c", "shared_preload_libraries=age,pg_search"]

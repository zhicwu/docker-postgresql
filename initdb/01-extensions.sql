-- Runs only when the PostgreSQL data directory is initialized for the first time.
-- The image preloads both libraries; see the CMD in ../Dockerfile.
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS age;
CREATE EXTENSION IF NOT EXISTS pg_search;

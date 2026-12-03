#!/usr/bin/env bash
set -euo pipefail

BACKUP_DIRECTORY='/backups'
HEALTHCHECK_SLUG='postgres-dump'

export PGHOST='postgres'
export PGUSER='main'
PGPASSWORD="$(cat '/run/secrets/dbpass')"
export PGPASSWORD

truenas_alert() {
    sh '/usr/local/bin/truenas_alert' "$@" || echo >&2 "WARNING: TrueNAS alert failed"
}
healthcheck() {
    sh '/usr/local/bin/hc' "$@" || echo >&2 "WARNING: Healthchecks ping failed"
}

TEMP_EXPORT_DIR=''
on_exit() {
    local status=$? command="${BASH_COMMAND}"
    if [[ -n "${TEMP_EXPORT_DIR}" ]]; then
        rm -rf "${TEMP_EXPORT_DIR}" || true
    fi
    if [[ ${status} -eq 0 ]]; then
        # The main line of defence, error when healthcheck ping doesn't fire.
        healthcheck "${HEALTHCHECK_SLUG}"
    else
        local MESSAGE="dump-postgres.sh exited with status ${status} while running: ${command}"
        # Send email on failure, direct from the NAS.
        truenas_alert 'Postgres Dump Failed' "${MESSAGE}"
        # Trigger a failure straight away instead of waiting for timeout.
        healthcheck "${HEALTHCHECK_SLUG}" 'fail' "${MESSAGE}"

    fi
}
trap on_exit EXIT
healthcheck "${HEALTHCHECK_SLUG}" 'start'

# Temporary directory inside the backup directory, so the final `mv` is an
# atomic rename on the same filesystem. restic never sees a partial file.
TEMP_EXPORT_DIR="$(mktemp -d "${BACKUP_DIRECTORY}/.dump.XXXXXX")"
echo "Using temp directory \"${TEMP_EXPORT_DIR}\"..."

pgexec() {
    psql \
        --tuples-only \
        --no-align \
        --no-psqlrc \
        --set='ON_ERROR_STOP=on' \
        "$@"
}

pgdumpone() {
    pg_dump \
        --clean \
        --inserts \
        --column-inserts \
        --quote-all-identifiers \
        --disable-dollar-quoting \
        --if-exists \
        --statistics \
        "$@"
}

pgdumpall() {
    pg_dumpall \
        --clean \
        --inserts \
        --column-inserts \
        --quote-all-identifiers \
        --disable-dollar-quoting \
        --if-exists \
        --statistics \
        --sequence-data \
        "$@"
}

LIST_DATABASES_SQL='SELECT datname FROM pg_database WHERE datistemplate = false AND datallowconn = true ORDER BY datname;'
DATABASE_LIST="$(pgexec --dbname='main' --command="${LIST_DATABASES_SQL}")"
mapfile -t DATABASES <<<"${DATABASE_LIST}"

# The database list is always appended by a newline. So if the list is empty,
# mapfile may interpret it as a list containing a single empty string, instead
# of an array of zero.
if [[ ${#DATABASES[@]} -eq 0 || -z "${DATABASES[0]}" ]]; then
    echo >&2 "ERROR: no databases enumerated from ${PGHOST}"
    exit 1
fi

for DB in "${DATABASES[@]}"; do
    echo >&2 "Dumping database \"${DB}\"..."
    pgdumpone --dbname="${DB}" > "${TEMP_EXPORT_DIR}/${DB}.sql"
done

echo >&2 "Dumping globals..."
pgdumpall --globals-only > "${TEMP_EXPORT_DIR}/globals.sql"

echo "Moving dumps to backup directory \"${BACKUP_DIRECTORY}\"..."
mv "${TEMP_EXPORT_DIR}"/*.sql "${BACKUP_DIRECTORY}/"
rm -rf "${TEMP_EXPORT_DIR}" || true
echo "Postgres databases dumped to SQL files."

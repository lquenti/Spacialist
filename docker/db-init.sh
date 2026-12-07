#!/bin/sh
# Create missing databases for the shared PostgreSQL, one per Spacialist
# instance. Safe to run repeatedly; existing databases are left untouched.
set -eu

databases="${INSTANCE_DATABASES:-}"

if [ -z "$databases" ]; then
    echo "INSTANCE_DATABASES is empty; nothing to do."
    exit 0
fi

old_ifs=$IFS
IFS=','
for db in $databases; do
    case "$db" in
        ''|*[!a-zA-Z0-9_]*)
            echo "Invalid database name in INSTANCE_DATABASES: $db" >&2
            exit 1
            ;;
    esac

    exists=$(psql -tAc "SELECT 1 FROM pg_database WHERE datname = '$db'")
    if [ "$exists" = "1" ]; then
        echo "Database $db already exists."
    else
        echo "Creating database $db ..."
        createdb "$db"
    fi
done
IFS=$old_ifs

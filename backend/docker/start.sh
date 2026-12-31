#!/bin/sh
# Runs as root: gives the mounted folders to PUID:PGID, then runs the command as that user.
set -eu

PUID="${PUID:-1000}"
PGID="${PGID:-1000}"

own() {
    mkdir -p "$1"
    if [ "$(stat -c %u:%g "$1")" != "$PUID:$PGID" ]; then
        chown "$PUID:$PGID" "$1" || echo "osml-start: could not give $1 to $PUID:$PGID" >&2
    fi
}

if [ "$(id -u)" = 0 ]; then
    for dir in "$OSML_FILES" "$MUSIC_LIBRARY_DIR" "$IMPORT_DIR" "$USER_IMPORT_DIR" "$APP_DATA_DIR"; do
        own "$dir"
    done
    case "${1:-}" in
        osml-admin) exec "$@" ;;
    esac
    exec setpriv --reuid="$PUID" --regid="$PGID" --clear-groups "$@"
fi
exec "$@"

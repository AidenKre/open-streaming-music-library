#!/usr/bin/env bash
# Writes .env and admin-password for docker compose. Never overwrites either.
set -euo pipefail
cd "$(dirname "$0")"

for file in .env admin-password; do
    if [ -e "$file" ]; then
        echo "$file already exists; nothing was changed. Edit it, or delete it and run this again." >&2
        exit 1
    fi
done

while :; do
    read -rp "Admin username: " username
    if [[ "$username" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]{2,31}$ ]]; then
        break
    fi
    echo "The username needs 3-32 letters, digits, _ or -, not starting with -."
done
while :; do
    IFS= read -rsp "Admin password (8-1024 characters): " password; echo
    IFS= read -rsp "Repeat the password: " repeat; echo
    if [ "$password" != "$repeat" ]; then
        echo "The passwords differ."
    elif [ "${#password}" -lt 8 ] || [ "${#password}" -gt 1024 ]; then
        echo "The password needs 8 to 1024 characters."
    else
        break
    fi
done

umask 077
sed -e "s/^PUID=.*/PUID=$(id -u)/" \
    -e "s/^PGID=.*/PGID=$(id -g)/" \
    -e "s/^OSML_ADMIN_USERNAME=.*/OSML_ADMIN_USERNAME=$username/" \
    .env.example > .env
printf '%s\n' "$password" > admin-password
chmod 600 .env admin-password
echo "Wrote .env and admin-password. Start the server with: docker compose up -d"

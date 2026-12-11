#!/bin/sh

# Exports every mounted secret as an env var named after its file (the
# service-level `target:` name), then hands off to the real entrypoint.
set -eu
for file in /run/secrets/*; do
    [ -f "${file}" ] || continue
    export "$(basename "${file}")=$(cat "${file}" | tr -d '\n')"
done
exec "$@"

#!/bin/sh
set -u
URL="https://hc-ping.com/$(cat /run/secrets/healthchecks_ping_key)/${1}${2:+/${2}}?create=1"
curl -fsS -m 10 --retry 3 --data-raw "${3:-}" -o /dev/null "${URL}" \
    || echo >&2 "WARNING: Healthchecks ping failed: ${1} ${2:-success}"
exit 0

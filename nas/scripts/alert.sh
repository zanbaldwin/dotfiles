#!/bin/sh
set -eu
(set -o pipefail) 2>'/dev/null' && set -o pipefail

HOST='localhost:8443'
CONTAINER='host.docker.internal:8443'
REMOTE='nas.lan.zanbaldwin.com'
AUTHORITIES="${TRUENAS_AUTHORITY:-${HOST} ${CONTAINER} ${REMOTE}}"

if [ "$#" -ne 2 ]; then
    echo >&2 "Usage: $(basename "$0") SUBJECT TEXT"
    exit 2
fi

escape() {
    printf '%s' "$1" \
        | tr -d '\000-\010\013\014\016-\037' \
        | tr '\t\r' '  ' \
        | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' \
        | awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }'
}

secret() {
    local SECRET_FILE="$1"
    [ -r "${SECRET_FILE}" ] || SECRET_FILE="/run/secrets/$2"
    [ -r "${SECRET_FILE}" ] || return 1
    tr -d '\n' < "${SECRET_FILE}"
}

# Compose Message
if command -v 'jq' >'/dev/null' 2>&1; then
    MESSAGE="$(jq --compact-output --null-input --arg subject "$1" --arg text "$2" '{subject: $subject, text: $text}')"
else
    MESSAGE="$(printf '{"subject":"%s","text":"%s"}' "$(escape "$1")" "$(escape "$2")")"
fi

if command -v 'midclt' >'/dev/null' 2>&1; then
    exec midclt call -j 'mail.send' "${MESSAGE}"
fi

if ! command -v 'websocat' >'/dev/null' 2>&1; then
    echo >&2 "ERROR: neither midclt nor websocat is available"
    exit 1
fi

if ! API_KEY="$(secret '/mnt/tank4/secrets/truenas/api_key' 'truenas_api_key')"; then
    echo >&2 "ERROR: no readable TrueNAS API key"
    exit 1
fi

PAYLOAD="$(
    printf '{"jsonrpc":"2.0","id":1,"method":"auth.login_with_api_key","params":["%s"]}\n' "${API_KEY}"
    printf '{"jsonrpc":"2.0","id":2,"method":"mail.send","params":[%s]}\n' "${MESSAGE}"
)"

for AUTHORITY in ${AUTHORITIES}; do
    case "${AUTHORITY}" in
        localhost:*|127.0.0.1:*|host.docker.internal:*) INSECURE='--insecure' ;;
        *) INSECURE='' ;;
    esac
    if printf '%s\n' "${PAYLOAD}" | websocat ${INSECURE} -t "wss://${AUTHORITY}/api/current"; then
        exit 0
    fi
    echo >&2 "WARNING: could not reach TrueNAS at ${AUTHORITY}"
done

echo >&2 "ERROR: could not reach TrueNAS at any of: ${AUTHORITIES}"
exit 1

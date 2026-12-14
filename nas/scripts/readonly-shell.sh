#!/bin/bash
# Forced command for a read-only SSH key, run through sudo. Runs the command
# in $1 in a Docker container that chroots into a recursively read-only bind
# of the host's /, as the sudo caller ($SUDO_UID:$SUDO_GID), with no network
# and no capabilities.
#
# sudoers (TrueNAS: "Allowed sudo commands with no password"):
#   /path/to/readonly-shell.sh
#
# authorized_keys:
#   restrict,command="sudo -n /path/to/readonly-shell.sh \"$SSH_ORIGINAL_COMMAND\"" ssh-ed25519 AAAA...
set -euo pipefail

IMAGE="debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e"
CALLEE_UID="${SUDO_UID}"
CALLEE_GID="${SUDO_GID}"
COMMAND="${1:-}"

if [[ "${CALLEE_UID}" -eq 0 ]]; then
    echo "ro-shell: refusing to run as root" >&2
    exit 1
fi

if [[ -z "${COMMAND}" ]]; then
    echo "readonly-shell: no command given; interactive sessions are not supported" >&2
    exit 1
fi

exec docker run --rm \
    --interactive \
    --init \
    --log-driver 'none' \
    --network 'none' \
    --pids-limit '512' \
    --memory '1g' \
    --memory-swap '1g' \
    --cpus '2' \
    --oom-score-adj '1000' \
    --cap-drop 'ALL' \
    --cap-add 'SYS_CHROOT' --cap-add 'SETUID' --cap-add 'SETGID' \
    --security-opt 'no-new-privileges' \
    --env 'HOME=/tmp' \
    --mount 'type=bind,source=/,target=/host,readonly,bind-propagation=rslave' \
    --mount 'type=tmpfs,target=/host/tmp,tmpfs-mode=1777,tmpfs-size=512m' \
    --mount 'type=tmpfs,target=/host/run,tmpfs-mode=0755,tmpfs-size=16m' \
    "${IMAGE}" \
    chroot \
        --userspec="${CALLEE_UID}:${CALLEE_GID}" \
        --groups="${CALLEE_GID}" \
        '/host' \
        '/bin/bash' -c "${COMMAND}"

#!/bin/bash
set -euo pipefail

# Sets up a fresh Debian 13 VM as the Forgejo runner. See nas/apps/runner.md.
# Usage: sudo bash runner-setup.sh [--no-beszel]
# Values can also come from the environment instead of the prompts:
#   sudo FORGEJO_RUNNER_UUID=... bash runner-setup.sh
#   FORGEJO_RUNNER_UUID, FORGEJO_RUNNER_TOKEN, BESZEL_KEY, BESZEL_TOKEN

FORGEJO_URL='https://git.lan.zanbaldwin.com/'
FORGEJO_GPG_KEY='EB114F5E6C0DC2BCDD183550A4B61A2DC5923710'
RUNNER_REPOSITORY='https://code.forgejo.org/forgejo/runner.git'
BESZEL_HUB_URL='https://stats.lan.zanbaldwin.com'
BESZEL_VERSION='0.21.2'

BESZEL='true'
for ARG in "$@"; do
    case "${ARG}" in
        --no-beszel) BESZEL='false' ;;
        *) echo >&2 "Usage: sudo bash $(basename "$0") [--no-beszel]"; exit 2 ;;
    esac
done

if [ "$(id -u)" -ne 0 ] || [ -z "${SUDO_USER:-}" ] || [ "${SUDO_USER}" = 'root' ]; then
    echo >&2 "Run this script with sudo from your own user: sudo bash $(basename "$0")"
    exit 2
fi

ADMIN_HOME="$(getent passwd "${SUDO_USER}" | cut -d: -f6)"
if [ ! -s "${ADMIN_HOME}/.ssh/authorized_keys" ]; then
    echo >&2 "${ADMIN_HOME}/.ssh/authorized_keys is empty. Run ssh-copy-id first, or you will be locked out."
    exit 1
fi

WORKDIR="$(mktemp -d)"
trap 'gpgconf --kill all >"/dev/null" 2>&1 || true; rm -rf "${WORKDIR}"' EXIT

# Reads a value from a file if the variable is empty.
load() {
    local NAME="$1" FILE="$2"
    if [ -z "${!NAME:-}" ] && [ -s "${FILE}" ]; then
        printf -v "${NAME}" '%s' "$(cat "${FILE}")"
    fi
}

# Prompts for a value if the variable is empty.
ask() {
    local NAME="$1" PROMPT="$2" SECRET="${3:-}"
    [ -z "${!NAME:-}" ] || return 0
    if [ -n "${SECRET}" ]; then
        read -rsp "${PROMPT}: " "${NAME?}"
        echo
    else
        read -rp "${PROMPT}: " "${NAME?}"
    fi
}

# Copy of toolbox/stable-version.sh: this script must run on its own.
function remote_stable_version {
    git -c 'versionsort.suffix=-' ls-remote --tags --sort='v:refname' "${1}" \
       | \grep -v '\^' \
       | \grep -P -e '\d+\.\d+' \
       | \grep -P -v 'alpha|ALPHA|beta|BETA|rc|RC|-' \
       | cut -d'/' -f3 \
       | sort --version-sort \
       | tail -n1
}

require() {
    if [ -z "${!1:-}" ]; then
        echo >&2 "$2 is required."
        exit 1
    fi
}

# Installs SOURCE at DEST only if the content is different.
# If DEST changes, sets the variable named FLAG to 'true'.
put_file() {
    local SOURCE="$1" DEST="$2" MODE="$3" OWNER="$4" FLAG="${5:-}"
    if [ -f "${DEST}" ] && cmp -s "${SOURCE}" "${DEST}"; then
        chmod "${MODE}" "${DEST}"
        chown "${OWNER}" "${DEST}"
        return 0
    fi
    install -m "${MODE}" -o "${OWNER%%:*}" -g "${OWNER##*:}" "${SOURCE}" "${DEST}"
    echo "Updated ${DEST}"
    if [ -n "${FLAG}" ]; then
        printf -v "${FLAG}" '%s' 'true'
    fi
}

if [ -z "${FORGEJO_RUNNER_UUID:-}" ] && [ -f '/etc/forgejo-runner/config.yaml' ]; then
    FORGEJO_RUNNER_UUID="$(sed -n "s/^ *uuid: '\(.*\)'$/\1/p" '/etc/forgejo-runner/config.yaml')"
fi
load FORGEJO_RUNNER_TOKEN '/etc/forgejo-runner/token'
ask FORGEJO_RUNNER_UUID 'Forgejo runner UUID'
ask FORGEJO_RUNNER_TOKEN 'Forgejo runner token' secret
require FORGEJO_RUNNER_UUID 'Forgejo runner UUID'
require FORGEJO_RUNNER_TOKEN 'Forgejo runner token'

if [ "${BESZEL}" = 'true' ]; then
    load BESZEL_KEY '/etc/beszel-agent/key'
    load BESZEL_TOKEN '/etc/beszel-agent/token'
    ask BESZEL_KEY 'Beszel public key (leave empty to skip Beszel)'
    if [ -n "${BESZEL_KEY}" ]; then
        ask BESZEL_TOKEN 'Beszel token' secret
        require BESZEL_TOKEN 'Beszel token'
    else
        BESZEL='false'
    fi
fi

SSH_CHANGED='false'
DOCKER_CHANGED='false'
CLEANUP_CHANGED='false'
RUNNER_CHANGED='false'
BESZEL_CHANGED='false'

echo '==> Packages'
export DEBIAN_FRONTEND='noninteractive'
apt-get update
apt-get install -y ca-certificates curl gnupg git openssh-server
apt-get upgrade -y

echo '==> SSH: key login only'
printf '%s\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin no' \
    > "${WORKDIR}/10-hardening.conf"
put_file "${WORKDIR}/10-hardening.conf" '/etc/ssh/sshd_config.d/10-hardening.conf' 0644 root:root SSH_CHANGED
sshd -t
if [ "${SSH_CHANGED}" = 'true' ]; then
    systemctl reload ssh
fi

echo '==> Docker'
install -m 0755 -d '/etc/apt/keyrings'
curl -fsSL 'https://download.docker.com/linux/debian/gpg' -o "${WORKDIR}/docker.asc"
put_file "${WORKDIR}/docker.asc" '/etc/apt/keyrings/docker.asc' 0644 root:root
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. '/etc/os-release' && echo "${VERSION_CODENAME}") stable" \
    > "${WORKDIR}/docker.list"
put_file "${WORKDIR}/docker.list" '/etc/apt/sources.list.d/docker.list' 0644 root:root
apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
printf '%s\n' '{"builder": {"gc": {"enabled": true, "defaultKeepStorage": "3GB"}}}' > "${WORKDIR}/daemon.json"
put_file "${WORKDIR}/daemon.json" '/etc/docker/daemon.json' 0644 root:root DOCKER_CHANGED
if [ "${DOCKER_CHANGED}" = 'true' ]; then
    systemctl restart docker
fi

echo '==> Disk cleanup'
cat > "${WORKDIR}/runner-cleanup" <<'EOF'
#!/bin/bash
set -euo pipefail

THRESHOLD=80
usage() { df --output=pcent '/var/lib/docker' | tail -n1 | tr -dc '0-9'; }

[ "$(usage)" -ge "${THRESHOLD}" ] || exit 0
echo "Disk at $(usage)%: removing unused Docker data older than 24h"
docker container prune -f --filter 'until=1h'
docker image prune -af --filter 'until=24h'
docker builder prune -af --filter 'until=24h'

[ "$(usage)" -ge "${THRESHOLD}" ] || exit 0
echo "Disk still at $(usage)%: removing all unused Docker data and old cache blobs"
docker image prune -af
docker builder prune -af
if [ -d '/home/runner/cache/cache' ]; then
    find '/home/runner/cache/cache' -type f -mtime +3 -delete
fi
EOF
put_file "${WORKDIR}/runner-cleanup" '/usr/local/sbin/runner-cleanup' 0755 root:root CLEANUP_CHANGED

cat > "${WORKDIR}/runner-cleanup.service" <<'EOF'
[Unit]
Description=Free disk space on the Forgejo runner when usage is high
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/runner-cleanup
EOF
put_file "${WORKDIR}/runner-cleanup.service" '/etc/systemd/system/runner-cleanup.service' 0644 root:root CLEANUP_CHANGED

cat > "${WORKDIR}/runner-cleanup.timer" <<'EOF'
[Unit]
Description=Check Forgejo runner disk usage every 15 minutes

[Timer]
OnCalendar=*:0/15
Persistent=true

[Install]
WantedBy=timers.target
EOF
put_file "${WORKDIR}/runner-cleanup.timer" '/etc/systemd/system/runner-cleanup.timer' 0644 root:root CLEANUP_CHANGED

echo '==> Forgejo runner'
ARCH="$(uname -m | sed 's/x86_64/amd64/;s/aarch64/arm64/')"
RUNNER_VERSION="$(remote_stable_version "${RUNNER_REPOSITORY}")"
RUNNER_VERSION="${RUNNER_VERSION#v}"
require RUNNER_VERSION 'Forgejo runner version'
RUNNER_URL="https://code.forgejo.org/forgejo/runner/releases/download/v${RUNNER_VERSION}/forgejo-runner-${RUNNER_VERSION}-linux-${ARCH}"
echo "Latest stable version: ${RUNNER_VERSION}"
curl -fsSL "${RUNNER_URL}" -o "${WORKDIR}/forgejo-runner"
curl -fsSL "${RUNNER_URL}.asc" -o "${WORKDIR}/forgejo-runner.asc"
export GNUPGHOME="${WORKDIR}/gnupg"
install -m 0700 -d "${GNUPGHOME}"
gpg --batch --keyserver 'hkps://keys.openpgp.org' --recv-keys "${FORGEJO_GPG_KEY}"
gpg --batch --verify "${WORKDIR}/forgejo-runner.asc" "${WORKDIR}/forgejo-runner"
put_file "${WORKDIR}/forgejo-runner" '/usr/local/bin/forgejo-runner' 0755 root:root RUNNER_CHANGED

id -u runner >'/dev/null' 2>&1 || useradd --create-home --shell '/bin/bash' runner
usermod -aG docker runner

install -d -o runner -g runner -m 0700 '/etc/forgejo-runner'
printf '%s' "${FORGEJO_RUNNER_TOKEN}" > "${WORKDIR}/runner-token"
put_file "${WORKDIR}/runner-token" '/etc/forgejo-runner/token' 0600 runner:runner RUNNER_CHANGED

cat > "${WORKDIR}/config.yaml" <<EOF
log:
  level: 'info'
runner:
  file: '/home/runner/.runner'
  capacity: 1
  timeout: '1h'
  labels:
    - 'ubuntu:docker://git.lan.zanbaldwin.com/actions/runner-images:ubuntu'
    - 'rust:docker://git.lan.zanbaldwin.com/actions/runner-images:rust'
cache:
  enabled: true
  dir: '/home/runner/cache'
container:
  # Mount the VM's Docker socket into each job. Jobs can build and push
  # images without Docker-in-Docker and without \`privileged: true\`.
  docker_host: 'automount'
  privileged: false
  force_pull: true
server:
  connections:
    forgejo:
      url: '${FORGEJO_URL}'
      uuid: '${FORGEJO_RUNNER_UUID}'
      token_url: 'file:/etc/forgejo-runner/token'
EOF
put_file "${WORKDIR}/config.yaml" '/etc/forgejo-runner/config.yaml' 0644 root:root RUNNER_CHANGED

cat > "${WORKDIR}/forgejo-runner.service" <<'EOF'
[Unit]
Description=Forgejo Runner
Documentation=https://forgejo.org/docs/latest/admin/actions/
After=docker.service network-online.target
Wants=network-online.target
Requires=docker.service

[Service]
ExecStart=/usr/local/bin/forgejo-runner daemon --config /etc/forgejo-runner/config.yaml
ExecReload=/bin/kill -s HUP $MAINPID
User=runner
WorkingDirectory=/home/runner
Restart=on-failure
RestartSec=10
TimeoutStopSec=infinity

[Install]
WantedBy=multi-user.target
EOF
put_file "${WORKDIR}/forgejo-runner.service" '/etc/systemd/system/forgejo-runner.service' 0644 root:root RUNNER_CHANGED

if [ "${BESZEL}" = 'true' ]; then
    echo '==> Beszel agent'
    BESZEL_URL="https://github.com/henrygd/beszel/releases/download/v${BESZEL_VERSION}"
    curl -fsSL "${BESZEL_URL}/beszel-agent_linux_amd64.tar.gz" -o "${WORKDIR}/beszel-agent_linux_amd64.tar.gz"
    curl -fsSL "${BESZEL_URL}/beszel_${BESZEL_VERSION}_checksums.txt" -o "${WORKDIR}/checksums.txt"
    (cd "${WORKDIR}" && sha256sum --check --ignore-missing 'checksums.txt')
    tar -xzf "${WORKDIR}/beszel-agent_linux_amd64.tar.gz" -C "${WORKDIR}" beszel-agent
    put_file "${WORKDIR}/beszel-agent" '/usr/local/bin/beszel-agent' 0755 root:root BESZEL_CHANGED

    id -u beszel >'/dev/null' 2>&1 || useradd --system --home-dir '/nonexistent' --shell '/usr/sbin/nologin' beszel

    install -d -o root -g beszel -m 0750 '/etc/beszel-agent'
    printf '%s' "${BESZEL_KEY}" > "${WORKDIR}/beszel-key"
    printf '%s' "${BESZEL_TOKEN}" > "${WORKDIR}/beszel-token"
    put_file "${WORKDIR}/beszel-key" '/etc/beszel-agent/key' 0640 root:beszel BESZEL_CHANGED
    put_file "${WORKDIR}/beszel-token" '/etc/beszel-agent/token' 0640 root:beszel BESZEL_CHANGED

    cat > "${WORKDIR}/beszel-agent.service" <<EOF
[Unit]
Description=Beszel Agent
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/beszel-agent
Environment="HUB_URL=${BESZEL_HUB_URL}"
Environment="KEY_FILE=/etc/beszel-agent/key"
Environment="TOKEN_FILE=/etc/beszel-agent/token"
Environment="DISABLE_SSH=true"
User=beszel
Group=beszel
SupplementaryGroups=docker
Restart=on-failure
RestartSec=5
StateDirectory=beszel-agent
KeyringMode=private
LockPersonality=yes
NoNewPrivileges=yes
ProtectClock=yes
ProtectHome=read-only
ProtectHostname=yes
ProtectKernelLogs=yes
ProtectSystem=strict
RemoveIPC=yes
RestrictSUIDSGID=true

[Install]
WantedBy=multi-user.target
EOF
    put_file "${WORKDIR}/beszel-agent.service" '/etc/systemd/system/beszel-agent.service' 0644 root:root BESZEL_CHANGED
else
    echo '==> Beszel agent: skipped. Run the script again to set it up.'
fi

# Restart a service only if its files changed, so a run does not stop a job for nothing.
apply_service() {
    local SERVICE="$1" CHANGED="$2"
    systemctl enable --quiet "${SERVICE}"
    if [ "${CHANGED}" = 'true' ]; then
        systemctl restart "${SERVICE}"
    else
        systemctl start "${SERVICE}"
    fi
}

echo '==> Services'
systemctl daemon-reload
SERVICES=('forgejo-runner' 'runner-cleanup.timer')
apply_service forgejo-runner "${RUNNER_CHANGED}"
apply_service runner-cleanup.timer "${CLEANUP_CHANGED}"
if [ "${BESZEL}" = 'true' ]; then
    SERVICES+=('beszel-agent')
    apply_service beszel-agent "${BESZEL_CHANGED}"
fi
systemctl --no-pager --lines=5 status "${SERVICES[@]}"

if [ -f "${HOME}/.cargo/env" ]; then
    # Just in case this script is being immediately after `rust.sh` without a reload.
    # shellcheck source="/dev/null"
    source "${HOME}/.cargo/env"
fi

TOOLBOX_DIRECTORY="$(dirname "$(readlink -f -- "$0")")"
. "${TOOLBOX_DIRECTORY}/stable-version.sh"

# Zellij Plugins
STATUS=0
TARGET="wasm32-wasip1"
rustup target add "${TARGET}"

mkdir -p "${HOME}/.local/share/zellij/plugins"
rm -rf /tmp/zellij-monocle /tmp/zellij-zjstatus /tmp/zellij-docker
git clone "https://github.com/imsnif/monocle.git" --branch "$(remote_stable_version "https://github.com/imsnif/monocle.git")" --depth=1 "/tmp/zellij-monocle" \
    && (cd "/tmp/zellij-monocle"; cargo build --target "${TARGET}" --release) \
    && cp "/tmp/zellij-monocle/target/${TARGET}/release/monocle.wasm" "${HOME}/.local/share/zellij/plugins/monocle.wasm" \
    && rm -rf "/tmp/zellij-monocle" \
    || STATUS=1
git clone "https://github.com/dj95/zjstatus.git" --branch "$(remote_stable_version "https://github.com/dj95/zjstatus.git")" --depth=1 "/tmp/zellij-zjstatus" \
    && (cd "/tmp/zellij-zjstatus"; cargo build --target "${TARGET}" --release) \
    && cp "/tmp/zellij-zjstatus/target/${TARGET}/release/zjstatus.wasm" "${HOME}/.local/share/zellij/plugins/zjstatus.wasm" \
    && rm -rf "/tmp/zellij-zjstatus" \
    || STATUS=1

# zj-docker pins its own toolchain, so the target must be added from inside the clone.
git clone "https://github.com/dj95/zj-docker.git" --branch "$(remote_stable_version "https://github.com/dj95/zj-docker.git")" --depth=1 "/tmp/zellij-docker" \
    && (cd "/tmp/zellij-docker"; rustup target add "${TARGET}" && cargo build --target "${TARGET}" --release) \
    && cp "/tmp/zellij-docker/target/${TARGET}/release/zj-docker.wasm" "${HOME}/.local/share/zellij/plugins/docker.wasm" \
    && rm -rf "/tmp/zellij-docker" \
    || STATUS=1

exit "${STATUS}"

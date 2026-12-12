#!/usr/bin/env bash
set -euo pipefail

# Usage: update-map-assets.sh
#
# Downloads the fonts (glyphs) and icons (sprites) that `apps/basemap/style.json`
# uses, so map clients never fetch them from GitHub. Run it once, and again when
# the style is regenerated with a newer `@protomaps/basemaps`.

export ASSETS_DIRECTORY="/mnt/fast/apps/dawarich/basemap"
export ASSETS_COMMIT="028c18f713baecad011301ff7a69acc39bcc2ae7"

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TEMP_DIR}"' EXIT

echo "Downloading protomaps/basemaps-assets at ${ASSETS_COMMIT}..."
mkdir -p "${TEMP_DIR}/source" "${TEMP_DIR}/assets/sprites"
curl -fsSL "https://codeload.github.com/protomaps/basemaps-assets/tar.gz/${ASSETS_COMMIT}" \
    | tar -xz -C "${TEMP_DIR}/source" --strip-components=1
cp -r "${TEMP_DIR}/source/fonts" "${TEMP_DIR}/assets/fonts"
cp -r "${TEMP_DIR}/source/sprites/v4" "${TEMP_DIR}/assets/sprites/v4"
chmod -R u=rwX,go=rX "${TEMP_DIR}/assets"

rm -rf "${ASSETS_DIRECTORY}.old"
if [[ -d "${ASSETS_DIRECTORY}" ]]; then
    mv "${ASSETS_DIRECTORY}" "${ASSETS_DIRECTORY}.old"
fi
mv "${TEMP_DIR}/assets" "${ASSETS_DIRECTORY}"
rm -rf "${ASSETS_DIRECTORY}.old"
echo "Map assets updated in \"${ASSETS_DIRECTORY}\"."

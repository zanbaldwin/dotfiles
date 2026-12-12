// Usage (from the `nas` directory):
//   npm install --prefix /tmp/basemaps '@protomaps/basemaps@5.7.2'
//   NODE_PATH=/tmp/basemaps/node_modules node scripts/generate-map-style.cjs > apps/basemap/style.json
//
// Writes a MapLibre style for the Protomaps tiles that the `basemap` service
// serves, with fonts and icons from `scripts/update-map-assets.sh`.

const { layers, namedFlavor } = require("@protomaps/basemaps");

const BASE_URL = process.argv[2] || "https://maps.lan.zanbaldwin.com";

const style = {
  version: 8,
  name: "Protomaps Light",
  glyphs: `${BASE_URL}/fonts/{fontstack}/{range}.pbf`,
  sprite: `${BASE_URL}/sprites/v4/light`,
  sources: {
    protomaps: {
      type: "vector",
      tiles: [`${BASE_URL}/{z}/{x}/{y}.mvt`],
      minzoom: 0,
      maxzoom: 15,
      attribution:
        '<a href="https://protomaps.com">Protomaps</a> © <a href="https://openstreetmap.org">OpenStreetMap</a>',
    },
  },
  layers: layers("protomaps", namedFlavor("light"), { lang: "en" }),
};

process.stdout.write(JSON.stringify(style, null, 2) + "\n");

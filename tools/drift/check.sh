#!/bin/zsh
# Checks that the website's demo (site/sim.js) still matches the app.
# Renders the real app's views offscreen from site/demo-data.json plus site/a8c/demo-data.json (demo mode: no network, no menu
# bar, no windows on screen, nothing written to the real app's data), renders the same scenes of
# the website demo in headless Chromium, and compares where every tagged part landed.
# Writes build/drift/report.html. Exits 1 when anything differs.
set -e
cd "${0:A:h}/../.."
OUT=build/drift
SCENES=(notifications note-open comments-open comments-full reply-open reader reader-post xposts later keys)
rm -rf $OUT && mkdir -p $OUT

swift build -q 2>/dev/null || swift build
BIN=$(swift build --show-bin-path)
# The demo as Automatticians see it: the public data plus the P2s in site/a8c/ (sim.js merges them the same way).
node -e '
const fs = require("fs"), d = require("./site/demo-data.json"), x = require("./site/a8c/demo-data.json");
for (const k of ["people", "sites", "posts", "feeds"]) Object.assign(d[k], x[k]);
const swap = Object.fromEntries(x.notes.map((n) => [n.id, n])); d.notes = d.notes.map((n) => swap[n.id] || n);
fs.writeFileSync(process.argv[1], JSON.stringify(d));' $OUT/demo-data.json
# One clock for both renders, so a time label can't change between them when the minute turns over.
export DISPATCH_NOW=$(date +%s)
DYLD_FRAMEWORK_PATH=$BIN DISPATCH_DEMO=$PWD/$OUT/demo-data.json DISPATCH_RENDER=$PWD/$OUT/app "$BIN/DispatchApp"

node tools/drift/measure.mjs "$PWD" $OUT/site $SCENES
node tools/drift/compare.mjs $OUT $SCENES

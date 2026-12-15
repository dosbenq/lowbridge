# Lane stage motion prototype

Concept prototype for the lane-level guidance screen (three.js, not app code).

- `./build.sh` bundles `src/main.js` into `dist/index.html` (one self-contained page).
- `node record-mac.js [fps] [scale]` records the 26 s loop on the local GPU to `out/` (needs `npx playwright install chromium` once).

#!/bin/sh
set -e
cd "$(dirname "$0")"
npx esbuild src/main.js --bundle --minify --format=iife --outfile=dist/bundle.js
node -e "const fs=require('fs');const t=fs.readFileSync('template.html','utf8');const b=fs.readFileSync('dist/bundle.js','utf8');fs.writeFileSync('dist/index.html',t.replace('/*BUNDLE*/',()=>b.replace(/<\/script/g,'<\\\\/script')))"

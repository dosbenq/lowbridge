// Records the lane-stage prototype on this machine's real GPU.
// Usage: node record-mac.js [fps=60] [scale=3]
const { chromium } = require('playwright');
const { execFileSync } = require('child_process');
const fs = require('fs'), path = require('path');
const ffmpeg = require('ffmpeg-static');
const FPS = +(process.argv[2] || 60), SCALE = +(process.argv[3] || 3), LOOP = 26;
(async () => {
  const out = path.join(__dirname, 'out'), frames = path.join(out, 'frames');
  fs.rmSync(frames, { recursive: true, force: true }); fs.mkdirSync(frames, { recursive: true });
  const b = await chromium.launch({ channel: process.env.PW_CHANNEL || 'chrome', args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist', '--enable-gpu-rasterization'] });
  const p = await b.newPage({ viewport: { width: 1100, height: 940 }, deviceScaleFactor: SCALE });
  const errs = []; p.on('pageerror', e => errs.push(e.message)); p.on('console', m => { if (m.type() === 'error') errs.push(m.text()); });
  await p.goto('file://' + path.join(__dirname, 'dist/index.html') + '?capture=1'); await p.waitForTimeout(2500);
  const gpu = await p.evaluate(() => { const gl = document.querySelector('canvas').getContext('webgl2'); const e = gl.getExtension('WEBGL_debug_renderer_info'); return e ? gl.getParameter(e.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER); });
  console.log('GPU renderer:', gpu);
  const el = p.locator('#screen'), N = LOOP * FPS, t0 = Date.now();
  for (let i = 0; i < N; i++) {
    await p.evaluate(t => window.__renderAt(t), i / FPS + 0.001);
    await el.screenshot({ path: path.join(frames, `f${String(i).padStart(5, '0')}.png`), type: 'png' });
    if (i % 120 === 0) console.log(`frame ${i}/${N}  ${((Date.now() - t0) / 1000).toFixed(0)} s`);
  }
  await b.close();
  const mp4 = path.join(out, `lane-stage-${FPS}fps.mp4`);
  execFileSync(ffmpeg, ['-y', '-framerate', String(FPS), '-i', path.join(frames, 'f%05d.png'), '-vf', 'crop=iw-mod(iw\\,2):ih-mod(ih\\,2)', '-c:v', 'libx264', '-preset', 'slow', '-crf', '15', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', mp4], { stdio: 'inherit' });
  console.log('wrote', mp4, (fs.statSync(mp4).size / 1e6).toFixed(1), 'MB');
  if (errs.length) console.log('page errors:\n' + errs.join('\n'));
})();

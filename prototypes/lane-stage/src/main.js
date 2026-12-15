import * as THREE from 'three';
import { EffectComposer } from 'three/examples/jsm/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/examples/jsm/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/examples/jsm/postprocessing/UnrealBloomPass.js';
import { OutputPass } from 'three/examples/jsm/postprocessing/OutputPass.js';
import { ShaderPass } from 'three/examples/jsm/postprocessing/ShaderPass.js';

// ---------- constants ----------
const LW = 3.6, R0 = 350, V = 26, LOOP = 26;
const laneX = k => -7.2 + LW * (k - 0.5);
const off = s => s < R0 ? 0 : 0.0042 * (s - R0) ** 2;
const ss = (a, b, x) => { const t = Math.min(1, Math.max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t); };
const lerp = (a, b, t) => a + (b - a) * t;

// ---------- renderer ----------
const host = document.getElementById('gl');
const renderer = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true });
renderer.setPixelRatio(Math.min(2, window.devicePixelRatio || 1));
renderer.toneMapping = THREE.ACESFilmicToneMapping;
renderer.toneMappingExposure = 1.05;
host.appendChild(renderer.domElement);
const scene = new THREE.Scene();
const SKY = new THREE.Color('#0b1220');
scene.background = SKY;
scene.fog = new THREE.FogExp2('#0c1424', 0.0042);
const camera = new THREE.PerspectiveCamera(52, 390 / 844, 0.5, 3000);
const composer = new EffectComposer(renderer, new THREE.WebGLRenderTarget(390, 844, { type: THREE.HalfFloatType, samples: 8 }));
composer.addPass(new RenderPass(scene, camera));
const bloom = new UnrealBloomPass(new THREE.Vector2(390, 844), 0.7, 0.5, 0.72);
composer.addPass(bloom);
const grade = new ShaderPass({ uniforms: { tDiffuse: { value: null }, uV: { value: 0.32 } },
  vertexShader: 'varying vec2 vUv; void main(){ vUv=uv; gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.); }',
  fragmentShader: 'uniform sampler2D tDiffuse; uniform float uV; varying vec2 vUv; void main(){ vec4 c=texture2D(tDiffuse,vUv); vec2 d=vUv-0.5; d.x*=0.62; float v=1.-uV*smoothstep(0.18,0.62,length(d)); c.rgb*=v; c.rgb=mix(c.rgb, c.rgb*vec3(0.97,1.0,1.06), 0.6); gl_FragColor=c; }' });
composer.addPass(grade);
composer.addPass(new OutputPass());

scene.add(new THREE.HemisphereLight('#6d86b8', '#0a0d14', 0.55));
const moon = new THREE.DirectionalLight('#9fb6e8', 0.6); moon.position.set(-60, 120, 40); scene.add(moon);

// sky gradient dome
{
  const g = new THREE.SphereGeometry(2000, 32, 16);
  const m = new THREE.ShaderMaterial({ side: THREE.BackSide, depthWrite: false, fog: false,
    uniforms: {},
    vertexShader: 'varying vec3 p; void main(){ p=position; gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.); }',
    fragmentShader: 'varying vec3 p; void main(){ float h=normalize(p).y; vec3 top=vec3(0.02,0.035,0.07); vec3 hor=vec3(0.09,0.12,0.2); vec3 glow=vec3(0.32,0.2,0.18); vec3 c=mix(hor,top,smoothstep(0.,0.35,h)); c+=glow*exp(-abs(h)*18.)*0.55; gl_FragColor=vec4(c,1.); }' });
  scene.add(new THREE.Mesh(g, m));
}

// ---------- geometry helpers ----------
// centerline: returns {x,z,tx,tz} (tangent) for parameter s
function line(cx) { // cx(s) gives lateral x; z = -s
  return s => { const e = 0.5, x = cx(s), x2 = cx(s + e); const tx = (x2 - x) / e, tz = -1, L = Math.hypot(tx, tz); return { x, z: -s, tx: tx / L, tz: tz / L }; };
}
function ribbon(c, s0, s1, l, r, y = 0, ds = 2, vScale = 1) {
  const pos = [], uv = [], idx = [];
  let i = 0;
  for (let s = s0; s <= s1 + 1e-6; s += ds, i++) {
    const p = c(s), nx = -p.tz, nz = p.tx; // right-hand normal (tangent forward is -z so right is +x)
    pos.push(p.x - nx * l, y, p.z - nz * l, p.x + nx * r, y, p.z + nz * r);
    uv.push(0, s * vScale, 1, s * vScale);
    if (i) { const a = (i - 1) * 2; idx.push(a, a + 1, a + 2, a + 1, a + 3, a + 2); }
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2));
  g.setIndex(idx); g.computeVertexNormals();
  return g;
}
// note: with forward -z, normal (-tz, tx) = (1,0) points +x. l is offset to the left (negative x) given as positive number.
const main = line(() => 0);
const ramp = line(s => laneX(4) + off(s));
const lane4 = line(s => laneX(4) + off(s));

// ---------- ground & road ----------
const ground = new THREE.Mesh(new THREE.PlaneGeometry(4000, 4000), new THREE.MeshStandardMaterial({ color: '#070a10', roughness: 1 }));
ground.rotation.x = -Math.PI / 2; ground.position.y = -0.05; scene.add(ground);

const grain = (() => { const c = document.createElement('canvas'); c.width = c.height = 256; const x = c.getContext('2d'); const im = x.createImageData(256, 256);
  let a = 11; const r = () => (a = (a * 16807) % 2147483647) / 2147483647;
  for (let i = 0; i < 256 * 256; i++) { const v = 150 + r() * 70 + (r() < 0.02 ? 40 : 0); im.data[i * 4] = im.data[i * 4 + 1] = im.data[i * 4 + 2] = Math.min(255, v); im.data[i * 4 + 3] = 255; }
  x.putImageData(im, 0, 0); const t = new THREE.CanvasTexture(c); t.wrapS = t.wrapT = THREE.RepeatWrapping; t.anisotropy = 8; return t; })();
const asphalt = new THREE.MeshStandardMaterial({ color: '#3a465c', roughness: 0.42, roughnessMap: grain, metalness: 0.15, map: grain, emissive: '#141c2b', emissiveIntensity: 1, side: THREE.DoubleSide });
grain.repeat.set(4, 0.25);
scene.add(new THREE.Mesh(ribbon(main, -80, R0 + 30, 7.8, 7.8), asphalt));
scene.add(new THREE.Mesh(ribbon(main, R0 + 30, 1800, 7.8, 4.2), asphalt));
scene.add(new THREE.Mesh(ribbon(ramp, R0 - 4, 900, 2.4, 2.6, 0.004), asphalt));

// city street grid beside the ramp (so the route never floats over black ground)
{
  const street = new THREE.MeshStandardMaterial({ color: '#2a3446', roughness: 0.6, emissive: '#111827', side: THREE.DoubleSide });
  for (let zs = 430; zs <= 1000; zs += 75) { const m = new THREE.Mesh(new THREE.PlaneGeometry(700, 9), street); m.rotation.x = -Math.PI / 2; m.position.set(380, -0.01, -zs); scene.add(m); }
  for (let xs = 70; xs <= 720; xs += 90) { const m = new THREE.Mesh(new THREE.PlaneGeometry(9, 600), street); m.rotation.x = -Math.PI / 2; m.position.set(xs, -0.01, -710); scene.add(m); }
}

// markings (one material, fades in with lane stage)
const markMat = new THREE.MeshBasicMaterial({ color: '#dfe6f0', transparent: true, opacity: 1, fog: true, side: THREE.DoubleSide });
const markGeos = [];
function solid(c, s0, s1, u) { markGeos.push(ribbon(c, s0, s1, -u + 0.11, u + 0.11, 0.02, 1)); }
function dashed(c, s0, s1, u) { for (let s = s0; s < s1; s += 12) markGeos.push(ribbon(c, s, s + 3, -u + 0.1, u + 0.1, 0.02, 1)); }
solid(main, -80, 1800, -7.2);
dashed(main, -80, 1800, -3.6);
dashed(main, -80, 1800, 0);
dashed(main, -80, R0 - 70, 3.6); solid(main, R0 - 70, 1800, 3.6);
solid(main, -80, R0, 7.2);
solid(ramp, R0, 900, 1.8);
solid(ramp, R0 + 30, 900, -1.8);
function merge(geos) {
  let n = 0; const P = [], I = [];
  for (const g of geos) { const p = g.attributes.position.array; for (const v of p) P.push(v); for (const k of g.index.array) I.push(k + n); n += p.length / 3; }
  const g = new THREE.BufferGeometry(); g.setAttribute('position', new THREE.Float32BufferAttribute(P, 3)); g.setIndex(I); return g;
}
const marks = new THREE.Mesh(merge(markGeos), markMat); scene.add(marks);

// gore chevrons (white hatch between main and ramp)
{
  const gs = [];
  for (let s = R0 + 6; s < R0 + 40; s += 5) {
    const xa = 3.6, xb = laneX(4) + off(s) - 1.8;
    if (xb - xa < 0.6) continue;
    const g = new THREE.BufferGeometry();
    const p = [xa, .021, -s, xa + .3, .021, -s, xb, .021, -(s + 3), xb - .3, .021, -(s + 3)];
    g.setAttribute('position', new THREE.Float32BufferAttribute(p, 3)); g.setIndex([0, 1, 2, 0, 2, 3]); gs.push(g);
  }
  scene.add(new THREE.Mesh(merge(gs), markMat));
}

// target-lane overlay with flowing chevrons
const tgtMat = new THREE.ShaderMaterial({
  transparent: true, depthWrite: false, blending: THREE.AdditiveBlending, fog: false, side: THREE.DoubleSide,
  uniforms: { uT: { value: 0 }, uA: { value: 0 }, uCar: { value: 0 } },
  vertexShader: 'varying vec2 vUv; void main(){ vUv=uv; gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.); }',
  fragmentShader: `varying vec2 vUv; uniform float uT,uA,uCar;
  void main(){
    float u=vUv.x, s=vUv.y;
    float edge=smoothstep(0.,0.08,u)*smoothstep(1.,0.92,u);
    float rim=smoothstep(0.1,0.0,u)+smoothstep(0.9,1.0,u);
    float v=s/5.0 - abs(u-0.5)*1.4 - uT*1.6;
    float chev=smoothstep(0.0,0.06,fract(v))*smoothstep(0.24,0.18,fract(v));
    float ahead=smoothstep(uCar-6.,uCar+4.,s)*smoothstep(uCar+520.,uCar+160.,s);
    vec3 blue=vec3(0.30,0.55,1.0);
    vec3 c=blue*(0.16*edge+0.38*rim)+vec3(0.35,0.6,1.0)*chev*0.34*edge;
    gl_FragColor=vec4(c*uA*ahead,1.0);
  }` });
scene.add(new THREE.Mesh(ribbon(lane4, -80, 900, 1.65, 1.65, 0.03, 1.5), tgtMat));

// cruise route ribbon (map style), fades out in lane stage
const routeMat = new THREE.ShaderMaterial({ transparent: true, depthWrite: false, side: THREE.DoubleSide, polygonOffset: true, polygonOffsetFactor: -4, polygonOffsetUnits: -4,
  uniforms: { uA: { value: 1 } },
  vertexShader: 'varying vec2 vUv; void main(){ vUv=uv; gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.); }',
  fragmentShader: `varying vec2 vUv; uniform float uA;
  void main(){
    float d=abs(vUv.x-0.5)*2.0; float w=fwidth(d)*1.2;
    float outer=1.0-smoothstep(1.0-w,1.0,d);
    float core=1.0-smoothstep(0.80-w,0.80,d);
    vec3 casing=vec3(0.06,0.16,0.42);
    vec3 fill=mix(vec3(0.05,0.22,0.85),vec3(0.12,0.36,1.0),1.0-d);
    vec3 c=mix(casing,fill,core);
    gl_FragColor=vec4(c,outer*uA);
  }` });
routeMat.renderOrder = 3;
const routeC = line(s => s < R0 - 120 ? -1.8 : s < R0 ? lerp(-1.8, laneX(4), ss(R0 - 120, R0, s)) : laneX(4) + off(s));
{ const rm = new THREE.Mesh(ribbon(routeC, -80, 900, 2.2, 2.2, 0.06, 1), routeMat); rm.renderOrder = 3; scene.add(rm); }

// light pools + streetlights
const lampMat = new THREE.MeshBasicMaterial({ color: new THREE.Color('#ffd9a0').multiplyScalar(4) });
const poleMat = new THREE.MeshStandardMaterial({ color: '#2a3140', roughness: 0.6 });
const poolTex = (() => { const c = document.createElement('canvas'); c.width = c.height = 128; const x = c.getContext('2d'); const g = x.createRadialGradient(64, 64, 0, 64, 64, 64); g.addColorStop(0, 'rgba(255,214,160,0.55)'); g.addColorStop(1, 'rgba(255,214,160,0)'); x.fillStyle = g; x.fillRect(0, 0, 128, 128); return new THREE.CanvasTexture(c); })();
const poolMat = new THREE.MeshBasicMaterial({ map: poolTex, transparent: true, depthWrite: false, blending: THREE.AdditiveBlending, opacity: 0.28 });
for (let s = 0; s < 1600; s += 55) {
  for (const side of [-1, 1]) {
    let x = side * 10.2, z = -s;
    if (side > 0 && s > R0 - 20) { if (s > R0 + 80) { x = laneX(4) + off(s) + 4.2; } else continue; }
    if (Math.abs(x) > 200) continue;
    const pole = new THREE.Mesh(new THREE.CylinderGeometry(0.12, 0.16, 10, 6), poleMat); pole.position.set(x, 5, z); scene.add(pole);
    const arm = new THREE.Mesh(new THREE.BoxGeometry(2.6, 0.12, 0.12), poleMat); arm.position.set(x - side * 1.3, 10, z); scene.add(arm);
    const head = new THREE.Mesh(new THREE.BoxGeometry(0.9, 0.18, 0.4), lampMat); head.position.set(x - side * 2.4, 9.9, z); scene.add(head);
    const pool = new THREE.Mesh(new THREE.PlaneGeometry(12, 12), poolMat); pool.rotation.x = -Math.PI / 2; pool.position.set(x - side * 3.4, 0.03, z); scene.add(pool);
  }
}

// wet-road reflection streaks: one per lamp head, stretched toward the viewer
{
  const c = document.createElement('canvas'); c.width = 64; c.height = 256; const x = c.getContext('2d');
  const g = x.createLinearGradient(0, 0, 0, 256); g.addColorStop(0, 'rgba(255,205,140,0)'); g.addColorStop(0.35, 'rgba(255,205,140,0.55)'); g.addColorStop(0.5, 'rgba(255,215,160,0.8)'); g.addColorStop(1, 'rgba(255,205,140,0)');
  x.fillStyle = g; x.fillRect(0, 0, 64, 256); const h = x.getImageData(0, 0, 64, 256);
  for (let j = 0; j < 256; j++) for (let i = 0; i < 64; i++) { const k = (j * 64 + i) * 4; const f = Math.exp(-(((i - 32) / 11) ** 2)); h.data[k + 3] *= f; }
  x.putImageData(h, 0, 0);
  const tex = new THREE.CanvasTexture(c);
  window.__streakTex = tex;
  const mat = new THREE.MeshBasicMaterial({ map: tex, transparent: true, depthWrite: false, blending: THREE.AdditiveBlending, opacity: 0.5 });
  for (let s = 0; s < 1600; s += 55) for (const side of [-1, 1]) {
    let xx = side * 10.2; if (side > 0 && s > R0 - 20) { if (s > R0 + 80) xx = laneX(4) + off(s) + 4.2; else continue; }
    if (Math.abs(xx) > 200) continue;
    const onRamp = side > 0 && s > R0; const sl = onRamp ? (off(s + 1) - off(s)) : 0; if (Math.abs(sl) > 0.25) continue;
    const m = new THREE.Mesh(new THREE.PlaneGeometry(1.1, 26), mat); m.rotation.order = 'YXZ'; m.rotation.set(-Math.PI / 2, -Math.atan(sl), 0); m.position.set(xx - side * 2.4 + sl * 9, 0.025, -s + 9); scene.add(m);
  }
}
// raised pavement markers (cat's eyes) on lane lines
{
  const geo = new THREE.BoxGeometry(0.16, 0.05, 0.12);
  const white = new THREE.MeshBasicMaterial({ color: new THREE.Color('#ffffff').multiplyScalar(2.2) });
  const amber = new THREE.MeshBasicMaterial({ color: new THREE.Color('#ffb347').multiplyScalar(2.2) });
  const pts = { w: [], a: [] };
  for (let s = -60; s < 1600; s += 24) { for (const u of [-3.6, 0, 3.6]) if (!(u === 3.6 && s > R0 - 70)) pts.w.push([u + 0.1, s + 6]); pts.a.push([-7.1, s]); }
  for (const [k, mat] of [['w', white], ['a', amber]]) { const im = new THREE.InstancedMesh(geo, mat, pts[k].length); const m4 = new THREE.Matrix4(); pts[k].forEach(([x, s], i) => { m4.makeTranslation(x, 0.03, -s); im.setMatrixAt(i, m4); }); scene.add(im); }
}

// city: instanced towers with lit windows
{
  const c = document.createElement('canvas'); c.width = 64; c.height = 256; const x = c.getContext('2d');
  x.fillStyle = '#0d121c'; x.fillRect(0, 0, 64, 256);
  for (let j = 0; j < 24; j++) for (let i = 0; i < 6; i++) if (Math.random() < 0.3) { x.fillStyle = Math.random() < 0.8 ? '#ffcf8a' : '#9cc6ff'; x.fillRect(i * 10.6 + 2, j * 10.6 + 2, 6.5, 5.5); }
  const tex = new THREE.CanvasTexture(c); tex.wrapS = tex.wrapT = THREE.RepeatWrapping; tex.colorSpace = THREE.SRGBColorSpace; tex.anisotropy = 8; tex.minFilter = THREE.LinearMipmapLinearFilter;
  const mat = new THREE.MeshStandardMaterial({ color: '#141a26', emissive: '#ffffff', emissiveMap: tex, emissiveIntensity: 0.9, roughness: 0.9 });
  const N = 260, box = new THREE.BoxGeometry(1, 1, 1); box.translate(0, 0.5, 0);
  const im = new THREE.InstancedMesh(box, mat, N); const m = new THREE.Matrix4(); let k = 0;
  const rnd = (a => () => (a = (a * 16807) % 2147483647) / 2147483647)(7);
  while (k < N) {
    const s = rnd() * 1700 - 100, side = rnd() < 0.5 ? -1 : 1, d = 45 + rnd() * 260;
    let xx = side * d; if (side > 0 && s > R0) xx += off(Math.min(s, 700));
    const w = 14 + rnd() * 26, h = 8 + rnd() ** 2 * 90, dp = 14 + rnd() * 26;
    m.compose(new THREE.Vector3(xx, 0, -s), new THREE.Quaternion(), new THREE.Vector3(w, h, dp)); im.setMatrixAt(k++, m);
  }
  scene.add(im);
}

// overhead gantry with sign texture
function signTexture() {
  const c = document.createElement('canvas'); c.width = 1024; c.height = 300; const x = c.getContext('2d');
  x.fillStyle = '#1d5d3a'; x.beginPath(); x.roundRect(4, 4, 1016, 292, 22); x.fill();
  x.strokeStyle = '#f2f5fa'; x.lineWidth = 6; x.beginPath(); x.roundRect(14, 14, 996, 272, 16); x.stroke();
  x.fillStyle = '#f2f5fa'; x.font = '600 54px Inter, Arial, sans-serif'; x.textAlign = 'center';
  x.fillText('NC-147 North', 380, 92); x.fillText('Chapel Hill St', 830, 92);
  x.lineWidth = 12; x.lineCap = 'round'; x.lineJoin = 'round';
  const lanes = [128, 384, 640, 896];
  lanes.forEach((cx, i) => {
    x.strokeStyle = i === 3 ? '#ffffff' : '#cfe0d6';
    x.beginPath();
    if (i < 3) { x.moveTo(cx, 240); x.lineTo(cx, 150); x.moveTo(cx - 26, 176); x.lineTo(cx, 148); x.lineTo(cx + 26, 176); }
    else { x.moveTo(cx - 20, 240); x.lineTo(cx - 20, 190); x.quadraticCurveTo(cx - 20, 150, cx + 30, 150); x.moveTo(cx + 8, 128); x.lineTo(cx + 32, 150); x.lineTo(cx + 8, 172); }
    x.stroke();
  });
  x.fillStyle = '#f4c430'; x.fillRect(800, 250, 190, 36); x.fillStyle = '#111'; x.font = '700 28px Inter, Arial, sans-serif'; x.fillText('EXIT ONLY', 895, 278);
  x.fillStyle = '#f2f5fa'; x.fillRect(860, 108, 110, 0); 
  const t = new THREE.CanvasTexture(c); t.colorSpace = THREE.SRGBColorSpace; t.anisotropy = 8; return t;
}
const gantry = new THREE.Group();
{
  const GS = R0 - 95;
  const post = new THREE.BoxGeometry(0.5, 9.5, 0.5);
  for (const x of [-9, 9]) { const p = new THREE.Mesh(post, poleMat); p.position.set(x, 4.75, -GS); gantry.add(p); }
  const beam = new THREE.Mesh(new THREE.BoxGeometry(18.5, 0.6, 0.6), poleMat); beam.position.set(0, 9.2, -GS); gantry.add(beam);
  const sign = new THREE.Mesh(new THREE.PlaneGeometry(14.8, 4.3), new THREE.MeshStandardMaterial({ map: signTexture(), emissive: '#ffffff', emissiveMap: null, emissiveIntensity: 0.0, roughness: 0.5 }));
  sign.material.emissiveMap = sign.material.map; sign.material.emissiveIntensity = 0.55;
  sign.position.set(0, 7.0, -GS + 0.35); gantry.add(sign);
  // gore exit sign
  const c = document.createElement('canvas'); c.width = 256; c.height = 160; const x = c.getContext('2d');
  x.fillStyle = '#1d5d3a'; x.beginPath(); x.roundRect(0, 0, 256, 160, 16); x.fill(); x.strokeStyle = '#fff'; x.lineWidth = 5; x.strokeRect(10, 10, 236, 140);
  x.fillStyle = '#fff'; x.font = '700 44px Inter, Arial'; x.textAlign = 'center'; x.fillText('EXIT', 128, 66); x.fillText('4A', 128, 120);
  const t = new THREE.CanvasTexture(c); t.colorSpace = THREE.SRGBColorSpace;
  const gs = new THREE.Mesh(new THREE.PlaneGeometry(2.6, 1.6), new THREE.MeshStandardMaterial({ map: t, emissive: '#fff', emissiveMap: t, emissiveIntensity: 0.6 }));
  const gx = 3.6 + (laneX(4) + off(R0 + 28) - 1.8 - 3.6) / 2;
  gs.position.set(gx, 2.6, -(R0 + 28)); gantry.add(gs);
  const gp = new THREE.Mesh(new THREE.CylinderGeometry(0.08, 0.08, 2, 6), poleMat); gp.position.set(gx, 1, -(R0 + 28)); gantry.add(gp);
}
scene.add(gantry);

// ---------- cars ----------
function makeCar(color) {
  const g = new THREE.Group();
  const body = new THREE.Mesh(new THREE.BoxGeometry(1.85, 0.75, 4.5), new THREE.MeshStandardMaterial({ color, roughness: 0.35, metalness: 0.6 })); body.position.y = 0.6; g.add(body);
  const cab = new THREE.Mesh(new THREE.BoxGeometry(1.6, 0.55, 2.3), new THREE.MeshStandardMaterial({ color: '#0d1118', roughness: 0.2, metalness: 0.8 })); cab.position.set(0, 1.2, 0.2); g.add(cab);
  const tl = new THREE.MeshBasicMaterial({ color: new THREE.Color('#ff2a3a').multiplyScalar(3) });
  for (const x of [-0.7, 0.7]) { const l = new THREE.Mesh(new THREE.BoxGeometry(0.42, 0.14, 0.06), tl); l.position.set(x, 0.78, 2.27); g.add(l); }
  const hl = new THREE.MeshBasicMaterial({ color: new THREE.Color('#fff4dd').multiplyScalar(3) });
  for (const x of [-0.7, 0.7]) { const l = new THREE.Mesh(new THREE.BoxGeometry(0.4, 0.12, 0.06), hl); l.position.set(x, 0.75, -2.27); g.add(l); }
  const rf = new THREE.Mesh(new THREE.PlaneGeometry(1.9, 6), new THREE.MeshBasicMaterial({ map: window.__streakTex, color: '#ff4050', transparent: true, depthWrite: false, blending: THREE.AdditiveBlending, opacity: 0.55 }));
  rf.rotation.x = -Math.PI / 2; rf.position.set(0, 0.03, 4.6); g.add(rf);
  return g;
}
const traffic = [
  { lane: 1, s0: 70, v: 23, c: '#5b6474' }, { lane: 1, s0: -60, v: 27.5, c: '#8a2f2f' },
  { lane: 2, s0: 92, v: 21.5, c: '#c9ced6' }, { lane: 3, s0: 38, v: 27.2, c: '#24324d' },
  { lane: 4, s0: 150, v: 23.5, c: '#6b5a3a', exits: true }, { lane: 3, s0: 300, v: 24, c: '#3a3f47' }, { lane: 2, s0: -40, v: 25, c: '#1f2633' },
].map(t => { const m = makeCar(t.c); scene.add(m); return { ...t, m }; });

// ---------- ego puck ----------
const ego = new THREE.Group();
{
  const sh = new THREE.Shape(); sh.moveTo(0, -2.4); sh.lineTo(1.35, 1.5); sh.lineTo(0, 0.75); sh.lineTo(-1.35, 1.5); sh.closePath();
  const geo = new THREE.ExtrudeGeometry(sh, { depth: 0.35, bevelEnabled: true, bevelSize: 0.08, bevelThickness: 0.08, bevelSegments: 2 });
  geo.rotateX(Math.PI / 2); geo.translate(0, 0.55, 0);
  const arrow = new THREE.Mesh(geo, new THREE.MeshStandardMaterial({ color: '#ffffff', emissive: '#ffffff', emissiveIntensity: 0.5, roughness: 0.4 }));
  ego.add(arrow);
  const edge = new THREE.Mesh(geo.clone().scale(1.12, 0.6, 1.12), new THREE.MeshBasicMaterial({ color: new THREE.Color('#4c8dff').multiplyScalar(1.6) }));
  edge.position.y = -0.18; ego.add(edge);
  const halo = new THREE.Mesh(new THREE.CircleGeometry(3.4, 48), new THREE.MeshBasicMaterial({ map: (() => { const c = document.createElement('canvas'); c.width = c.height = 128; const x = c.getContext('2d'); const g = x.createRadialGradient(64, 64, 10, 64, 64, 64); g.addColorStop(0, 'rgba(76,141,255,0.65)'); g.addColorStop(1, 'rgba(76,141,255,0)'); x.fillStyle = g; x.fillRect(0, 0, 128, 128); return new THREE.CanvasTexture(c); })(), transparent: true, depthWrite: false, blending: THREE.AdditiveBlending }));
  halo.rotation.x = -Math.PI / 2; halo.position.y = 0.06; ego.add(halo);
  ego.userData = { arrow, edge, halo };
}
scene.add(ego);
// uncertainty band
const bandMat = new THREE.ShaderMaterial({ transparent: true, depthWrite: false, blending: THREE.AdditiveBlending, uniforms: { uA: { value: 0 } },
  vertexShader: 'varying vec2 vUv; void main(){ vUv=uv; gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.); }',
  fragmentShader: 'varying vec2 vUv; uniform float uA; void main(){ float a=smoothstep(0.,0.3,vUv.x)*smoothstep(1.,0.7,vUv.x)*smoothstep(0.,0.3,vUv.y)*smoothstep(1.,0.7,vUv.y); gl_FragColor=vec4(vec3(0.75,0.82,0.95)*a*0.45*uA,1.); }' });
const band = new THREE.Mesh(new THREE.PlaneGeometry(11, 14), bandMat); band.rotation.x = -Math.PI / 2; band.position.y = 0.05; scene.add(band);

// amber move-over path
const pathMat = new THREE.ShaderMaterial({ transparent: true, depthWrite: false, side: THREE.DoubleSide, uniforms: { uT: { value: 0 }, uA: { value: 0 } },
  vertexShader: 'varying vec2 vUv; void main(){ vUv=uv; gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.); }',
  fragmentShader: 'varying vec2 vUv; uniform float uT,uA; void main(){ float d=step(0.45,fract(vUv.y*0.55-uT*1.2)); float e=smoothstep(0.,0.3,vUv.x)*smoothstep(1.,0.7,vUv.x); gl_FragColor=vec4(vec3(1.,0.71,0.28)*1.6,d*e*uA); }' });
const pathMesh = new THREE.Mesh(new THREE.BufferGeometry(), pathMat); scene.add(pathMesh);

// ---------- timeline ----------
const state = { unsure: false };
function egoAt(t) {
  const s = V * t;
  const k1 = ss(7.4, 9.0, t), k2 = ss(10.0, 11.6, t);
  let x = laneX(2) + (laneX(3) - laneX(2)) * k1 + (laneX(4) - laneX(3)) * k2;
  x += off(s);
  return { s, x, laneF: 2 + k1 + k2 };
}
function heading(t) { const a = egoAt(t), b = egoAt(t + 0.05); return Math.atan2(b.x - a.x, b.s - a.s); }
const stageMix = t => ss(4.0, 6.4, t) * (1 - ss(17.0, 19.4, t));
let last = { x: 0, z: 0 };

function frame(t) {
  const e = egoAt(t), h = heading(t), mix = stageMix(t);
  ego.position.set(e.x, 0, -e.s); ego.rotation.y = -h; ego.scale.setScalar(lerp(1.9, 1, mix));
  const unsure = state.unsure && mix > 0.5;
  ego.userData.arrow.material.opacity = unsure ? 0.45 : 1; ego.userData.arrow.material.transparent = true;
  bandMat.uniforms.uA.value = unsure ? 1 : 0; band.position.set(-1.8 + off(e.s) * 0, 0.05, -e.s - 1);
  // traffic
  for (const c of traffic) {
    const s = c.s0 + c.v * t; let x = laneX(c.lane); if (c.exits) x += off(s);
    const s2 = s + 0.5, x2 = laneX(c.lane) + (c.exits ? off(s2) : 0);
    c.m.position.set(x, 0, -s); c.m.rotation.y = -Math.atan2(x2 - x, 0.5);
    c.m.visible = !(c.exits ? false : false);
  }
  // overlays
  tgtMat.uniforms.uT.value = t; tgtMat.uniforms.uA.value = mix; tgtMat.uniforms.uCar.value = e.s;
  routeMat.uniforms.uA.value = 0.95 * (1 - mix);
  markMat.opacity = 0.35 + 0.65 * mix;
  gantry.visible = true;
  // move-over path
  const pA = ss(6.0, 6.8, t) * (1 - ss(11.2, 11.7, t)) * (unsure ? 0 : 1);
  pathMat.uniforms.uA.value = pA; pathMat.uniforms.uT.value = t;
  if (pA > 0) {
    const target = laneX(4), pts = [];
    for (let i = 0; i <= 30; i++) { const q = i / 30, s = e.s + 3 + q * 42; const x = e.x + (target - e.x) * (0.5 - 0.5 * Math.cos(Math.PI * Math.min(1, q * 1.15))); pts.push([x, s]); }
    const pos = [], uv = [], idx = [];
    pts.forEach(([x, s], i) => { const w = 0.32; pos.push(x - w, 0.07, -s, x + w, 0.07, -s); uv.push(0, s, 1, s); if (i) { const a = (i - 1) * 2; idx.push(a, a + 1, a + 2, a + 1, a + 3, a + 2); } });
    pathMesh.geometry.dispose(); const g = new THREE.BufferGeometry(); g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3)); g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2)); g.setIndex(idx); pathMesh.geometry = g;
  }
  // camera
  const fwd = new THREE.Vector3(Math.sin(h), 0, -Math.cos(h));
  const cruisePos = new THREE.Vector3(e.x - fwd.x * 95, 82, -e.s - fwd.z * 95), cruiseLook = new THREE.Vector3(e.x + fwd.x * 22, 0, -e.s + fwd.z * 22);
  const lanePos = new THREE.Vector3(e.x - fwd.x * 19, 8.2, -e.s - fwd.z * 19), laneLook = new THREE.Vector3(e.x + fwd.x * 34, 0, -e.s + fwd.z * 34);
  lanePos.x = lerp(lanePos.x, (lanePos.x + 1.8 * 0), 1);
  const cm = mix * mix * (3 - 2 * mix);
  camera.position.lerpVectors(cruisePos, lanePos, cm);
  const look = new THREE.Vector3().lerpVectors(cruiseLook, laneLook, cm);
  camera.lookAt(look);
  camera.fov = lerp(40, 54, cm); camera.near = lerp(6, 0.5, cm); camera.updateProjectionMatrix();
  bloom.strength = lerp(0.55, 0.75, cm);
  composer.render();
  ui(t, e, mix);
}

// ---------- UI ----------
const $ = id => document.getElementById(id);
function ui(t, e, mix) {
  const toRamp = R0 - e.s;
  let dist, instr, icon, badge = false;
  if (mix < 0.5 && t < 12) { const mi = Math.max(0.6, 2.4 - t * 0.45); dist = mi.toFixed(1) + ' mi'; instr = 'Stay on NC-147 North'; icon = 'up'; }
  else if (toRamp > -8 && t < 15) { const mi = Math.max(0, toRamp / 700); dist = mi < 0.1 ? Math.max(0, Math.round(toRamp * 3.28 / 50) * 50) + ' ft' : mi.toFixed(1) + ' mi'; instr = 'Take exit 4A toward Chapel Hill Street'; icon = 'exit'; badge = true; }
  else { dist = Math.max(0.1, 0.4 - (t - 15) * 0.03).toFixed(1) + ' mi'; instr = 'Turn left onto W Chapel Hill Street'; icon = 'left'; }
  $('dist').textContent = dist; $('instr').textContent = instr; $('badge').style.opacity = badge ? 1 : 0;
  for (const k of ['up', 'exit', 'left']) $('i-' + k).style.display = k === icon ? 'block' : 'none';
  // pill
  const lanesToGo = Math.max(0, Math.round(4 - e.laneF));
  const pill = $('pill'), unsure = state.unsure;
  let txt = '', cls = '';
  if (mix > 0.35 && t < 15.5) {
    if (unsure) { txt = 'Exit 4A uses the right lane'; cls = 'pill info'; }
    else if (lanesToGo > 0) { txt = `Move ${lanesToGo} lane${lanesToGo > 1 ? 's' : ''} right`; cls = 'pill act'; }
    else { txt = 'You’re in the exit lane'; cls = 'pill ok'; }
  }
  if (pill.dataset.t !== txt) { pill.dataset.t = txt; $('pilltxt').textContent = txt; pill.className = 'ov ' + cls + (txt ? ' show pop' : ''); setTimeout(() => pill.classList.remove('pop'), 260); }
  $('p-arrows').style.display = cls === 'pill act' || cls === 'pill info' ? 'block' : 'none';
  $('p-check').style.display = cls === 'pill ok' ? 'block' : 'none';
  // heads-up chip in cruise
  $('heads').style.opacity = mix < 0.2 && t < 5 ? 1 : 0;
  // ruler
  const r = $('ruler'); r.style.opacity = mix > 0.4 && t < 16 ? 1 : 0;
  r.style.maxWidth = mix > 0.4 && t < 16 ? '150px' : '0px';
  $('dot').style.left = `calc(${((Math.min(4, e.laneF) - 0.5) / 4) * 100}% - 6px)`;
  $('dot').style.opacity = unsure ? 0 : 1; $('uband').style.opacity = unsure ? 1 : 0;
  $('note').textContent = unsure && mix > 0.4 ? 'Your lane: not sure yet' : '';
  const min = Math.max(1, Math.round(9 - t * 0.2)); $('eta').textContent = min + ' min';
  $('etasub').textContent = (4.1 - t * 0.1).toFixed(1) + ' mi · 10:2' + (9 - Math.min(8, Math.floor(t / 4)));
  $('spd').textContent = Math.round(54 - 18 * ss(13.5, 17, t));
  $('lim').textContent = t < 14.5 ? '55' : '35';
  // phase list
  const ph = t < 4 ? 0 : t < 6.5 ? 1 : t < 12 ? 2 : t < 17 ? 3 : 4;
  document.querySelectorAll('#phases li').forEach((li, i) => li.classList.toggle('on', i === ph));
  $('scrub').value = t;
  $('fade').style.opacity = Math.max(1 - ss(0, 0.7, t), ss(LOOP - 0.7, LOOP, t));
}

// ---------- sizing & loop ----------
const phone = document.getElementById('phone'), wrap = document.getElementById('phonewrap');
function size() {
  const k = Math.min(wrap.clientWidth / 414, wrap.clientHeight / 868, 1.4);
  phone.style.transform = `scale(${k})`;
  wrap.style.setProperty('--k', k);
  renderer.setPixelRatio(Math.min(2.5, (window.devicePixelRatio || 1) * k));
  renderer.setSize(390, 844, false); composer.setPixelRatio(renderer.getPixelRatio()); composer.setSize(390, 844);
  camera.aspect = 390 / 844; camera.updateProjectionMatrix();
}
new ResizeObserver(size).observe(wrap); size();

let T = 0, playing = true, speed = 1, prev = performance.now();
const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
if (reduce) { playing = false; T = 9.5; }
const capture = new URLSearchParams(location.search).has('capture');
function loop(now) {
  const dt = Math.min(0.05, (now - prev) / 1000); prev = now;
  if (playing) T = (T + dt * speed) % LOOP;
  frame(T); requestAnimationFrame(loop);
}
window.__renderAt = t => { frame(t); };
window.__setUnsure = v => { state.unsure = v; };
if (!capture) requestAnimationFrame(loop); else frame(0.01);

$('play').onclick = () => { playing = !playing; $('play').textContent = playing ? 'Pause' : 'Play'; };
$('restart').onclick = () => { T = 0; playing = true; $('play').textContent = 'Pause'; };
$('scrub').oninput = ev => { T = +ev.target.value; playing = false; $('play').textContent = 'Play'; };
$('slow').onclick = () => { speed = speed === 1 ? 0.5 : 1; $('slow').textContent = speed === 1 ? 'Half speed' : 'Normal speed'; $('slow').setAttribute('aria-pressed', speed !== 1); };
$('conf').onclick = () => { state.unsure = !state.unsure; $('conf').textContent = state.unsure ? 'Lane: not sure' : 'Lane: known'; $('conf').setAttribute('aria-pressed', state.unsure); };
addEventListener('keydown', ev => { if (ev.key === ' ' && ev.target === document.body) { ev.preventDefault(); $('play').click(); } });

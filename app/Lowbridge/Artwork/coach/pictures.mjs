// Draws the pictures of the Beginner cards (CoachPicture in app/Guidance) into the app's asset catalog, one image per check
// with that check lit: `node pictures.mjs [preview.png]`. Needs Playwright with Chromium. No text but the sign's own words and the
// numbers, which match the list beside the picture.
import { createRequire } from 'node:module'
import { mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
const { chromium } = createRequire(import.meta.url)('playwright')

const SIZE = 124, SCALE = 3
const grass = '#59724f', road = '#3a4150', yellow = '#f2c230', amber = '#ffcb57', blue = '#3b82ff', red = '#d93a40', dim = '#a9b0bd'
const font = "font-family=\"Inter,'Helvetica Neue',Arial,sans-serif\""

const car = (x, y, a, c = amber) => `<g transform="translate(${x} ${y}) rotate(${a})"><rect x="-6.5" y="-12" width="13" height="24" rx="4.5" fill="${c}"/><rect x="-4.7" y="-5.5" width="9.4" height="5" rx="1.5" fill="#1b2130"/><rect x="-4.2" y="5" width="8.4" height="3.5" rx="1.2" fill="#1b2130"/></g>`
const you = (x, y, a = 0) => car(x, y, a, '#fff')
const person = (x, y, s = 1, c = amber) => `<g fill="${c}" transform="translate(${x} ${y}) scale(${s})"><circle cy="-8" r="3.6"/><path d="M-3.5-3.5h7L5.5 5l-2 .6L2 1.5 3 11H.6L0 5l-.6 6H-3L-2 1.5l-1.5 4-2-.6z"/></g>`
const disc = (x, y, n, on) => `<g opacity="${on ? 1 : .55}"><circle cx="${x}" cy="${y}" r="${on ? 11 : 9}" fill="${on ? red : amber}"/><text x="${x}" y="${y + 4.8}" text-anchor="middle" font-size="13.5" font-weight="800" ${font} fill="${on ? '#fff' : '#1f1302'}">${n}</text></g>`
const lit = (on, s, off = .5) => `<g opacity="${on ? 1 : off}">${s}</g>`
const zebra = (x, y, vertical, c) => Array.from({ length: 5 }, (_, i) => vertical ? `<rect x="${x}" y="${y + i * 7.6}" width="13" height="4.4" fill="${c}"/>` : `<rect x="${x + i * 7.6}" y="${y}" width="4.4" height="13" fill="${c}"/>`).join('')
const way = d => `<path d="${d}" fill="none" stroke="${blue}" stroke-width="7" stroke-linecap="round"/>`
const head = (x, y, a) => `<path transform="translate(${x} ${y}) rotate(${a})" d="M-9-5.5L0-15 9-5.5z" fill="${blue}"/>`
const arrow = (x, y, a) => `<path transform="translate(${x} ${y}) rotate(${a})" d="M0 6V-6m-5 5l5-6 5 6" fill="none" stroke="${amber}" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"/>`
const octagon = (x, y, s = 1) => `<path transform="translate(${x} ${y}) scale(${s})" d="M-3.7-9h7.4L9-3.7v7.4L3.7 9h-7.4L-9 3.700v-7.400z" fill="#c8102e" stroke="#fff" stroke-width="1.5"/>`
const ground = `<rect width="124" height="124" fill="${grass}"/>`
const cross = ground + `<path d="M42 0h40v124H42zM0 42h124v40H0z" fill="${road}"/><path d="M62 0v40M62 84v40M0 62h40M84 62h40" stroke="${yellow}" stroke-width="1.6"/>`
const tee = ground + `<path d="M42 62h40v62H42zM0 34h124v40H0z" fill="${road}"/><path d="M62 76v48M0 54h124" stroke="${yellow}" stroke-width="1.6"/>`

// a mirror and shoulder check: move from the lane at `x` to the right; `flip` draws it to the left, numbers kept readable
const shoulder = (k, flip) => {
  const X = x => flip ? 124 - x : x
  return `<g${flip ? ' transform="translate(124 0) scale(-1 1)"' : ''}>${ground}<path d="M8 0h108v124H8z" fill="${road}"/><path d="M44 0v124M80 0v124" stroke="#fff" stroke-width="2" stroke-dasharray="9 9"/>
   <path d="M70 60l42 62H70z" fill="${amber}" opacity="${k === 1 ? .95 : .22}"/>${way('M62 66V46Q63 34 78 28T98 16')}${head(98, 21, 12)}${you(62, 68)}<rect x="69" y="61" width="7" height="4.500" rx="2" fill="${k === 0 ? red : '#fff'}"/></g>${disc(X(87), 57, 1, k === 0)}${disc(X(90), 106, 2, k === 1)}`
}
const signs = (k, all) => {  // a stop sign on every arm, or on yours and the one across
  const own = octagon(94, 97, k === 0 ? 1.35 : 1), rest = octagon(30, 28) + (all ? octagon(28, 96) + octagon(96, 28) : '')
  const lines = `<path d="M64 86h18M42 38h18${all ? 'M38 64v18M86 42v18' : ''}" stroke="#fff" stroke-width="3.5"/>`
  return { base: cross + lines, own, rest }
}

const PICTURES = {
  rightTurn: k => cross + zebra(88, 44, 1, k === 0 ? '#fff' : dim) + way('M72 100V84q0-12 12-12h26') + head(105, 72, 90) + lit(k === 1, car(17, 72, 90) + arrow(38, 72, 90)) + lit(k === 0, person(94.5, 94), .55) + you(72, 106) + disc(110, 97, 1, k === 0) + disc(17, 95, 2, k === 1),
  leftTurn: k => cross + zebra(23, 44, 1, k === 1 ? '#fff' : dim) + way('M72 100V70q0-18-18-18H14') + head(19, 52, -90) + lit(k === 0, car(52, 17, 180) + arrow(52, 37, 180)) + lit(k === 1, person(29, 95), .55) + you(72, 106) + disc(30, 17, 1, k === 0) + disc(12, 98, 2, k === 1),
  endOfRoad: k => tee + zebra(23, 36, 1, k === 1 ? '#fff' : dim) + way('M72 100V62q0-18-18-18H14') + head(19, 44, -90) + lit(k === 0, car(14, 64, 90) + arrow(33, 64, 90) + car(110, 44, -90) + arrow(91, 44, -90)) + lit(k === 1, person(29, 90), .55) + you(72, 106) + disc(110, 21, 1, k === 0) + disc(12, 94, 2, k === 1),
  stopSign: k => { const s = signs(k, false); return s.base + s.own + s.rest + lit(k === 1, car(16, 72, 90) + arrow(35, 72, 90) + car(108, 52, -90) + arrow(89, 52, -90)) + you(72, 103) + disc(111, 80, 1, k === 0) + disc(16, 95, 2, k === 1) },
  allWay: k => { const s = signs(k, true); return s.base + s.own + s.rest + lit(k === 1, car(16, 72, 90) + car(108, 52, -90) + car(52, 21, 180)) + you(72, 103) + disc(113, 80, 1, k === 0) + disc(62, 62, 2, k === 1) },
  stopLook: k => { const s = signs(1, true), left = k !== 1; return s.base + s.own + s.rest + lit(left, car(16, 72, 90), .35) + lit(!left, car(108, 52, -90), .35) + you(72, 101)
    + (left ? `<path d="M60 98C46 96 36 91 30 81" fill="none" stroke="${amber}" stroke-width="4.500" stroke-linecap="round" stroke-dasharray=".1 7.500"/>` : `<path d="M84 96c8-4 14-16 18-29" fill="none" stroke="${amber}" stroke-width="4.500" stroke-linecap="round" stroke-dasharray=".1 7.500"/>`)
    + disc(left ? 16 : 108, left ? 52 : 74, k + 1, true) },
  circle: k => ground + `<path d="M46 78h32v46H46zM0 38h30v32H0zM94 38h30v32H94zM46 0h32v24H46z" fill="${road}"/><circle cx="62" cy="54" r="40" fill="${road}"/><circle cx="62" cy="54" r="15" fill="${grass}" stroke="${yellow}" stroke-width="1.6"/><path d="M62 98v26" stroke="${yellow}" stroke-width="1.6"/><path d="M63 92h15" stroke="#fff" stroke-width="3" stroke-dasharray="4 3"/>`
    + lit(k === 0, car(36, 62, 170) + `<path d="M43 76q8 8 20 8" fill="none" stroke="${amber}" stroke-width="3.5" stroke-linecap="round"/><path d="M59 78l7 6-7 6" fill="none" stroke="${amber}" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"/>`) + lit(k === 1, `<path transform="translate(97 101)" d="M-12-9h24L0 11z" fill="#fff" stroke="#c8102e" stroke-width="5" stroke-linejoin="round"/>`, .55) + you(71, 109) + disc(15, 54, 1, k === 0) + disc(113, 84, 2, k === 1),
  shoulderRight: k => shoulder(k, false),
  shoulderLeft: k => shoulder(k, true),
  tracks: k => { const ties = Array.from({ length: 13 }, (_, i) => `<rect x="${i * 10 - 1}" y="43" width="5" height="32" fill="#7a5a3c"/>`).join('')
    return ground + `<path d="M40 0h44v124H40z" fill="${road}"/><path d="M62 0v40M62 80v44" stroke="${yellow}" stroke-width="1.6"/>` + (k === 1 ? `<path d="M40 38h44v42H40z" fill="${red}" opacity=".55"/>` : '') + ties + `<path d="M0 50h124M0 68h124" stroke="#d5dbe4" stroke-width="3"/><path d="M62 90h22" stroke="#fff" stroke-width="3.5"/>`
      + lit(k === 0, arrow(19, 59, -90) + arrow(105, 59, 90), .3) + (k === 1 ? `<path d="M50 47l24 24M74 47L50 71" stroke="#fff" stroke-width="6" stroke-linecap="round"/>` : '') + you(73, 108)
      + `<g transform="translate(103 98)"><path d="M-12-9L12 9M12-9L-12 9" stroke="#111" stroke-width="8"/><path d="M-12-9L12 9M12-9L-12 9" stroke="#fff" stroke-width="5.500"/></g>` + (k === 0 ? disc(19, 84, 1, true) + disc(20, 24, 2, false) : disc(19, 84, 1, false) + disc(20, 24, 2, true)) },
  children: () => ground + `<path d="M42 0h40v124H42z" fill="${road}"/><path d="M62 0v124" stroke="${yellow}" stroke-width="1.6"/>` + zebra(43.5, 40, 0, '#fff') + person(22, 60, 1.5) + person(103, 62, 1.5) + person(98, 26, 1.15) + person(28, 24, 1.15) + you(72, 100),
  giveWay: k => cross + `<path d="M63 85h19" stroke="#fff" stroke-width="3" stroke-dasharray="4 3"/>` + lit(k === 0, `<path transform="translate(98 100)" d="M-14-11h28L0 13z" fill="#fff" stroke="#c8102e" stroke-width="6" stroke-linejoin="round"/>`, .55) + lit(k === 1, car(17, 72, 90) + arrow(38, 72, 90)) + you(72, 104) + disc(113, 76, 1, k === 0) + disc(17, 95, 2, k === 1),
  uTurn: k => cross + way('M72 98V66q0-10-10-10t-10 10v30') + head(52, 98, 180) + lit(k === 0, `<g transform="translate(101 98)"><rect x="-15" y="-17" width="30" height="34" rx="3" fill="#fff" stroke="#111" stroke-width="1.5"/><path d="M5 9V-2a5 5 0 00-10 0V3" fill="none" stroke="#111" stroke-width="3.400"/><path d="M-10 2h10l-5 7z" fill="#111"/><circle cy="0" r="13" fill="none" stroke="#c8102e" stroke-width="3"/><path d="M-9-9L9 9" stroke="#c8102e" stroke-width="3"/></g>`, .55) + lit(k === 1, car(52, 17, 180) + arrow(52, 37, 180)) + you(72, 108) + disc(113, 72, 1, k === 0) + disc(30, 17, 2, k === 1),
  noTurnOnRed: () => `<rect width="124" height="124" fill="#8d97a8"/><rect x="24" y="8" width="76" height="108" rx="7" fill="#fff" stroke="#111" stroke-width="3"/><g ${font} font-weight="900" font-size="23" text-anchor="middle" fill="#111"><text x="62" y="36">NO</text><text x="62" y="59">TURN</text><text x="62" y="82">ON</text></g><circle cx="62" cy="99" r="11" fill="#c8102e"/>`,
}
const STEPS = { stopLook: 3, children: 1, noTurnOnRed: 1 }  // the rest have two: as CoachPicture.steps

const svg = (p, k) => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${SIZE} ${SIZE}" width="${SIZE}" height="${SIZE}">${PICTURES[p](k)}</svg>`
const all = Object.keys(PICTURES).flatMap(p => Array.from({ length: STEPS[p] ?? 2 }, (_, k) => [p, k]))
const catalog = fileURLToPath(new URL('../../Lowbridge/Assets.xcassets/Coach/', import.meta.url)), json = o => JSON.stringify(o, null, 2) + '\n', info = { author: 'xcode', version: 1 }
rmSync(catalog, { recursive: true, force: true }); mkdirSync(catalog, { recursive: true }); writeFileSync(catalog + 'Contents.json', json({ info }))
const browser = await chromium.launch(), page = await browser.newPage({ viewport: { width: SIZE, height: SIZE }, deviceScaleFactor: SCALE })
for (const [p, k] of all) {
  await page.setContent(`<style>body{margin:0}svg{display:block}</style>${svg(p, k)}`)
  const name = `coach-${p}-${k}`, dir = `${catalog}${name}.imageset/`
  mkdirSync(dir); await page.screenshot({ path: `${dir}${name}.png` })
  writeFileSync(dir + 'Contents.json', json({ images: [{ filename: `${name}.png`, idiom: 'universal', scale: '3x' }], info }))
}
if (process.argv[2]) {
  await page.setViewportSize({ width: 860, height: 800 })
  await page.setContent(`<style>body{margin:8px;display:flex;flex-wrap:wrap;gap:12px;font:12px sans-serif}svg{border-radius:16px}</style>` + all.map(([p, k]) => `<div>${svg(p, k)}<br>${p} ${k}</div>`).join(''))
  await page.screenshot({ path: process.argv[2] })
}
await browser.close()

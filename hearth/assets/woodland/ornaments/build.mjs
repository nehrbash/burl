// Regenerates the bar and dashboard ornaments as SVG, rasterised by rsvg-convert at a
// size that stays sharp on a scaled output. Usage: node build.mjs
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, "..");
const Branch = new Function(
  readFileSync(join(here, "branch-geometry.js"), "utf8") + "\nreturn { gnarled };")();

const bark = { edge: "#2f2117", shaded: "#4a3425", lit: "#6b5040" };
const parchment = "#d9c391";
const brass = "#c7ae7b";

// As much of a 2D canvas as the ornaments use, collecting SVG.
class Canvas {
  constructor(width, height) {
    Object.assign(this, { width, height, body: [], defs: [], stack: [],
      m: [1, 1, 0, 0], globalAlpha: 1, lineCap: "butt" });
    this.beginPath();
  }
  at(x, y) {
    const [sx, sy, dx, dy] = this.m;
    return `${(x * sx + dx).toFixed(3)} ${(y * sy + dy).toFixed(3)}`;
  }
  save() { this.stack.push([this.m, this.globalAlpha, this.lineCap]); }
  restore() { [this.m, this.globalAlpha, this.lineCap] = this.stack.pop(); }
  scale(x, y) { const [a, b, c, d] = this.m; this.m = [a * x, b * y, c, d]; }
  translate(x, y) { const [a, b, c, d] = this.m; this.m = [a, b, c + a * x, d + b * y]; }
  beginPath() { this.d = ""; }
  moveTo(x, y) { this.d += `M${this.at(x, y)}`; }
  lineTo(x, y) { this.d += `L${this.at(x, y)}`; }
  quadraticCurveTo(a, b, x, y) { this.d += `Q${this.at(a, b)} ${this.at(x, y)}`; }
  bezierCurveTo(a, b, c, d, x, y) {
    this.d += `C${this.at(a, b)} ${this.at(c, d)} ${this.at(x, y)}`;
  }
  arc(x, y, r, from, to) {
    const n = 48;
    for (let i = 0; i <= n; ++i) {
      const a = from + (to - from) * i / n;
      this[i ? "lineTo" : "moveTo"](x + r * Math.cos(a), y + r * Math.sin(a));
    }
  }
  closePath() { this.d += "Z"; }
  createLinearGradient(x1, y1, x2, y2) {
    const stops = [], ends = [this.at(x1, y1).split(" "), this.at(x2, y2).split(" ")];
    return { stops, ends, addColorStop: (at, colour) => stops.push([at, colour]) };
  }
  paint(style) {
    if (typeof style === "string") return style;
    const id = `g${this.defs.length}`, [[x1, y1], [x2, y2]] = style.ends;
    this.defs.push(`<linearGradient id="${id}" gradientUnits="userSpaceOnUse" x1="${x1}" y1="${y1}"
 x2="${x2}" y2="${y2}">${style.stops.map(([at, c]) =>
      `<stop offset="${at}" stop-color="${c}"/>`).join("")}</linearGradient>`);
    return `url(#${id})`;
  }
  fill() {
    this.body.push(`<path d="${this.d}" fill="${this.paint(this.fillStyle)}"
 opacity="${this.globalAlpha}"/>`);
  }
  stroke() {
    const width = this.lineWidth * Math.sqrt(this.m[0] * this.m[1]);
    this.body.push(`<path d="${this.d}" fill="none" stroke="${this.strokeStyle}"
 stroke-width="${width.toFixed(4)}" stroke-linecap="${this.lineCap}" stroke-linejoin="round"
 opacity="${this.globalAlpha}"/>`);
  }
  write(name, times) {
    const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${this.width}" height="${this.height}"
 viewBox="0 0 ${this.width} ${this.height}"><defs>${this.defs.join("")}</defs>${this.body.join("")}</svg>`;
    execFileSync("rsvg-convert", ["-z", String(times), "-o", join(out, name)], { input: svg });
  }
}

function cradle(w, h, selected) {
  const c = new Canvas(w, h);
  c.save();
  c.scale(w, h);
  for (const side of [-1, 1]) {
    const limb = [0.5, 1, 0.5 + side * 0.12, 0.80, 0.5 + side * 0.48, 0.94, 0.5 + side * 0.44, 0.51];
    const tip = [0.5 + side * 0.44, 0.51, 0.5 + side * 0.42, 0.32, 0.5 + side * 0.48, 0.19,
      0.5 + side * 0.25, 0.06];
    Branch.gnarled(c, limb, 0.11, 1, side + 17, bark.edge, bark.shaded, bark.lit, 1, {});
    Branch.gnarled(c, tip, 0.055, 1, side + 29, bark.edge, bark.shaded, bark.lit, 2, {});
  }
  c.restore();
  c.lineCap = "round";
  c.strokeStyle = parchment;
  c.globalAlpha = selected ? 0.95 : 0.52;
  c.lineWidth = selected ? 1.5 : 1;
  c.beginPath();
  for (const side of [-1, 1]) {
    c.moveTo(w * (0.5 + side * 0.13), h * 0.88);
    c.bezierCurveTo(w * (0.5 + side * 0.39), h * 0.84, w * (0.5 + side * 0.44), h * 0.68,
      w * (0.5 + side * 0.44), h * 0.5);
    c.moveTo(w * (0.5 + side * 0.43), h * 0.42);
    c.lineTo(w * (0.5 + side * 0.39), h * 0.32);
  }
  c.stroke();
  c.globalAlpha = 1;
  c.fillStyle = selected ? parchment : brass;
  diamond(c, w * 0.5, h * 0.92, 4, h * 0.06);
  c.fill();
  return c;
}

function diamond(c, x, y, dx, dy) {
  c.beginPath();
  c.moveTo(x, y - dy); c.lineTo(x + dx, y); c.lineTo(x, y + dy); c.lineTo(x - dx, y);
  c.closePath();
}

function outline(c, x, y, w, h, r) {
  c.beginPath();
  c.moveTo(x + r, y);
  c.lineTo(x + w - r, y); c.quadraticCurveTo(x + w, y, x + w, y + r);
  c.lineTo(x + w, y + h - r); c.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  c.lineTo(x + r, y + h); c.quadraticCurveTo(x, y + h, x, y + h - r);
  c.lineTo(x, y + r); c.quadraticCurveTo(x, y, x + r, y);
  c.closePath();
}

function raster(name, width, height, body) {
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}"
 viewBox="0 0 ${width} ${height}">${body}</svg>`;
  execFileSync("rsvg-convert", ["-z", "2", "-o", join(out, name)], { input: svg });
}

const box = (x, y, w, h, r) => `x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}"`;

// Shade cast from above into a WxH opening at (X, Y).
const castShade = (x, y, w, h, r, reach) => `
 <clipPath id="opening"><rect ${box(x, y, w, h, r)}/></clipPath>
 <filter id="soft" x="-50%" y="-50%" width="200%" height="200%">
  <feGaussianBlur stdDeviation="${reach * 0.7}"/></filter>
 <g clip-path="url(#opening)"><rect ${box(x - reach * 1.5, y - reach * 0.6, w + reach * 3,
    h + reach * 3, r + reach)} fill="none" stroke="#000" stroke-opacity="0.95"
  stroke-width="${reach * 3}" filter="url(#soft)"/></g>`;

// The clear margin around a hollow, which the rim's light spills into.
const MARGIN = 4;

// An opening cut into the trunk: grain shows through its floor, light catches its lower lip.
function hollow(name, w, h, r, { inlay = brass, alpha = 0.3, width = 0.8, extra = "" } = {}) {
  const m = MARGIN;
  raster(name, w + 2 * m, h + 2 * m, `
 <linearGradient id="floor" x1="0" y1="0" x2="0" y2="1">
  <stop offset="0" stop-color="#050302" stop-opacity="0.86"/>
  <stop offset="1" stop-color="#1c1009" stop-opacity="0.62"/></linearGradient>
 <linearGradient id="lip" x1="0" y1="0" x2="0" y2="1">
  <stop offset="0" stop-color="#000" stop-opacity="0.75"/>
  <stop offset="0.45" stop-color="#6b4a30" stop-opacity="0.25"/>
  <stop offset="1" stop-color="#c08f5e" stop-opacity="0.75"/></linearGradient>
 <filter id="worn" x="-20%" y="-20%" width="140%" height="140%">
  <feGaussianBlur stdDeviation="0.55"/></filter>
 <rect ${box(m - 0.5, m - 0.4, w + 1, h + 1.2, r + 0.5)} fill="none" stroke="url(#lip)"
  stroke-width="1.5" filter="url(#worn)"/>
 <rect ${box(m, m, w, h, r)} fill="url(#floor)"/>
 ${castShade(m, m, w, h, r, 2)}
 <rect ${box(m + 2.2, m + 2.2, w - 4.4, h - 4.4, r - 2.2)} fill="none" stroke="${inlay}"
  stroke-opacity="${alpha}" stroke-width="${width}"/>${extra}`);
}

// The ebony inlay under the bar's controls: 40px ends with tracery round a 20px middle
// that is the same on every line, so it stretches to any height.
function ebonyPanel() {
  let grain = "";
  for (let i = 0; i < 44; ++i) {
    const light = (i * 7919 % 13) / 13;
    grain += `<rect x="${8 + i}" y="4" width="1" height="92" fill="${light > 0.5 ? "#6b5040" : "#000"}"
 fill-opacity="${(0.05 + 0.13 * Math.abs(light - 0.5)).toFixed(3)}"/>`;
  }
  const end = `<path d="M32 11C24 11 22 16 17 15C12 14 12 22 12 32V50M32 11C40 11 42 16 47 15C52 14 52 22 52 32V50"
  stroke-opacity="0.75"/><path d="M24 13.5C21 20 16 19 16.5 26M40 13.5C43 20 48 19 47.5 26" stroke-opacity="0.5"/>
 <path d="M32 7.5L35 11L32 14.5L29 11Z" fill="${brass}" stroke="none"/>`;
  raster("ebony-panel.png", 60, 100, `
 <linearGradient id="lip" x1="0" y1="0" x2="0" y2="1">
  <stop offset="0" stop-color="#000" stop-opacity="0.8"/>
  <stop offset="0.36" stop-color="#6b4a30" stop-opacity="0.35"/>
  <stop offset="0.64" stop-color="#6b4a30" stop-opacity="0.35"/>
  <stop offset="1" stop-color="#c08f5e" stop-opacity="0.75"/></linearGradient>
 <filter id="worn" x="-20%" y="-20%" width="140%" height="140%">
  <feGaussianBlur stdDeviation="0.55"/></filter>
 <clipPath id="panel"><rect ${box(7, 4, 46, 92, 9)}/></clipPath>
 <rect ${box(6.5, 3.6, 47, 93.2, 9.5)} fill="none" stroke="url(#lip)" stroke-width="1.5" filter="url(#worn)"/>
 <g clip-path="url(#panel)"><rect x="7" y="4" width="46" height="92" fill="#15100d"/>${grain}</g>
 ${castShade(7, 4, 46, 92, 9, 2)}
 <g fill="none" stroke="${brass}" stroke-width="0.9" transform="matrix(0.9 0 0 1 1.2 0)">${end}
  <g transform="matrix(1 0 0 -1 0 100)">${end}</g></g>`);
}

// Laid over a sunken card: the niche's shade falls on it.
function cardEdge() {
  raster("card-edge.png", 34, 51, `${castShade(0, 0, 34, 51, 3, 1.6)}
 <rect ${box(0.5, 0.5, 33, 50, 3)} fill="none" stroke="${brass}" stroke-opacity="0.4"/>`);
}

function cardShadow() {
  raster("card-shadow.png", 64, 90, `<filter id="soft" x="-50%" y="-50%" width="200%" height="200%">
 <feGaussianBlur stdDeviation="3.5"/></filter>
 <rect ${box(9, 12, 46, 68, 5)} fill="#000" fill-opacity="0.95" filter="url(#soft)"/>`);
}

// A 44x66 card's gold frame, with scrollwork in the 6px around it.
function cardFrame() {
  const c = new Canvas(56, 78), gold = "#ecd596";
  outline(c, 6, 6, 44, 66, 4);
  Object.assign(c, { strokeStyle: "#1a120c", lineWidth: 4 });
  c.stroke();
  Object.assign(c, { strokeStyle: gold, lineWidth: 1.6 });
  c.stroke();
  Object.assign(c, { lineCap: "round", lineWidth: 0.8, globalAlpha: 0.6 });
  c.beginPath();
  for (const sx of [-1, 1]) for (const sy of [-1, 1]) {
    const at = (x, y) => [28 + sx * x, 39 + sy * y];
    c.moveTo(...at(4, 36));
    c.bezierCurveTo(...at(10, 38.5), ...at(15, 34.5), ...at(20, 36));
    c.bezierCurveTo(...at(25, 37.5), ...at(27, 34), ...at(25, 29));
    c.bezierCurveTo(...at(24, 25), ...at(26.5, 20), ...at(25, 14));
  }
  c.stroke();
  c.globalAlpha = 1;
  c.fillStyle = gold;
  for (const [x, y, dx, dy] of [[28, 3, 2.5, 3], [28, 75, 2.5, 3], [3, 39, 2, 4], [53, 39, 2, 4]]) {
    diamond(c, x, y, dx, dy); c.fill();
  }
  return c;
}

function disc(c, x, y, r, style) {
  c.beginPath(); c.arc(x, y, r, 0, 2 * Math.PI); c.closePath();
  c.fillStyle = style; c.fill();
}

function ring(c, x, y, r, colour, alpha, width = 1, from = 0, to = 2 * Math.PI) {
  c.beginPath(); c.arc(x, y, r, from, to);
  c.save();
  Object.assign(c, { strokeStyle: colour, globalAlpha: alpha, lineWidth: width });
  c.stroke();
  c.restore();
}

function socket(c, x, y, d) {
  const r = d / 2, cx = x + r, cy = y + r;
  disc(c, cx, cy + 1, r, bark.lit);
  disc(c, cx, cy, r, "#281b12");
  ring(c, cx, cy, r - 0.5, "#19120d", 1);
  const hollow = c.createLinearGradient(cx, cy - r + 2, cx, cy + r - 2);
  hollow.addColorStop(0, "#17130f");
  hollow.addColorStop(0.4, "#30251b");
  hollow.addColorStop(1, "#4c3825");
  disc(c, cx, cy, r - 2, hollow);
  ring(c, cx, cy, r - 2.5, parchment, 0.25);
  return c;
}

function eye() {
  const c = new Canvas(30, 19);
  c.translate(15, 9.5);
  Object.assign(c, { fillStyle: bark.edge, strokeStyle: parchment, lineWidth: 1 });
  c.beginPath();
  c.moveTo(-12, 0);
  c.quadraticCurveTo(0, -10, 12, 0);
  c.quadraticCurveTo(0, 10, -12, 0);
  c.closePath(); c.fill(); c.stroke();
  ring(c, 0, 0, 3.5, parchment, 1);
  c.fillStyle = parchment;
  diamond(c, 0, 0, 1.5, 2.5); c.fill();
  c.beginPath();
  for (const side of [-1, 1]) {
    c.moveTo(0, side * 6); c.lineTo(0, side * 9);
    c.moveTo(-7, side * 5); c.lineTo(-9, side * 7);
    c.moveTo(7, side * 5); c.lineTo(9, side * 7);
  }
  c.stroke();
  return c;
}

const amethyst = "#bea9de";
// Twelve notches inside the active seal's ring.
const notches = Array.from({ length: 12 }, (_, i) => {
  const [x, y] = [Math.cos(i * Math.PI / 6), Math.sin(i * Math.PI / 6)], c = MARGIN + 20;
  return `M${c + 16.4 * x} ${c + 16.4 * y}L${c + 14.4 * x} ${c + 14.4 * y}`;
}).join("");

for (const [name, selected] of [["idle", false], ["selected", true]]) {
  cradle(135, 140, selected).write(`tree/cradle-${name}.png`, 2);
}
cardEdge();
cardShadow();
timerRings();
cardFrame().write("card-frame.png", 2);
eye().write("focused-eye.png", 2);
// The clear margin keeps the rim whole: the renderer does not sample an image to its edge.
socket(new Canvas(36, 36), 2, 2, 32).write("socket.png", 2);
hollow("special-seal-idle.png", 40, 40, 20);
hollow("special-seal-active.png", 40, 40, 20, { inlay: amethyst, alpha: 1, width: 1.6,
  extra: `<path d="${notches}" stroke="${amethyst}" stroke-opacity="0.8" fill="none"/>` });
hollow("card-niche.png", 38, 55, 5, { alpha: 0 });
ebonyPanel();
raster("divider.png", 44, 8, `<path d="M3 4H16M28 4H41" stroke="${brass}" stroke-opacity="0.55"/>
 <path d="M22 1L25 4L22 7L19 4Z" fill="${brass}"/>`);
for (const name of ["slack", "discord"]) {
  execFileSync("rsvg-convert", ["-w", "60", "-h", "60", "-o", join(out, `tray/${name}.png`),
    join(out, `tray/${name}.svg`)]);
}
// The focus timer's groove, filled clockwise by the time left: 25 steps for work over 25 for a break.
function timerRings() {
  const RING_CELL = 36, RING_STEPS = 24;
  let body = "";
  for (const [row, ink] of [[0, brass], [1, "#86bdb1"]]) for (let step = 0; step <= RING_STEPS; ++step) {
    const x = (step + 0.5) * RING_CELL, y = (row + 0.5) * RING_CELL, r = 13, around = 2 * Math.PI * r;
    const circle = `fill="none" cx="${x}"`;
    body += `<circle ${circle} cy="${y + 0.8}" r="${r}" stroke="#c08f5e" stroke-opacity="0.35" stroke-width="3.4"/>
 <circle ${circle} cy="${y}" r="${r}" stroke="#0b0705" stroke-width="3.2"/>`;
    if (step) body += `<circle ${circle} cy="${y}" r="${r}" stroke="${ink}" stroke-width="2"
 stroke-dasharray="${around * step / RING_STEPS} ${around}" transform="rotate(-90 ${x} ${y})"/>`;
  }
  raster("timer-rings.png", RING_CELL * (RING_STEPS + 1), RING_CELL * 2, body);
}


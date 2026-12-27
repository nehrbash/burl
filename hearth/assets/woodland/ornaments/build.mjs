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
const mountInk = "#d3bc89";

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

function mount(c, x0, y0, width, height, selected, corners = true) {
  c.save();
  c.translate(x0, y0);
  c.strokeStyle = mountInk;
  c.globalAlpha = selected ? 0.9 : 0.48;
  c.lineWidth = 1;
  const cx = width / 2;
  c.beginPath();
  for (const side of [-1, 1]) {
    const y = side < 0 ? 3 : height - 3;
    c.moveTo(cx - 10, y - side * 2);
    c.quadraticCurveTo(cx - 5, y + side * 4, cx, y);
    c.quadraticCurveTo(cx + 5, y + side * 4, cx + 10, y - side * 2);
    c.moveTo(cx, y - 3); c.lineTo(cx + 3, y); c.lineTo(cx, y + 3); c.lineTo(cx - 3, y);
    c.closePath();
  }
  const length = Math.min(9, height * 0.18);
  for (const x of corners ? [2, width - 2] : []) {
    const direction = x < cx ? 1 : -1;
    for (const y of [7, height - 7]) {
      const down = y < height / 2 ? 1 : -1;
      c.moveTo(x + direction * 5, y); c.lineTo(x, y); c.lineTo(x, y + down * length);
    }
  }
  c.stroke();
  c.globalAlpha = 1;
  if (selected) {
    c.fillStyle = mountInk;
    for (const x of [2, width - 2]) { diamond(c, x, height / 2, 2, 4); c.fill(); }
  }
  c.restore();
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

// A socket under an arc open at the foot, with seven marks.
function seal(active) {
  const c = new Canvas(40, 40), ink = active ? "#bea9de" : parchment, alpha = active ? 1 : 0.5;
  mount(socket(c, 5.6, 5.6, 28.8), 2.6, 2.6, 34.8, 34.8, false, false);
  const from = 0.75 * Math.PI, span = 1.5 * Math.PI;
  c.lineCap = "round";
  ring(c, 20, 20, 18.5, ink, alpha, active ? 1.8 : 1.2, from, from + span);
  c.beginPath();
  for (let i = 0; i < 7; ++i) {
    const a = from + span * i / 6;
    c.moveTo(20 + 18 * Math.cos(a), 20 + 18 * Math.sin(a));
    c.lineTo(20 + 15 * Math.cos(a), 20 + 15 * Math.sin(a));
  }
  Object.assign(c, { strokeStyle: ink, globalAlpha: alpha, lineWidth: 1 });
  c.stroke();
  c.globalAlpha = 1;
  if (active) ring(c, 20, 20, 11.4, ink, 0.6, 1.2, 0.1 * Math.PI, 0.38 * Math.PI);
  return c;
}

for (const [name, selected] of [["idle", false], ["selected", true]]) {
  cradle(56, 72, selected).write(`BranchCradle-${name}.png`, 2);
  cradle(135, 140, selected).write(`tree/cradle-${name}.png`, 2);
  mount(new Canvas(50, 70), 0, 0, 50, 70, selected).write(`BranchMount-${name}.png`, 2);
}
eye().write("focused-eye.png", 2);
mount(socket(new Canvas(22, 22), 0, 0, 22), -3, -3, 28, 28, false).write("socket.png", 2);
seal(false).write("special-seal-idle.png", 2);
seal(true).write("special-seal-active.png", 2);

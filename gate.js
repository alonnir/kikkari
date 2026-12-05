#!/usr/bin/env node
// Kikkari's password list.
//
// The page is encrypted once, under a long random master key that nobody types. Each password on the
// list gets a "slot": the master key (and, if that password has one, a theme to start in) locked with
// the password. The lock screen tries what was typed against every slot.
//
//   node gate.js make  <passwords.json> <game.html> <lock-screen.html> <out.html>   writes the lock screen with the slots in it
//   node gate.js check <passwords.json> <game.html> <index.html>                    are the slots in index.html exactly this list?
//
// The master key comes in through the environment (KIKKARI_MASTER_HASH), never on the command line.
"use strict";
const fs = require("fs");
const crypto = require("crypto");

const ITERATIONS = 600000;                 // PBKDF2-SHA256, the same order of work as the page's own encryption
const TOKEN = "/*__KIKKARI_GATE__*/ null"; // where the slots go in lock-screen.html
const STORAGE_KEY = "numbers-round:v1";    // where the game keeps its settings in the browser
// The names a theme may be given in passwords.json, and the game's own id for each.
const THEMES = { "bauhaus": "bauhaus6", "art deco": "deco", "deco": "deco", "de stijl": "mondrian", "mondrian": "mondrian" };

function die(msg) { process.stderr.write("gate: " + msg + "\n"); process.exit(1); }
const norm = (s) => String(s).normalize("NFKC").trim().toLowerCase();   // passwords are not case-sensitive

function readList(listFile, gameFile) {
  let raw, game;
  try { raw = JSON.parse(fs.readFileSync(listFile, "utf8")); } catch (e) { die(listFile + " is missing or is not valid JSON (" + e.message + ")."); }
  try { game = fs.readFileSync(gameFile, "utf8"); } catch (e) { die(gameFile + " could not be read."); }
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) die(listFile + ' should look like { "password": {}, "another": { "theme": "art deco" } }.');
  const list = [], seen = {};
  for (const name of Object.keys(raw)) {
    const pw = norm(name), opts = raw[name] || {};
    if (!pw) die("An empty password is on the list.");
    if (seen[pw]) die('"' + pw + '" is on the list twice (passwords are not case-sensitive).');
    seen[pw] = true;
    let settings = null;
    if (opts.theme !== undefined) {
      const id = THEMES[norm(opts.theme)];
      if (!id) die('"' + opts.theme + '" is not a theme. Use one of: ' + Object.keys(THEMES).join(", ") + ".");
      if (game.indexOf('id="skin-' + id + '"') < 0) die('The game page has no theme "' + id + '".');
      settings = {}; settings[STORAGE_KEY] = { skin: id };
    }
    for (const k of Object.keys(opts)) if (k !== "theme") die('"' + k + '" is not something a password can have (only "theme").');
    list.push({ pw: pw, settings: settings });
  }
  if (!list.length) die("The password list is empty.");
  if (list.some((p) => p.settings) && game.indexOf("'" + STORAGE_KEY + "'") < 0) die("The game page no longer keeps its settings under " + STORAGE_KEY + "; a starting theme cannot be set.");
  return list;
}

function masterHash() {
  const h = process.env.KIKKARI_MASTER_HASH || "";
  if (!/^[0-9a-f]{64}$/.test(h)) die("KIKKARI_MASTER_HASH is missing or malformed.");
  return h;
}

const keyFor = (pw, saltHex, iter) => crypto.pbkdf2Sync(pw, Buffer.from(saltHex, "hex"), iter, 32, "sha256");

function make(listFile, gameFile, templateFile, outFile) {
  const list = readList(listFile, gameFile), master = masterHash();
  const template = fs.readFileSync(templateFile, "utf8");
  if (template.split(TOKEN).length !== 2) die(templateFile + " should contain " + TOKEN + " exactly once.");
  const salt = crypto.randomBytes(16).toString("hex");
  const slots = list.map((p) => {
    const iv = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv("aes-256-gcm", keyFor(p.pw, salt, ITERATIONS), iv);
    const body = Buffer.concat([cipher.update(JSON.stringify({ k: master, s: p.settings }), "utf8"), cipher.final(), cipher.getAuthTag()]);
    return { iv: iv.toString("hex"), c: body.toString("hex") };
  });
  for (let i = slots.length - 1; i > 0; i--) { const j = crypto.randomBytes(4).readUInt32BE(0) % (i + 1); const t = slots[i]; slots[i] = slots[j]; slots[j] = t; }   // the order says nothing
  fs.writeFileSync(outFile, template.replace(TOKEN, JSON.stringify({ salt: salt, iter: ITERATIONS, slots: slots })));
  process.stdout.write(list.length + " password" + (list.length === 1 ? "" : "s") + " on the list.\n");
}

function open(gate, pw) {   // what the lock screen does with a typed password
  const key = keyFor(norm(pw), gate.salt, gate.iter);
  for (const s of gate.slots) {
    try {
      const body = Buffer.from(s.c, "hex"), d = crypto.createDecipheriv("aes-256-gcm", key, Buffer.from(s.iv, "hex"));
      d.setAuthTag(body.subarray(body.length - 16));
      return JSON.parse(Buffer.concat([d.update(body.subarray(0, body.length - 16)), d.final()]).toString("utf8"));
    } catch (e) { /* not this slot */ }
  }
  return null;
}

function check(listFile, gameFile, builtFile) {
  const list = readList(listFile, gameFile), master = masterHash();
  const m = fs.readFileSync(builtFile, "utf8").match(/const gate = (\{"salt":"[0-9a-f]+","iter":\d+,"slots":\[[^\]]*\]\});/);
  if (!m) die(builtFile + " has no password slots in it.");
  const gate = JSON.parse(m[1]);
  if (gate.slots.length !== list.length) die(builtFile + " has " + gate.slots.length + " slots; the list has " + list.length + " passwords.");
  for (const p of list) {
    const got = open(gate, p.pw);
    if (!got) die('"' + p.pw + '" does not open ' + builtFile + ".");
    if (got.k !== master) die('"' + p.pw + '" opens a slot with a different master key.');
    if (JSON.stringify(got.s || null) !== JSON.stringify(p.settings)) die('"' + p.pw + '" has a different theme in ' + builtFile + ".");
  }
}

const [cmd, a, b, c, d] = process.argv.slice(2);
if (cmd === "make" && a && b && c && d) make(a, b, c, d);
else if (cmd === "check" && a && b && c) check(a, b, c);
else die("usage: gate.js make <passwords.json> <game.html> <lock-screen.html> <out.html> | check <passwords.json> <game.html> <index.html>");

#!/usr/bin/env node
// Build a deterministic AllShut release zip from AllShut.toc.
//   node tools/package_release.js [--check] [--output <file.zip>]
// Zero dependencies: writes a standard ZIP (deflate) readable by CurseForge,
// 新手盒子, Expand-Archive and WoW addon managers.
"use strict";

const fs = require("fs");
const path = require("path");
const zlib = require("zlib");

const ROOT = path.resolve(__dirname, "..");
const ADDON = "AllShut";
const DOCS = ["README.md", "CHANGELOG.md", "LICENSE"];

function fail(msg) {
  console.error("Packaging failed: " + msg);
  process.exit(1);
}

function readFileChecked(rel) {
  const full = path.join(ROOT, ...rel.split("/"));
  if (!fs.existsSync(full) || !fs.statSync(full).isFile()) {
    fail("Missing package file: " + rel);
  }
  const data = fs.readFileSync(full);
  if (!data.length) fail("Empty package file: " + rel);
  return data;
}

function readToc() {
  const raw = readFileChecked(ADDON + ".toc").toString("utf8").replace(/^\uFEFF/, "");
  const fields = {};
  const files = [];
  for (const lineRaw of raw.split(/\r?\n/)) {
    const line = lineRaw.trim();
    if (!line) continue;
    if (line.startsWith("##")) {
      const idx = line.indexOf(":");
      if (idx > 2) fields[line.slice(2, idx).trim().toLowerCase()] = line.slice(idx + 1).trim();
    } else if (!line.startsWith("#")) {
      const name = line.replace(/\\/g, "/");
      if (!/\.lua$/i.test(name) || name.includes("/") || name.includes("..")) {
        fail(ADDON + ".toc: unsupported entry " + JSON.stringify(name));
      }
      files.push(name);
    }
  }
  const version = fields.version || "";
  if (!/^[0-9]+\.[0-9]+\.[0-9]+$/.test(version)) {
    fail(ADDON + ".toc: missing or invalid Version");
  }
  if (!fields.interface) fail(ADDON + ".toc: missing Interface");
  if (!files.length) fail(ADDON + ".toc: no runtime Lua files");
  return { version, fields, files };
}

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    table[n] = c >>> 0;
  }
  return table;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function buildZip(entries) {
  // Fixed DOS timestamp (1980-01-01 00:00:00) so identical input gives identical bytes.
  const dosTime = 0;
  const dosDate = (1 << 5) | 1;
  const chunks = [];
  const central = [];
  let offset = 0;
  for (const [name, data] of entries) {
    const nameBuf = Buffer.from(name, "utf8");
    const deflated = zlib.deflateRawSync(data, { level: 9 });
    const useDeflate = deflated.length < data.length;
    const payload = useDeflate ? deflated : data;
    const method = useDeflate ? 8 : 0;
    const crc = crc32(data);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);          // version needed
    local.writeUInt16LE(0x0800, 6);      // UTF-8 names
    local.writeUInt16LE(method, 8);
    local.writeUInt16LE(dosTime, 10);
    local.writeUInt16LE(dosDate, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(payload.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(nameBuf.length, 26);
    local.writeUInt16LE(0, 28);
    chunks.push(local, nameBuf, payload);

    const cd = Buffer.alloc(46);
    cd.writeUInt32LE(0x02014b50, 0);
    cd.writeUInt16LE(0x031e, 4);         // made by Unix, version 3.0
    cd.writeUInt16LE(20, 6);
    cd.writeUInt16LE(0x0800, 8);
    cd.writeUInt16LE(method, 10);
    cd.writeUInt16LE(dosTime, 12);
    cd.writeUInt16LE(dosDate, 14);
    cd.writeUInt32LE(crc, 16);
    cd.writeUInt32LE(payload.length, 20);
    cd.writeUInt32LE(data.length, 24);
    cd.writeUInt16LE(nameBuf.length, 28);
    cd.writeUInt16LE(0, 30);             // extra
    cd.writeUInt16LE(0, 32);             // comment
    cd.writeUInt16LE(0, 34);             // disk
    cd.writeUInt16LE(0, 36);             // internal attrs
    cd.writeUInt32LE(((0o100644 << 16) >>> 0), 38); // external attrs (Unix 0644)
    cd.writeUInt32LE(offset, 42);
    central.push(cd, nameBuf);

    offset += local.length + nameBuf.length + payload.length;
  }
  const centralBuf = Buffer.concat(central);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(centralBuf.length, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);
  return Buffer.concat([...chunks, centralBuf, eocd]);
}

function main() {
  const args = process.argv.slice(2);
  let check = false;
  let output = null;
  for (let i = 0; i < args.length; i++) {
    if (args[i] === "--check") check = true;
    else if (args[i] === "--output") output = args[++i];
    else fail("Unknown argument: " + args[i]);
  }
  const toc = readToc();
  const entries = [];
  const add = (rel, data) => entries.push([ADDON + "/" + rel, data]);
  add(ADDON + ".toc", readFileChecked(ADDON + ".toc"));
  for (const name of toc.files) add(name, readFileChecked(name));
  for (const doc of DOCS) add(doc, readFileChecked(doc));
  entries.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));

  const zip = buildZip(entries);
  console.log(`AllShut ${toc.version} | ${entries.length} files | ${zip.length} bytes`);
  console.log(entries.map((e) => e[0]).join(", "));
  console.log("SHA256 " + require("crypto").createHash("sha256").update(zip).digest("hex"));
  if (check) return;

  const outPath = output
    ? path.resolve(output)
    : path.resolve(ROOT, "..", `${ADDON}-${toc.version}.zip`);
  if (path.extname(outPath).toLowerCase() !== ".zip") fail("Output filename must end in .zip");
  if (fs.existsSync(outPath)) {
    if (!fs.readFileSync(outPath).equals(zip)) {
      fail("Refusing to overwrite a different release: " + outPath);
    }
    console.log("Already verified: " + outPath);
  } else {
    fs.writeFileSync(outPath, zip);
    console.log("Created: " + outPath);
  }
}

main();

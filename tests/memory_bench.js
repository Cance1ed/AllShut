#!/usr/bin/env node
// Measures how much Lua memory AllShut allocates, using a real Lua 5.1 VM.
//
//   npm install --no-save wasmoon-lua5.1
//   node tests/memory_bench.js [addon folder]
//
// WASMOON_LUA51 may point at an already installed copy of the package.
// The VM is 32-bit, so the 64-bit game client uses somewhat more than the
// absolute numbers printed here; compare versions against each other.

const fs = require("fs");
const path = require("path");

const repo = path.resolve(__dirname, "..");
const target = path.resolve(process.argv[2] || repo);

function loadWasmoon() {
  const candidates = [
    process.env.WASMOON_LUA51,
    path.join(repo, "node_modules", "wasmoon-lua5.1"),
    path.join(repo, "..", "node_modules", "wasmoon-lua5.1"),
  ].filter(Boolean);
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) return require(candidate);
  }
  console.error("wasmoon-lua5.1 not found. Run `npm install --no-save wasmoon-lua5.1` first.");
  process.exit(1);
}

(async () => {
  const { Lua } = loadWasmoon();
  const lua = await Lua.create();
  const mount = (name, file) => lua.mountFile(name, fs.readFileSync(file));
  mount("/addon/AllShut_Core.lua", path.join(target, "AllShut_Core.lua"));
  mount("/addon/AllShut.lua", path.join(target, "AllShut.lua"));
  mount("/bench/mock_wow.lua", path.join(__dirname, "mock_wow.lua"));
  mount("/bench/corpus.lua", path.join(__dirname, "corpus.lua"));
  mount("/bench/memory_bench.lua", path.join(__dirname, "memory_bench.lua"));
  const children = Number(process.env.BENCH_UIPARENT_CHILDREN) || 1500;
  lua.doStringSync(
    `BENCH_ROOT="/addon" BENCH_MOCK="/bench/mock_wow.lua" BENCH_CORPUS="/bench/corpus.lua" ` +
      `BENCH_UIPARENT_CHILDREN=${children} dofile("/bench/memory_bench.lua")`
  );
  console.log(lua.doStringSync("return BENCH_RESULT"));
  lua.global.close();
})().catch((err) => {
  console.error(err);
  process.exit(1);
});

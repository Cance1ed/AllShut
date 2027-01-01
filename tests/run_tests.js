#!/usr/bin/env node
// Runs AllShut's offline Lua tests.
// Uses fengari-node-cli (Lua in JavaScript) when available, otherwise a local
// lua / lua5.4 / lua5.3 / luajit interpreter from PATH.
//
//   cd AllShut
//   npm install --no-save fengari-node-cli
//   node tests/run_tests.js

const { spawnSync } = require("child_process");
const fs = require("fs");
const path = require("path");

const root = path.resolve(__dirname, "..");
const specs = ["tests/core_spec.lua", "tests/integration_spec.lua", "tests/migration_spec.lua"];
const env = { ...process.env, ALLSHUT_ROOT: root };

function run(command, args, capture) {
  if (!capture) {
    const res = spawnSync(command, args, { cwd: root, env, stdio: "inherit" });
    if (res.error) return { status: 127, error: res.error };
    return { status: res.status === null ? 1 : res.status };
  }
  const res = spawnSync(command, args, {
    cwd: root,
    env,
    encoding: "utf8",
    maxBuffer: 64 * 1024 * 1024,
  });
  if (res.error) return { status: 127, error: res.error, stdout: "", stderr: "" };
  return {
    status: res.status === null ? 1 : res.status,
    stdout: res.stdout || "",
    stderr: res.stderr || "",
  };
}

function findFengari() {
  const candidates = [
    process.env.FENGARI_CLI,
    path.join(root, "node_modules", "fengari-node-cli", "src", "lua-cli.js"),
    path.join(__dirname, "node_modules", "fengari-node-cli", "src", "lua-cli.js"),
    path.join(root, "..", "node_modules", "fengari-node-cli", "src", "lua-cli.js"),
  ].filter(Boolean);
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) return candidate;
  }
  return null;
}

let runner = null;
const fengari = findFengari();
if (fengari) {
  console.log("Using fengari-node-cli:", fengari);
  runner = { command: process.execPath, args: [fengari] };
} else {
  console.log("fengari-node-cli not found; trying local Lua interpreters...");
  for (const bin of ["lua", "lua5.4", "lua5.3", "lua5.1", "luajit"]) {
    const res = run(bin, ["-v"]);
    if (res.status === 0) {
      runner = { command: bin, args: [] };
      console.log("Using Lua interpreter:", bin);
      break;
    }
  }
}
if (!runner) {
  console.error(
    "No Lua runtime found. Run `npm install --no-save fengari-node-cli` in the AllShut folder first."
  );
  process.exit(1);
}

for (const spec of specs) {
  console.log("\n=== " + spec + " ===");
  const res = run(runner.command, [...runner.args, spec], true);
  if (res.stdout) process.stdout.write(res.stdout);
  if (res.stderr) process.stderr.write(res.stderr);
  // fengari-node-cli exits with code 0 even after an uncaught Lua runtime
  // error, so require the explicit "N passed, 0 failed" summary and treat
  // tracebacks / stack traces as failures too.
  const summaryOk = /\b\d+ passed, 0 failed\b/.test(res.stdout);
  const runtimeError = /stack traceback|attempt to |cannot open |\.lua:\d+: /.test(
    res.stdout + "\n" + res.stderr
  );
  if (res.error || res.status !== 0 || !summaryOk || runtimeError) {
    console.error("Test failed: " + spec);
    process.exit(res.status && res.status !== 0 ? res.status : 1);
  }
}
console.log("\nAll test files passed.");

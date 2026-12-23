import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";

test("the native Swift X thread splitter preserves content and builds valid reply composers", async (t) => {
  if (process.platform !== "darwin" || spawnSync("swiftc", ["--version"]).error?.code === "ENOENT") {
    t.skip("The Swift X thread contract requires macOS Foundation");
    return;
  }
  const temp = await mkdtemp(join(tmpdir(), "content-manager-x-thread-"));
  t.after(() => rm(temp, { recursive: true, force: true }));
  const executable = join(temp, "x-thread-contract");
  const source = fileURLToPath(new URL("../ios/ContentManager/XThread.swift", import.meta.url));
  const model = fileURLToPath(new URL("../ios/ContentManager/DraftModels.swift", import.meta.url));
  const contract = fileURLToPath(new URL("./x-thread-contract.swift", import.meta.url));
  const build = spawnSync("swiftc", ["-module-cache-path", join(temp, "modules"), source, model, contract, "-o", executable], { encoding: "utf8" });
  assert.equal(build.status, 0, build.stderr);
  const run = spawnSync(executable, [], { encoding: "utf8" });
  assert.equal(run.status, 0, run.stderr);
  assert.match(run.stdout, /X thread and composer contracts passed/);
});

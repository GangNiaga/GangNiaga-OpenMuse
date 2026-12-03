import {
  closeSync,
  existsSync,
  lstatSync,
  openSync,
  readFileSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseEnv } from "node:util";

const root = fileURLToPath(new URL("../", import.meta.url));
process.chdir(root);
const file = parseEnv(readFileSync(resolve(root, ".env"), "utf8"));
const data = resolve(root, ".openmuse");
if (
  file.WORKSPACE_MODE !== "sample" ||
  (file.DATABASE_URL ?? "").trim() ||
  resolve(root, file.DATA_DIR ?? ".openmuse") !== data ||
  !["127.0.0.1", "localhost", "::1"].includes(file.HOST ?? "127.0.0.1")
) {
  throw new Error(
    "Owner local recovery expects sample mode, embedded DB and loopback host. Refusing to change profiles.",
  );
}
if (
  !existsSync(resolve(data, "postgres", "PG_VERSION")) ||
  lstatSync(data).isSymbolicLink() ||
  lstatSync(resolve(data, "postgres")).isSymbolicLink()
) {
  throw new Error(
    "Existing owner PGlite data not found or unsafe path; refusing to create a replacement workspace.",
  );
}
// Use the repository's explicit profile; Windows' ambient test database must never win.
for (const [key, value] of Object.entries(file)) process.env[key] = value;
delete process.env.DATABASE_URL;
process.env.HOST = "127.0.0.1";
process.env.PORT = "8787";
process.env.PUBLIC_API_URL = "http://localhost:8787";
process.env.DATA_DIR = data;
process.env.ALLOWED_ORIGINS = "http://localhost:8081,http://127.0.0.1:8081";
process.env.TRUST_PROXY = "false";
// Recovery is for the interactive workspace. Do not resume unattended jobs or spend.
process.env.TASK_WORKER_ENABLED = "false";
const lock = resolve(data, ".local-api.lock");
let fd;
try {
  fd = openSync(lock, "wx", 0o600);
  writeFileSync(fd, String(process.pid));
} catch {
  if (fd !== undefined) closeSync(fd);
  throw new Error(
    "Local workspace launch lock exists or cannot be written. Verify owner process before removing a stale lock.",
  );
}
closeSync(fd);
process.on("exit", () => {
  try {
    if (readFileSync(lock, "utf8") === String(process.pid)) unlinkSync(lock);
  } catch {}
});
console.log(
  "OpenMuse owner recovery: loopback 8787, existing embedded DB, unattended worker paused.",
);
await import("../apps/server/src/index.ts");

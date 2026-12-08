// End-to-end test of the router side: every rule the owner can set is checked
// by asking the running CGI, not by reading it.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import assert from "node:assert/strict";
import { start } from "./devserver.mjs";

const base = fs.mkdtempSync(path.join(os.tmpdir(), "lb-"));
const root = path.join(base, "usb/lantern-bridge");
const { api, media } = await start({ root, conf: path.join(base, "etc"), apiPort: 7981, mediaPort: 7980 });
const A = "http://127.0.0.1:7981/cgi-bin/lb", ADMIN = { "X-LB-Admin": "testkey123" };
const call = async (op, p = {}, { h = {}, body } = {}) => {
  const u = new URL(A); u.searchParams.set("op", op); for (const k in p) u.searchParams.set(k, p[k]);
  // the tests name the token and key as X-LB-*; they travel as the page sends them, in Authorization
  const a = (h["X-LB-Token"] ? " token=" + h["X-LB-Token"] : "") + (h["X-LB-Admin"] ? " admin=" + h["X-LB-Admin"] : "");
  const r = await fetch(u, { method: body ? "POST" : "GET", headers: a ? { Authorization: "LB" + a } : {}, body });
  const t = await r.text(); let j; try { j = JSON.parse(t); } catch { j = t; } return { s: r.status, j, t };
};
let pass = 0; const ok = (n, f) => f().then(() => { pass++; console.log("ok  ", n); }, e => { console.log("FAIL", n, "\n    ", e.message); process.exitCode = 1; });

const id = "phone-aaaaaaaa", id2 = "phone-bbbbbbbb";
let tok, tok2;

await ok("a new device is enrolled once and gets a token", async () => {
  const r = await call("hello", { id, name: "Mikael's phone" });
  assert.equal(r.s, 200); assert.equal(r.j.state, "pending"); assert.equal(r.j.enrolled, true); assert.match(r.j.token, /^[0-9a-f]{48}$/);
  assert.equal(r.j.name, "Mikaels phone");   // quote stripped
  tok = r.j.token;
  const again = await call("hello", { id, name: "x" });
  assert.equal(again.j.enrolled, false); assert.equal(again.j.token, undefined);
});
await ok("hello reports the address the router sees (for hole punching later)", async () => {
  const r = await call("hello", { id }); assert.equal(r.j.addr, "127.0.0.1"); assert.ok(r.j.port > 0);
});
await ok("a pending device cannot store anything", async () => {
  const r = await call("put", { id, path: "a.mp4", offset: 0 }, { h: { "X-LB-Token": tok }, body: "hello" });
  assert.equal(r.s, 403); assert.match(r.j.error, /approve/);
});
await ok("a wrong token is refused", async () => {
  const r = await call("status", { id }, { h: { "X-LB-Token": "nope" } }); assert.equal(r.s, 403);
});
await ok("admin calls need the key", async () => {
  assert.equal((await call("devices")).s, 403);
  assert.equal((await call("devices", {}, { h: { "X-LB-Admin": "wrong" } })).s, 403);
  const r = await call("devices", {}, { h: ADMIN }); assert.equal(r.s, 200); assert.equal(r.j.length, 1);
});
await ok("approving with a quota lets the device store, within the quota", async () => {
  const r = await call("approve", { id, quota: "1M" }, { h: ADMIN }); assert.equal(r.j.state, "ok"); assert.equal(r.j.quota, 1048576);
});
const T = { "X-LB-Token": null };
const put = (id_, tok_, p, off, body) => call("put", { id: id_, path: p, offset: off }, { h: { "X-LB-Token": tok_ }, body });
await ok("chunks append and the file arrives intact", async () => {
  const data = Buffer.alloc(300000, 7);
  let r = await put(id, tok, "movies/a.mp4", 0, data.slice(0, 100000)); assert.equal(r.j.size, 100000);
  r = await put(id, tok, "movies/a.mp4", 100000, data.slice(100000)); assert.equal(r.j.size, 300000);
  assert.deepEqual(fs.readFileSync(path.join(root, "pub/f", id, "movies/a.mp4")), data);
  assert.equal(fs.readFileSync(path.join(root, "state/used", id), "utf8").trim(), "300000");
});
await ok("a wrong offset is told where to resume", async () => {
  const r = await put(id, tok, "movies/a.mp4", 5, "x"); assert.equal(r.s, 409); assert.equal(r.j.size, 300000);
  assert.equal((await call("size", { id, path: "movies/a.mp4" }, { h: { "X-LB-Token": tok } })).j.size, 300000);
});
await ok("the quota stops a chunk before a byte of it is stored", async () => {
  const r = await put(id, tok, "big.mkv", 0, Buffer.alloc(900000, 1));
  assert.equal(r.s, 413); assert.ok(!fs.existsSync(path.join(root, "pub/f", id, "big.mkv")));
});
await ok("starting a file again replaces it and gives the space back", async () => {
  const r = await put(id, tok, "movies/a.mp4", 0, Buffer.alloc(1000, 2)); assert.equal(r.j.size, 1000);
  assert.equal(fs.readFileSync(path.join(root, "state/used", id), "utf8").trim(), "1000");
});
await ok("paths cannot climb, hide, or be something a browser would run", async () => {
  for (const p of ["../x", "a/../../x", "/etc/passwd", ".hidden", "a/.b", "page.html", "x.SVG", "a//b", "a\\b", "a/b/c/d/e/f/g/h.mp4"]) {
    const r = await put(id, tok, p, 0, "x"); assert.equal(r.s, 400, p);
  }
  assert.ok(!fs.existsSync(path.join(root, "pub/x")));
});
await ok("a listed file shows in the catalogue and leaves it when deleted", async () => {
  const h = { "X-LB-Token": tok };
  assert.equal((await call("commit", { id, path: "movies/a.mp4", kind: "video", title: "A\tfilm", secs: 5400, thumb: "_t/a.jpg" }, { h })).s, 200);
  let c = (await call("catalog")).t; assert.match(c, new RegExp(`^${id}\tMikaels phone\tmovies/a.mp4\t1000\t\\d+\tvideo\tAfilm\t5400\t_t/a.jpg\n`));
  assert.equal(c.split("\n").filter(Boolean).length, 1);
  await call("commit", { id, path: "movies/a.mp4", kind: "video", title: "Again" }, { h });
  assert.equal((await call("catalog")).t.split("\n").filter(Boolean).length, 1);   // replaced, not doubled
  assert.equal((await call("del", { id, path: "movies/a.mp4" }, { h })).s, 200);
  assert.equal((await call("catalog")).t.trim(), ""); assert.equal(fs.readFileSync(path.join(root, "state/used", id), "utf8").trim(), "0");
});
await ok("one device cannot touch another's files", async () => {
  const r2 = await call("hello", { id: id2, name: "Laptop" }); tok2 = r2.j.token;
  await call("approve", { id: id2 }, { h: ADMIN });
  await put(id2, tok2, "mine.mp3", 0, "abc");
  assert.ok(fs.existsSync(path.join(root, "pub/f", id2, "mine.mp3")));
  const r = await call("del", { id, path: "mine.mp3" }, { h: { "X-LB-Token": tok2 } }); assert.equal(r.s, 403);   // token belongs to the other id
  assert.ok(fs.existsSync(path.join(root, "pub/f", id2, "mine.mp3")));
});
await ok("the shared cap applies to everyone together", async () => {
  await call("set", { key: "TOTAL_CAP", value: "5K" }, { h: ADMIN });
  const r = await put(id2, tok2, "more.bin", 0, Buffer.alloc(6000, 1)); assert.equal(r.s, 413);
  await call("set", { key: "TOTAL_CAP", value: "0" }, { h: ADMIN });
});
await ok("a blocked device is shut out even for status", async () => {
  await call("block", { id: id2 }, { h: ADMIN });
  assert.equal((await call("status", { id: id2 }, { h: { "X-LB-Token": tok2 } })).s, 403);
});
await ok("forgetting a device with its files frees everything", async () => {
  await call("forget", { id: id2, files: 1 }, { h: ADMIN });
  assert.ok(!fs.existsSync(path.join(root, "pub/f", id2)));
  assert.equal((await call("devices", {}, { h: ADMIN })).j.length, 1);
});
await ok("settings change and bad ones are refused", async () => {
  assert.equal((await call("set", { key: "DEFAULT_QUOTA", value: "50G" }, { h: ADMIN })).j.defaultQuota, 53687091200);
  assert.equal((await call("set", { key: "AUTO_APPROVE", value: "2" }, { h: ADMIN })).s, 400);
  assert.equal((await call("set", { key: "ROOT", value: "/" }, { h: ADMIN })).s, 400);
});
await ok("auto-approve stores a new device's files at once", async () => {
  await call("set", { key: "AUTO_APPROVE", value: "1" }, { h: ADMIN });
  const r = await call("hello", { id: "guest-cccccccc", name: "Guest" }); assert.equal(r.j.state, "ok");
});
await ok("a client that stalls mid-chunk does not lock its device out (seen on a real router)", async () => {
  const sid = "stall-dddddddd", g = await call("hello", { id: sid, name: "Stall" }), st = g.j.token;   // auto-approve is on
  const http = await import("node:http");
  // say 50000 bytes are coming, send 1000, then go quiet with the connection still open
  const req = http.request({ host: "127.0.0.1", port: 7981, method: "POST", path: `/cgi-bin/lb?op=put&id=${sid}&path=s.bin&offset=0`,
    headers: { Authorization: "LB token=" + st, "Content-Length": 50000 } });
  req.on("error", () => {}); req.write(Buffer.alloc(1000, 3));
  await new Promise(r => setTimeout(r, 1500));
  const t0 = Date.now();
  const r = await put(sid, st, "s.bin", 0, Buffer.alloc(2000, 4));
  req.destroy();
  assert.equal(r.s, 200, JSON.stringify(r.j)); assert.equal(r.j.size, 2000);
  assert.ok(Date.now() - t0 < 30000, "took " + (Date.now() - t0) + " ms");
  assert.deepEqual(fs.readFileSync(path.join(root, "pub/f", sid, "s.bin")), Buffer.alloc(2000, 4));
});

console.log(`\n${pass} passed`);
api.close(); media.close(); fs.rmSync(base, { recursive: true, force: true });

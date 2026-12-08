// Stands in for the router on a PC, for developing and testing the package:
//   uhttpd + the CGI  -> http://localhost:7991   (runs files/.../cgi-bin/lb under sh)
//   darkhttpd         -> http://localhost:7990   (the media, with byte ranges)
// Not part of what is installed on the router.
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const files = path.join(here, "..", "files");
const lib = path.join(files, "usr/lib/lantern-bridge");
const SH = process.env.LB_SH || "C:/Program Files/Git/usr/bin/sh.exe";

export function start({ root, conf, apiPort = 7991, mediaPort = 7990 }) {
  fs.mkdirSync(root, { recursive: true });
  fs.mkdirSync(conf, { recursive: true });
  if (!fs.existsSync(path.join(conf, "admin.key"))) fs.writeFileSync(path.join(conf, "admin.key"), "testkey123\n");
  const ram = path.join(root, "..", "ram");

  const api = http.createServer((req, res) => {
    const u = new URL(req.url, "http://x");
    if (u.pathname === "/cgi-bin/lb") {
      const env = {
        ...process.env, LB_ROOT: root, LB_CONF: conf, LB_LIB: path.join(lib, "lb.sh"), LB_RAM: ram,
        QUERY_STRING: u.search.slice(1), REQUEST_METHOD: req.method, CONTENT_LENGTH: req.headers["content-length"] || "",
        REMOTE_ADDR: req.socket.remoteAddress.replace("::ffff:", ""), REMOTE_PORT: String(req.socket.remotePort),
        // like uhttpd: standard headers only (X-LB-* never reach a CGI on the router)
        HTTP_AUTHORIZATION: req.headers["authorization"] || "",
      };
      const p = spawn(SH, [path.join(lib, "www/cgi-bin/lb")], { env });
      req.pipe(p.stdin).on("error", () => {});
      let out = Buffer.alloc(0);
      p.stdout.on("data", d => (out = Buffer.concat([out, d])));
      p.stderr.on("data", d => process.stderr.write(d));
      p.on("close", () => {
        req.resume();   // a CGI that answers without reading the body must not reset the client
        const i = out.indexOf("\r\n\r\n");
        const head = out.slice(0, i).toString().split("\r\n");
        let status = 200; const h = {};
        for (const l of head) { const [k, ...v] = l.split(": "); if (k === "Status") status = parseInt(v[0]); else h[k] = v.join(": "); }
        res.writeHead(status, h); res.end(out.slice(i + 4));
      });
      return;
    }
    const f = path.join(lib, "www", u.pathname === "/" ? "index.html" : u.pathname);
    if (!f.startsWith(path.join(lib, "www")) || !fs.existsSync(f) || fs.statSync(f).isDirectory()) { res.writeHead(404); return res.end(); }
    res.writeHead(200, { "Content-Type": f.endsWith(".html") ? "text/html" : "application/octet-stream" }); fs.createReadStream(f).pipe(res);
  });

  const media = http.createServer((req, res) => {
    const f = path.join(root, "pub", decodeURIComponent(new URL(req.url, "http://x").pathname));
    if (!f.startsWith(path.join(root, "pub")) || !fs.existsSync(f) || !fs.statSync(f).isFile()) { res.writeHead(404); return res.end(); }
    const size = fs.statSync(f).size, r = /bytes=(\d*)-(\d*)/.exec(req.headers.range || "");
    if (r) { const a = r[1] ? +r[1] : size - +r[2], b = r[1] && r[2] ? +r[2] : size - 1;
      res.writeHead(206, { "Content-Range": `bytes ${a}-${b}/${size}`, "Content-Length": b - a + 1, "Accept-Ranges": "bytes", "Content-Type": "application/octet-stream" });
      return fs.createReadStream(f, { start: a, end: b }).pipe(res); }
    res.writeHead(200, { "Content-Length": size, "Accept-Ranges": "bytes", "Content-Type": "application/octet-stream" }); fs.createReadStream(f).pipe(res);
  });
  return new Promise(ok => api.listen(apiPort, "127.0.0.1", () => media.listen(mediaPort, "127.0.0.1", () => ok({ api, media }))));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const base = process.argv[2] || path.join(here, "..", ".dev");
  await start({ root: path.join(base, "usb/lantern-bridge"), conf: path.join(base, "etc") });
  console.log("panel  http://localhost:7991/\nmedia  http://localhost:7990/\nowner key: testkey123");
}

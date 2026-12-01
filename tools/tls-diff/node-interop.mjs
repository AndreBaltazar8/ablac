// node:tls as the peer of tools/test-tls-node-interop.sh (abla/tls/pure against Node.js on loopback).
//
//   node-interop.mjs server CERT KEY SUITE GROUP [VERSION]   listens on [::1] on a free port, prints "listening PORT"; one HTTP/1.0 answer per connection
//        SUITE: a TLS 1.3 suite name (TLS_AES_128_GCM_SHA256...) or an OpenSSL name for TLS 1.2; GROUP: ecdhCurve (X25519, prime256v1, secp384r1, X25519MLKEM768);
//        VERSION: TLSv1.3 (the default) or TLSv1.2. Each handshake that fails prints "alert <reason>" (what the client sent) to the log.
//   node-interop.mjs client PORT CA SUITE GROUP EXPECTED_SUITE_NAME   one request to our server (tests/cases/tls-pure/serve.ab), TLS 1.3; prints "client ok <protocol> <cipher> <body>"
//   node-interop.mjs resume PORT CA                       two connections, the second with the first's ticket: prints "resume ok reused=<bool> tampered-reused=<bool>"
//   node-interop.mjs alpn PORT CA                         ALPN [h2, http/1.1]: prints "alpn ok <protocol>"
//   node-interop.mjs auth PORT CA CERT KEY                a client certificate: prints "auth ok <body>"; without one (the "none" argument for CERT) "auth refused"
//   node-interop.mjs tls12 PORT CA SUITE                  TLS 1.2 only
import tls from "node:tls";
import fs from "node:fs";

const [mode, ...args] = process.argv.slice(2);
const read = (path) => fs.readFileSync(path);

function serve() {
  const [cert, key, suite, group, version = "TLSv1.3"] = args;
  const options = { cert: read(cert), key: read(key), minVersion: version, maxVersion: version, ecdhCurve: group, ciphers: suite, honorCipherOrder: true };
  const server = tls.createServer(options, (socket) => {
    let request = "";
    socket.on("error", () => {});
    socket.on("data", (chunk) => {
      request += chunk.toString("latin1");
      if (request.includes("\r\n\r\n")) socket.end(`HTTP/1.0 200 ok\r\n\r\nnode server ${socket.getProtocol()} ${socket.getCipher().name}\r\n`);
    });
  });
  server.on("tlsClientError", (e) => console.log("alert", e.reason || e.message));
  server.listen(0, "::1", () => console.log("listening", server.address().port));
}

function request(socket) {
  return new Promise((resolve) => {
    let body = "";
    socket.on("data", (d) => { body += d.toString("latin1"); });
    socket.on("end", () => resolve(body));
    socket.on("close", () => resolve(body));
    socket.on("error", (e) => resolve("ERROR " + e.message));
    socket.write("GET / HTTP/1.0\r\n\r\n");
  });
}

function connect(port, options) {
  return new Promise((resolve) => {
    const socket = tls.connect({ host: "::1", port: Number(port), servername: "localhost", ...options });
    socket.once("secureConnect", () => resolve(socket));
    socket.once("error", (e) => resolve(e));
  });
}

// The ticket in a node session: node wraps the DER of an SSL_SESSION in a header ("\0nodejs:tls:session:1\0", the host name with its length) in some
// versions, so the DER starts after the host name when that header is there; in it, the OCTET STRING inside the context tag [10] (0xaa).
function findTicket(session) {
  let base = 0;
  const text = Buffer.from(session).toString("latin1");
  if (text.startsWith("\0nodejs:tls:session:")) { const at = text.indexOf("\x30\x82", text.indexOf("localhost")); base = at >= 0 ? at : 0; }
  const der = Buffer.from(session).subarray(base);
  // A tag number of 31 or more takes more bytes (the high-tag-number form): the ones that follow the first byte end at one without the top bit.
  const read = (p) => {
    const tag = der[p]; let q = p + 1;
    if ((tag & 0x1f) === 0x1f) { while (der[q] & 128) q++; q++; }
    let l = der[q], h = q + 1 - p;
    if (l & 128) { const n = l & 127; l = 0; for (let i = 0; i < n; i++) l = l * 256 + der[q + 1 + i]; h = q + 1 + n - p; }
    return { tag, length: l, header: h };
  };
  const outer = read(0); let p = outer.header;
  while (p < der.length) { const t = read(p); if (t.tag === 0xaa) { const inner = read(p + t.header); return { begin: base + p + t.header + inner.header, length: inner.length }; } p += t.header + t.length; }
  throw new Error("no ticket in the session of " + session.length + " bytes (the DER starts at " + base + ")");
}

async function main() {
  switch (mode) {
    case "server": serve(); return;
    case "client": {
      const [port, ca, suite, group, expected] = args;
      const socket = await connect(port, { ca: read(ca), minVersion: "TLSv1.3", maxVersion: "TLSv1.3", ciphers: suite, ecdhCurve: group });
      if (socket instanceof Error) { console.log("client FAIL", socket.message); process.exit(1); }
      const cipher = socket.getCipher().name; const body = (await request(socket)).replace(/\r?\n/g, " ");
      if (expected && cipher !== expected) { console.log("client FAIL cipher", cipher, "expected", expected); process.exit(1); }
      if (!body.includes("pure server:")) { console.log("client FAIL body", body); process.exit(1); }
      console.log("client ok", socket.getProtocol(), cipher, body.slice(body.indexOf("pure server:")));
      return;
    }
    case "resume": {
      const [port, ca] = args;
      const options = { ca: read(ca), minVersion: "TLSv1.3", maxVersion: "TLSv1.3" };
      const first = tls.connect({ host: "::1", port: Number(port), servername: "localhost", ...options });
      const ticket = await new Promise((resolve) => { first.once("session", (s) => resolve(s)); first.once("secureConnect", () => { first.write("GET / HTTP/1.0\r\n\r\n"); }); first.on("error", () => resolve(null)); setTimeout(() => resolve(null), 3000); });
      if (!ticket) { console.log("resume FAIL no ticket"); process.exit(1); }
      first.destroy();
      const second = await connect(port, { ...options, session: ticket });
      if (second instanceof Error) { console.log("resume FAIL", second.message); process.exit(1); }
      const reused = second.isSessionReused(); second.destroy();
      // The ticket inside the session (the DER of an SSL_SESSION: its [10] field), every byte of it changed in turn: none may resume.
      const ticketAt = findTicket(ticket);
      let damagedReused = 0;
      for (let i = 0; i < ticketAt.length; i++) {
        const bad = Buffer.from(ticket); bad[ticketAt.begin + i] ^= 0x01;
        const third = await connect(port, { ...options, session: bad });
        if (!(third instanceof Error)) { if (third.isSessionReused()) damagedReused++; third.destroy(); }
      }
      console.log("resume ok", "reused=" + reused, "ticket=" + ticketAt.length, "damaged-reused=" + damagedReused);
      return;
    }
    case "alpn": {
      const [port, ca] = args;
      const socket = await connect(port, { ca: read(ca), ALPNProtocols: ["h2", "http/1.1"] });
      if (socket instanceof Error) { console.log("alpn FAIL", socket.message); process.exit(1); }
      console.log("alpn ok", socket.alpnProtocol); socket.destroy(); return;
    }
    case "auth": {
      const [port, ca, cert, key] = args;
      const options = { ca: read(ca), minVersion: "TLSv1.3" };
      if (cert !== "none") { options.cert = read(cert); options.key = read(key); }
      const socket = await connect(port, options);
      if (socket instanceof Error) { console.log("auth refused", socket.message); return; }
      const body = (await request(socket)).replace(/\r?\n/g, " ");
      console.log(body.startsWith("ERROR") ? "auth refused " + body : "auth ok " + body.slice(body.indexOf("pure server:"))); return;
    }
    case "tls12": {
      const [port, ca, suite] = args;
      const socket = await connect(port, { ca: read(ca), minVersion: "TLSv1.2", maxVersion: "TLSv1.2", ciphers: suite });
      if (socket instanceof Error) { console.log("tls12 FAIL", socket.message); process.exit(1); }
      const body = (await request(socket)).replace(/\r?\n/g, " "); console.log("tls12 ok", socket.getCipher().name, body.slice(body.indexOf("pure server:"))); return;
    }
    default: console.error("usage: see the top of this file"); process.exit(2);
  }
}
await main();

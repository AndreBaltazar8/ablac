// The Node.js side of the TLS handshake differential (tools/tls-diff, #1139 area 3): node:tls as a peer for the hostile servers and clients of the Abla harness,
// as peer.go is for Go's crypto/tls. Node and OpenSSL's TLS library are the same code underneath, but node's own checks and defaults decide what a browser-sized
// client or server does, so it is a reference of its own.
//
//   peer.mjs client PORT COUNT        connects COUNT times to 127.0.0.1:PORT (hello-server.ab), TLS 1.2 to 1.3, a short deadline each, no certificate checks
//   peer.mjs flight PORT COUNT        as client, TLS 1.3 only (flight-server.ab, a real handshake); after a handshake that succeeds it reads for a short while
//   peer.mjs flight12 PORT COUNT      as flight, TLS 1.2 only
//   peer.mjs server PORT CERT KEY [hold [CLIENT_CA]]
//                                     listens on 127.0.0.1:PORT (0 for any), prints "listening PORT", a short deadline for each handshake, no other output; with hold
//                                     the connection is read for a short while after a successful handshake; with CLIENT_CA clients must present a certificate it issued
import tls from "node:tls";
import net from "node:net";
import fs from "node:fs";

const [mode, port, ...rest] = process.argv.slice(2);
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// One connection: resolves when it ended, however it ended.
function connect(port, options, handshakeMs, readMs) {
  return new Promise((resolve) => {
    let finished = false;
    const done = (socket) => { if (finished) return; finished = true; clearTimeout(timer); try { socket.destroy(); } catch (e) { /* gone */ } resolve(); };
    const raw = net.connect({ host: "127.0.0.1", port: Number(port) });
    const timer = setTimeout(() => done(raw), 2000);
    raw.on("error", () => done(raw));
    raw.on("connect", () => {
      const secure = tls.connect({ socket: raw, rejectUnauthorized: false, servername: "localhost", ...options });
      const deadline = setTimeout(() => done(secure), handshakeMs);
      secure.on("error", () => { clearTimeout(deadline); done(secure); });
      secure.on("close", () => { clearTimeout(deadline); done(secure); });
      secure.on("secureConnect", () => {
        clearTimeout(deadline);
        if (readMs > 0) { secure.on("data", () => {}); setTimeout(() => done(secure), readMs); } else done(secure);
      });
    });
  });
}

async function client(count, options, handshakeMs, readMs) {
  for (let i = 0; i < count; i++) await connect(port, options, handshakeMs, readMs);
}

function server(certFile, keyFile, hold, clientCa) {
  const options = { key: fs.readFileSync(keyFile), cert: fs.readFileSync(certFile), minVersion: "TLSv1.2", handshakeTimeout: 400 };
  if (clientCa) { options.ca = fs.readFileSync(clientCa); options.requestCert = true; options.rejectUnauthorized = true; }
  const listener = tls.createServer(options, (socket) => {
    socket.on("error", () => {});
    if (hold) { socket.setTimeout(900, () => socket.destroy()); socket.on("data", () => {}); socket.on("end", () => socket.destroy()); } else socket.destroy();
  });
  listener.on("tlsClientError", () => {});
  listener.on("error", (e) => { console.error("peer:", e.message); process.exit(2); });
  listener.listen(Number(port), "127.0.0.1", () => console.log("listening", listener.address().port));
}

switch (mode) {
  case "client": await client(Number(rest[0] ?? 1), { minVersion: "TLSv1.2" }, 450, 0); break;
  case "flight": await client(Number(rest[0] ?? 1), { minVersion: "TLSv1.3", maxVersion: "TLSv1.3" }, 900, 300); break;
  case "flight12": await client(Number(rest[0] ?? 1), { minVersion: "TLSv1.2", maxVersion: "TLSv1.2" }, 900, 300); break;
  case "flight12o": await client(Number(rest[0] ?? 1), { minVersion: "TLSv1.2", maxVersion: "TLSv1.3" }, 900, 300); break;
  case "server": server(rest[0], rest[1], rest[2] === "hold", rest[3]); break;
  default: console.error("usage: peer.mjs client|flight|flight12 PORT COUNT | peer.mjs server PORT CERT KEY [hold [CLIENT_CA]]"); process.exit(2);
}

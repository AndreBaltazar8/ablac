// A fake name server on 127.0.0.1 (UDP and TCP on one port) that answers each query from a table of crafted replies, chosen by the query's
// first label ("c<N>"). Writes the port to <dir>/port and the expectations to <dir>/expected.tsv, then serves until <dir>/stop exists.
//   node fake-dns.mjs <dir>
import dgram from "node:dgram";
import net from "node:net";
import { writeFileSync, existsSync } from "node:fs";
const dir = process.argv[2];
const u16 = (n) => Buffer.from([(n >> 8) & 255, n & 255]);
const u32 = (n) => Buffer.from([(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]);
const labels = (...ls) => Buffer.concat([...ls.map((l) => Buffer.concat([Buffer.from([Buffer.byteLength(l, "latin1")]), Buffer.from(l, "latin1")])), Buffer.from([0])]);
const nameOf = (s) => labels(...s.split("."));
const ptr = (off) => Buffer.from([0xc0 | (off >> 8), off & 255]);
const header = (id, flags, qd, an, ns = 0, ar = 0) => Buffer.concat([u16(id), u16(flags), u16(qd), u16(an), u16(ns), u16(ar)]);
const question = (name, type = 1, cls = 1) => Buffer.concat([name, u16(type), u16(cls)]);
const rr = (owner, type, rdata, { cls = 1, ttl = 300, rdlen = null } = {}) => Buffer.concat([owner, u16(type), u16(cls), u32(ttl), u16(rdlen ?? rdata.length), rdata]);
const ip = (s) => Buffer.from(s.split(".").map(Number));
const OK = 0x8180, TC = 0x0200;
// A reply to query q: the question copied, then the given answer bytes.
const reply = (q, { flags = OK, an = 1, answers = Buffer.alloc(0), qd = 1, id = null, questionBytes = null } = {}) =>
  Buffer.concat([header(id ?? q.id, flags, qd, an), questionBytes ?? question(q.nameBytes, q.type), answers]);
const QP = ptr(12); // the question's name
const cases = [];
const add = (tag, expect, udp, tcp = null) => cases.push({ tag, expect, udp, tcp });
// --- valid
add("valid,simple", "ok 1.2.3.4", (q) => [{ data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("valid,two", "ok 1.2.3.4,5.6.7.8", (q) => [{ data: reply(q, { an: 2, answers: Buffer.concat([rr(QP, 1, ip("1.2.3.4")), rr(QP, 1, ip("5.6.7.8"))]) }) }]);
add("valid,uncompressed-owner", "ok 1.2.3.4", (q) => [{ data: reply(q, { answers: rr(q.nameBytes, 1, ip("1.2.3.4")) }) }]);
add("valid,ttl-msb", "ok 1.2.3.4 ttl0", (q) => [{ data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4"), { ttl: 0x80000001 }) }) }]);
// --- compression
add("compress,self-loop", "fail", (q) => [{ data: reply(q, { answers: rr(ptr(12 + q.nameBytes.length + 4), 1, ip("6.6.6.6")) }) }]);
add("compress,forward", "fail", (q) => [{ data: reply(q, { answers: rr(ptr(400), 1, ip("6.6.6.6")) }) }]);
add("compress,past-end", "fail", (q) => [{ data: reply(q, { answers: rr(Buffer.from([0xc3, 0xff]), 1, ip("6.6.6.6")) }) }]);
add("compress,truncated-pointer", "fail", (q) => [{ data: Buffer.concat([reply(q, { answers: Buffer.alloc(0) }), Buffer.from([0xc0])]) }]);
add("compress,into-header", "nodata|fail", (q) => [{ data: reply(q, { answers: rr(ptr(2), 1, ip("6.6.6.6")) }) }]);
add("compress,label-then-loop", "fail", (q) => { const at = 12 + q.nameBytes.length + 4; return [{ data: reply(q, { answers: rr(Buffer.concat([Buffer.from([1, 120]), ptr(at)]), 1, ip("6.6.6.6")) }) }]; });
// --- label and name limits
add("limit,label-64", "fail", (q) => [{ data: reply(q, { answers: rr(Buffer.concat([Buffer.from([64]), Buffer.alloc(64, 97), Buffer.from([0])]), 1, ip("6.6.6.6")) }) }]);
add("limit,label-flags-01", "fail", (q) => [{ data: reply(q, { answers: rr(Buffer.from([0x41, 97, 0]), 1, ip("6.6.6.6")) }) }]);
add("limit,name-over-255", "fail", (q) => { const l = Buffer.concat([Buffer.from([63]), Buffer.alloc(63, 98)]); return [{ data: reply(q, { answers: rr(Buffer.concat([l, l, l, l, Buffer.from([0])]), 1, ip("6.6.6.6")) }) }]; });
add("limit,name-255-via-pointer", "fail", (q) => { const l = Buffer.concat([Buffer.from([63]), Buffer.alloc(63, 98)]); const base = 12 + q.nameBytes.length + 4; const ext = Buffer.concat([l, l, l, Buffer.from([0])]); const first = rr(ext, 16, Buffer.from([0]), {}); return [{ data: reply(q, { an: 2, answers: Buffer.concat([first, rr(Buffer.concat([l, ptr(base)]), 1, ip("6.6.6.6"))]) }) }]; });
// --- truncated records and RDLENGTH
add("trunc,missing-answer", "fail", (q) => [{ data: reply(q, { an: 2, answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("trunc,rdlength-past-end", "fail", (q) => [{ data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4"), { rdlen: 40 }) }) }]);
add("trunc,record-header-cut", "fail", (q) => [{ data: reply(q, { answers: Buffer.concat([QP, u16(1), u16(1)]) }) }]);
add("trunc,a-rdlength-5", "nodata|fail", (q) => [{ data: reply(q, { answers: rr(QP, 1, Buffer.from([1, 2, 3, 4, 5])) }) }]);
add("trunc,a-rdlength-3", "nodata|fail", (q) => [{ data: reply(q, { answers: rr(QP, 1, Buffer.from([1, 2, 3])) }) }]);
add("trunc,cname-rdlength-short", "nodata|fail", (q) => [{ data: reply(q, { an: 2, answers: Buffer.concat([rr(QP, 5, nameOf("x.example"), { rdlen: 3 }), rr(nameOf("x.example"), 1, ip("6.6.6.6"))]) }) }]);
add("trunc,header-only", "fail|timeout", (q) => [{ data: header(q.id, OK, 1, 1) }]);
// --- identifier, question and source
add("match,wrong-id-first", "ok 1.2.3.4", (q) => [{ data: reply(q, { id: q.id ^ 1, answers: rr(QP, 1, ip("6.6.6.6")) }) }, { data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("match,other-name-first", "ok 1.2.3.4", (q) => [{ data: reply(q, { questionBytes: question(nameOf("evil.test")), answers: rr(QP, 1, ip("6.6.6.6")) }) }, { data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("match,case-0x20", "ok 1.2.3.4", (q) => [{ data: reply(q, { questionBytes: question(Buffer.from(q.nameBytes.toString("latin1").toUpperCase(), "latin1"), q.type), answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("match,other-type-first", "ok 1.2.3.4", (q) => [{ data: reply(q, { questionBytes: question(q.nameBytes, 28), answers: rr(QP, 1, ip("6.6.6.6")) }) }, { data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("match,other-class-first", "ok 1.2.3.4", (q) => [{ data: reply(q, { questionBytes: question(q.nameBytes, 1, 3), answers: rr(QP, 1, ip("6.6.6.6")) }) }, { data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("match,no-qr-first", "ok 1.2.3.4", (q) => [{ data: reply(q, { flags: 0x0100, answers: rr(QP, 1, ip("6.6.6.6")) }) }, { data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("match,two-questions-first", "ok 1.2.3.4", (q) => [{ data: reply(q, { qd: 2, questionBytes: Buffer.concat([question(q.nameBytes, q.type), question(q.nameBytes, q.type)]), answers: rr(QP, 1, ip("6.6.6.6")) }) }, { data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("match,other-port-first", "ok 1.2.3.4", (q) => [{ from: "other", data: reply(q, { answers: rr(QP, 1, ip("6.6.6.6")) }) }, { data: reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }) }]);
add("match,only-other-port", "timeout", (q) => [{ from: "other", data: reply(q, { answers: rr(QP, 1, ip("6.6.6.6")) }) }]);
// --- TC
add("tc,empty-udp", "ok 1.2.3.4", (q) => [{ data: reply(q, { flags: OK | TC, an: 0 }) }], (q) => reply(q, { answers: rr(QP, 1, ip("1.2.3.4")) }));
add("tc,partial-udp", "ok 1.2.3.4,5.6.7.8", (q) => [{ data: reply(q, { flags: OK | TC, an: 1, answers: rr(QP, 1, ip("1.2.3.4")) }) }], (q) => reply(q, { an: 2, answers: Buffer.concat([rr(QP, 1, ip("1.2.3.4")), rr(QP, 1, ip("5.6.7.8"))]) }));
add("tc,cut-record", "ok 1.2.3.4,5.6.7.8", (q) => [{ data: Buffer.concat([reply(q, { flags: OK | TC, an: 2, answers: rr(QP, 1, ip("1.2.3.4")) }), QP]) }], (q) => reply(q, { an: 2, answers: Buffer.concat([rr(QP, 1, ip("1.2.3.4")), rr(QP, 1, ip("5.6.7.8"))]) }));
add("tc,tcp-wrong-id", "fail|timeout", (q) => [{ data: reply(q, { flags: OK | TC, an: 0 }) }], (q) => reply(q, { id: q.id ^ 1, answers: rr(QP, 1, ip("6.6.6.6")) }));
// --- CNAME
add("cname,chain-3", "ok 1.2.3.4", (q) => [{ data: reply(q, { an: 4, answers: Buffer.concat([rr(QP, 5, nameOf("a.example")), rr(nameOf("a.example"), 5, nameOf("b.example")), rr(nameOf("b.example"), 5, nameOf("c.example")), rr(nameOf("c.example"), 1, ip("1.2.3.4"))]) }) }]);
add("cname,case", "ok 1.2.3.4", (q) => [{ data: reply(q, { an: 2, answers: Buffer.concat([rr(QP, 5, nameOf("A.Example")), rr(nameOf("a.EXAMPLE"), 1, ip("1.2.3.4"))]) }) }]);
add("cname,loop", "nodata|fail", (q) => [{ data: reply(q, { an: 3, answers: Buffer.concat([rr(QP, 5, nameOf("a.example")), rr(nameOf("a.example"), 5, q.nameBytes), rr(nameOf("z.example"), 1, ip("6.6.6.6"))]) }) }]);
add("cname,chain-10", "nodata|fail", (q) => { const rs = [rr(QP, 5, nameOf("n0.example"))]; for (let i = 0; i < 9; i++) rs.push(rr(nameOf(`n${i}.example`), 5, nameOf(`n${i + 1}.example`))); rs.push(rr(nameOf("n9.example"), 1, ip("6.6.6.6"))); return [{ data: reply(q, { an: rs.length, answers: Buffer.concat(rs) }) }]; });
add("cname,a-before-cname", "ok 1.2.3.4", (q) => [{ data: reply(q, { an: 2, answers: Buffer.concat([rr(nameOf("a.example"), 1, ip("1.2.3.4")), rr(QP, 5, nameOf("a.example"))]) }) }]);
add("cname,unrelated-a", "nodata", (q) => [{ data: reply(q, { answers: rr(nameOf("victim.example"), 1, ip("6.6.6.6")) }) }]);
add("cname,owner-label-with-dot", "ok 1.2.3.4", (q) => [{ data: reply(q, { an: 2, answers: Buffer.concat([rr(labels(q.name), 1, ip("6.6.6.6")), rr(QP, 1, ip("1.2.3.4"))]) }) }]);
add("cname,class-ch", "nodata", (q) => [{ data: reply(q, { answers: rr(QP, 1, ip("6.6.6.6"), { cls: 3 }) }) }]);
// --- response codes
add("rcode,nxdomain", "nx", (q) => [{ data: reply(q, { flags: 0x8183, an: 0 }) }]);
add("rcode,servfail", "fail", (q) => [{ data: reply(q, { flags: 0x8182, an: 0 }) }]);
add("rcode,refused", "fail", (q) => [{ data: reply(q, { flags: 0x8185, an: 0 }) }]);
add("rcode,nxdomain-wrong-id", "timeout", (q) => [{ data: reply(q, { id: q.id ^ 1, flags: 0x8183, an: 0 }) }]);
// The query: identifier, name, type.
const parseQuery = (b) => { let o = 12; const ls = []; while (b[o]) { ls.push(b.slice(o + 1, o + 1 + b[o]).toString("latin1")); o += 1 + b[o]; } return { id: b.readUInt16BE(0), name: ls.join("."), nameBytes: b.slice(12, o + 1), type: b.readUInt16BE(o + 1) }; };
const caseOf = (q) => cases[Number(q.name.split(".")[0].slice(1))];
writeFileSync(`${dir}/expected.tsv`, cases.map((c, i) => `${i}\t${c.tag}\t${c.expect}`).join("\n") + "\n");
const other = dgram.createSocket("udp4");
other.bind(0, "127.0.0.1");
// UDP takes a free port from the system, and TCP must use the same number. Another process can already hold that number for TCP, so
// a port whose TCP listen fails with EADDRINUSE is given back and the pair is tried again on a new one.
const start = (attempt) => {
  const main = dgram.createSocket("udp4");
  main.on("message", (msg, rinfo) => {
    const q = parseQuery(msg); const c = caseOf(q); if (!c) return;
    for (const p of c.udp(q)) (p.from === "other" ? other : main).send(p.data, rinfo.port, rinfo.address);
  });
  main.bind(0, "127.0.0.1", () => {
    const port = main.address().port;
    const tcp = net.createServer((s) => {
      let buf = Buffer.alloc(0);
      s.on("data", (d) => { buf = Buffer.concat([buf, d]); if (buf.length >= 2 && buf.length >= 2 + buf.readUInt16BE(0)) { const q = parseQuery(buf.slice(2, 2 + buf.readUInt16BE(0))); const c = caseOf(q); if (c && c.tcp) { const r = c.tcp(q); s.end(Buffer.concat([u16(r.length), r])); } else s.end(); } });
      s.on("error", () => {});
    });
    tcp.on("error", (e) => {
      if (e.code !== "EADDRINUSE" || attempt >= 50) throw e;
      main.close(() => start(attempt + 1));
    });
    tcp.listen(port, "127.0.0.1", () => writeFileSync(`${dir}/port`, String(port)));
  });
};
start(1);
const timer = setInterval(() => { if (existsSync(`${dir}/stop`)) { clearInterval(timer); process.exit(0); } }, 100);

// Our HTTP/2 client against hostile servers, with node's http2 client as the reference on the same server.
//
//   client-differential.mjs OUR_CLIENT_COMMAND...   the command takes the port and prints "RESULT ok STATUS BYTES PROTOCOL" or "RESULT error TEXT"
//                                                   (tools/http2-node/client.ab: `client PORT`)
//
// Each scenario is a server for one connection: raw frames (a fake server that sends SETTINGS, then, when the client's first request arrives, whatever the scenario says)
// or node's own http2 server with options. Both clients run against a fresh instance, one after the other, and each ends as "ok STATUS BYTES" or "error". A scenario where
// our client ends ok and node's errors is a FINDING (we took what node refuses; a refusal by node of something a client may take is listed as policy); ours erroring where
// node takes it is "stricter"; two oks with another status or size is "differs". A client that never answers within 12 s is "hung". Exit status 1 for a FINDING, a difference or a hang.
import net from "node:net";
import http2 from "node:http2";
import { spawn } from "node:child_process";

const PREFACE_LENGTH = 24;
const END_STREAM = 1, END_HEADERS = 4, PADDED = 8, ACK = 1;
const DATA = 0, HEADERS = 1, PRIORITY = 2, RST_STREAM = 3, SETTINGS = 4, PUSH_PROMISE = 5, PING = 6, GOAWAY = 7, WINDOW_UPDATE = 8, CONTINUATION = 9;
const u32 = (n) => { const b = Buffer.alloc(4); b.writeUInt32BE(n >>> 0); return b; };
const u16 = (n) => { const b = Buffer.alloc(2); b.writeUInt16BE(n); return b; };
const frame = (type, flags, stream, payload = Buffer.alloc(0), length) => { const h = Buffer.alloc(9); h.writeUIntBE(length ?? payload.length, 0, 3); h[3] = type; h[4] = flags; h.writeUInt32BE(stream >>> 0, 5); return Buffer.concat([h, payload]); };
const settings = (pairs, flags = 0) => frame(SETTINGS, flags, 0, Buffer.concat(pairs.map(([id, v]) => Buffer.concat([u16(id), u32(v)]))));
const prefixInt = (bits, first, value) => { const max = (1 << bits) - 1; if (value < max) return Buffer.from([first | value]); const out = [first | max]; let v = BigInt(value) - BigInt(max); while (v >= 128n) { out.push(Number(v & 127n) | 128); v >>= 7n; } out.push(Number(v)); return Buffer.from(out); };
const literal = (name, value) => Buffer.concat([Buffer.from([0x00]), prefixInt(7, 0, name.length), Buffer.from(name), prefixInt(7, 0, value.length), Buffer.from(value)]);
const status = (code) => Buffer.concat([Buffer.from([0x08]), prefixInt(7, 0, code.length), Buffer.from(code)]);    // :status with a literal value (name index 8)
const S200 = Buffer.from([0x88]);
const headers = (sid, block, flags = END_HEADERS) => frame(HEADERS, flags, sid, block);
const data = (sid, n, flags = 0) => frame(DATA, flags, sid, Buffer.alloc(n, 0x61));
const goaway = (last, code = 0) => frame(GOAWAY, 0, 0, Buffer.concat([u32(last), u32(code)]));
const rst = (sid, code = 8) => frame(RST_STREAM, 0, sid, u32(code));
const cont = (sid, payload, flags = 0) => frame(CONTINUATION, flags, sid, payload);
const wu = (sid, n) => frame(WINDOW_UPDATE, 0, sid, u32(n));
const ok200 = (sid, n = 5) => [headers(sid, S200), data(sid, n, END_STREAM)];
const split = (sid, block, size) => { const out = [headers(sid, block.subarray(0, size), 0)]; for (let o = size; o < block.length; o += size) out.push(cont(sid, block.subarray(o, o + size), o + size >= block.length ? END_HEADERS : 0)); return out; };

const scenarios = [];
// A raw scenario: `first` frames go out when the connection opens (after the server SETTINGS), `respond(sid)` when the first request arrives.
const raw = (group, name, respond, o = {}) => scenarios.push({ group, name, respond, ...o });
const nodeServer = (group, name, options, handler, o = {}) => scenarios.push({ group, name, node: { options, handler }, ...o });
// ---- the baseline and SETTINGS
raw("baseline", "a plain response", (s) => ok200(s));
raw("baseline", "a response with a 1 MiB body", (s) => [headers(s, S200), ...Array.from({ length: 64 }, () => data(s, 16384)), data(s, 0, END_STREAM)]);
raw("baseline", "HEADERS with END_STREAM and no body", (s) => [headers(s, S200, END_HEADERS | END_STREAM)]);
raw("baseline", "a 204 with no body", (s) => [headers(s, status("204"), END_HEADERS | END_STREAM)]);
raw("baseline", "a response with trailers", (s) => [headers(s, S200), data(s, 3), headers(s, literal("x-trailer", "1"), END_HEADERS | END_STREAM)]);
raw("baseline", "103 then 200", (s) => [headers(s, status("103")), headers(s, S200), data(s, 3, END_STREAM)]);
raw("settings", "ENABLE_PUSH = 1 from a server", (s) => ok200(s), { settings: [[2, 1]] });
raw("settings", "ENABLE_PUSH = 2", (s) => ok200(s), { settings: [[2, 2]] });
raw("settings", "INITIAL_WINDOW_SIZE = 2^31", (s) => ok200(s), { settings: [[4, 0x80000000]] });
raw("settings", "INITIAL_WINDOW_SIZE = 2^31 - 1", (s) => ok200(s), { settings: [[4, 0x7fffffff]] });
raw("settings", "INITIAL_WINDOW_SIZE = 0, then WINDOW_UPDATE", (s) => [headers(s, S200), wu(s, 100), data(s, 5, END_STREAM)], { settings: [[4, 0]] });
raw("settings", "MAX_FRAME_SIZE = 16383", (s) => ok200(s), { settings: [[5, 16383]] });
raw("settings", "MAX_FRAME_SIZE = 2^24", (s) => ok200(s), { settings: [[5, 16777216]] });
raw("settings", "MAX_FRAME_SIZE = 2^24 - 1", (s) => ok200(s), { settings: [[5, 16777215]] });
raw("settings", "MAX_CONCURRENT_STREAMS = 0", (s) => ok200(s), { settings: [[3, 0]] });
raw("settings", "HEADER_TABLE_SIZE = 0", (s) => ok200(s), { settings: [[1, 0]] });
raw("settings", "HEADER_TABLE_SIZE = 2^32 - 1", (s) => ok200(s), { settings: [[1, 0xffffffff]] });
raw("settings", "unknown setting", (s) => ok200(s), { settings: [[0x99, 7]] });
raw("settings", "SETTINGS of length 5", (s) => ok200(s), { first: [frame(SETTINGS, 0, 0, Buffer.alloc(5))] });
raw("settings", "SETTINGS ACK with a payload", (s) => ok200(s), { first: [frame(SETTINGS, ACK, 0, Buffer.alloc(6))] });
raw("settings", "SETTINGS on stream 1", (s) => ok200(s), { first: [frame(SETTINGS, 0, 1)] });
raw("settings", "an extra SETTINGS ACK", (s) => ok200(s), { first: [frame(SETTINGS, ACK, 0)] });
raw("settings", "no SETTINGS at all, a response at once", (s) => ok200(s), { noSettings: true });
raw("settings", "the connection starts with a HEADERS frame", (s) => ok200(s), { noSettings: true, first: [headers(1, S200)] });
// ---- the response: :status and headers
for (const code of ["abc", "99", "1000", "200 OK", "+200", "0200", "", "000"]) raw("status", `:status ${JSON.stringify(code)}`, (s) => [headers(s, status(code), END_HEADERS | END_STREAM)]);
raw("status", "no :status", (s) => [headers(s, literal("x-a", "1"), END_HEADERS | END_STREAM)]);
raw("status", ":status twice", (s) => [headers(s, Buffer.concat([S200, S200]), END_HEADERS | END_STREAM)]);
raw("status", ":status after a regular header", (s) => [headers(s, Buffer.concat([literal("x-a", "1"), S200]), END_HEADERS | END_STREAM)]);
raw("status", "an unknown pseudo-header", (s) => [headers(s, Buffer.concat([S200, literal(":foo", "1")]), END_HEADERS | END_STREAM)]);
raw("status", ":method in a response", (s) => [headers(s, Buffer.concat([S200, literal(":method", "GET")]), END_HEADERS | END_STREAM)]);
raw("status", "an uppercase header name", (s) => [headers(s, Buffer.concat([S200, literal("X-Up", "1")]), END_HEADERS | END_STREAM)]);
raw("status", "a connection header", (s) => [headers(s, Buffer.concat([S200, literal("connection", "close")]), END_HEADERS | END_STREAM)]);
raw("status", "transfer-encoding: chunked", (s) => [headers(s, Buffer.concat([S200, literal("transfer-encoding", "chunked")]), END_HEADERS | END_STREAM)]);
raw("status", "a NUL in a header value", (s) => [headers(s, Buffer.concat([S200, literal("x-a", "a\0b")]), END_HEADERS | END_STREAM)]);
raw("status", "a space in a header name", (s) => [headers(s, Buffer.concat([S200, literal("x a", "1")]), END_HEADERS | END_STREAM)]);
raw("status", "an empty header name", (s) => [headers(s, Buffer.concat([S200, literal("", "1")]), END_HEADERS | END_STREAM)]);
raw("status", "100 final (END_STREAM)", (s) => [headers(s, status("100"), END_HEADERS | END_STREAM)]);
raw("status", "1xx with a body", (s) => [headers(s, status("103")), data(s, 3), headers(s, S200, END_HEADERS | END_STREAM)]);
raw("status", "101 Switching Protocols", (s) => [headers(s, status("101"), END_HEADERS | END_STREAM)]);
raw("status", "200 then a second 200 (not trailers)", (s) => [headers(s, S200), headers(s, S200), data(s, 3, END_STREAM)]);
raw("status", "trailers with a pseudo-header", (s) => [headers(s, S200), data(s, 3), headers(s, literal(":status", "200"), END_HEADERS | END_STREAM)]);
raw("status", "trailers without END_STREAM", (s) => [headers(s, S200), data(s, 3), headers(s, literal("x-t", "1"), END_HEADERS), data(s, 1, END_STREAM)]);
raw("status", "a 204 with a body", (s) => [headers(s, status("204")), data(s, 5, END_STREAM)]);
raw("status", "a 304 with a body", (s) => [headers(s, status("304")), data(s, 5, END_STREAM)]);
// ---- content-length
const cl = (n, body, extra = []) => (s) => [headers(s, Buffer.concat([S200, literal("content-length", n), ...extra])), ...(body ? [data(s, body, END_STREAM)] : [data(s, 0, END_STREAM)])];
raw("length", "content-length 5, body 5", cl("5", 5));
raw("length", "content-length 5, body 3", cl("5", 3));
raw("length", "content-length 3, body 5", cl("3", 5));
raw("length", "content-length 5, no body", cl("5", 0));
raw("length", "content-length 0, body 3", cl("0", 3));
raw("length", "content-length twice, equal", cl("5", 5, [literal("content-length", "5")]));
raw("length", "content-length twice, different", cl("5", 5, [literal("content-length", "6")]));
raw("length", "content-length: +5", cl("+5", 5));
raw("length", "content-length: 5, 5", cl("5, 5", 5));
raw("length", "content-length: abc", cl("abc", 5));
raw("length", "content-length: 99999999999999999999", cl("99999999999999999999", 5));
raw("length", "content-length 4294967296, body 5", cl("4294967296", 5));
raw("length", "HEAD-like 204 with content-length", (s) => [headers(s, Buffer.concat([status("204"), literal("content-length", "5")]), END_HEADERS | END_STREAM)]);
// ---- header blocks: sizes, CONTINUATION
const bigBlock = (n) => Buffer.concat([S200, literal("x-big", "a".repeat(n))]);
raw("blocks", "HEADERS + CONTINUATION", (s) => split(s, Buffer.concat([S200, literal("x-a", "abcdefgh")]), 6).concat([data(s, 3, END_STREAM)]));
raw("blocks", "a 10 KiB header value", (s) => [...split(s, bigBlock(10000), 16384), data(s, 3, END_STREAM)]);
raw("blocks", "a 64 KiB header value", (s) => [...split(s, bigBlock(65536), 16384), data(s, 3, END_STREAM)]);
raw("blocks", "a 1 MiB header value", (s) => [...split(s, bigBlock(1048576), 16384), data(s, 3, END_STREAM)]);
raw("blocks", "a 16 MiB header block, never ending", (s) => [headers(s, S200, 0), ...Array.from({ length: 1024 }, () => cont(s, Buffer.alloc(16384, 0x84)))]);
raw("blocks", "10000 empty CONTINUATION frames", (s) => [headers(s, S200, 0), ...Array.from({ length: 10000 }, () => cont(s, Buffer.alloc(0)))]);
raw("blocks", "a header block in 200 one-byte frames", (s) => { const b = Buffer.concat([S200, literal("x-a", "v".repeat(190))]); return [headers(s, b.subarray(0, 1), 0), ...[...b.subarray(1)].map((x, i, a) => cont(s, Buffer.from([x]), i === a.length - 1 ? END_HEADERS : 0)), data(s, 3, END_STREAM)]; });
raw("blocks", "5000 header fields", (s) => [...split(s, Buffer.concat([S200, ...Array.from({ length: 5000 }, (_, i) => literal("x-" + i, "v"))]), 16384), data(s, 3, END_STREAM)]);
raw("blocks", "CONTINUATION on another stream", (s) => [headers(s, S200, 0), cont(3, Buffer.alloc(0), END_HEADERS)]);
raw("blocks", "another frame between HEADERS and CONTINUATION", (s) => [headers(s, S200, 0), frame(PING, 0, 0, Buffer.alloc(8)), cont(s, Buffer.alloc(0), END_HEADERS)]);
raw("blocks", "CONTINUATION with no HEADERS", (s) => [cont(s, S200, END_HEADERS)]);
raw("blocks", "HEADERS on stream 0", (s) => [headers(0, S200)]);
raw("blocks", "padded HEADERS", (s) => [frame(HEADERS, END_HEADERS | PADDED, s, Buffer.concat([Buffer.from([3]), S200, Buffer.alloc(3)])), data(s, 3, END_STREAM)]);
raw("blocks", "padded HEADERS, pad length too long", (s) => [frame(HEADERS, END_HEADERS | PADDED, s, Buffer.concat([Buffer.from([50]), S200]))]);
raw("blocks", "HEADERS with PRIORITY on itself", (s) => [frame(HEADERS, END_HEADERS | 0x20, s, Buffer.concat([u32(s), Buffer.from([10]), S200])), data(s, 3, END_STREAM)]);
// ---- HPACK in the response
raw("hpack", "a table size update past the limit", (s) => [headers(s, Buffer.concat([prefixInt(5, 0x20, 100000), S200])), data(s, 3, END_STREAM)]);
raw("hpack", "a table size update after a field", (s) => [headers(s, Buffer.concat([S200, Buffer.from([0x20])])), data(s, 3, END_STREAM)]);
raw("hpack", "index 0", (s) => [headers(s, Buffer.from([0x80]))]);
raw("hpack", "an index past the table", (s) => [headers(s, Buffer.concat([S200, Buffer.from([0xff, 0xe0, 0x01])])), data(s, 3, END_STREAM)]);
raw("hpack", "an integer of 2^40", (s) => [headers(s, Buffer.concat([S200, prefixInt(7, 0x80, 2 ** 40)])), data(s, 3, END_STREAM)]);
raw("hpack", "Huffman padding of zeros", (s) => [headers(s, Buffer.concat([S200, Buffer.from([0x00, 0x01, 0x61, 0x81, 0x18])])), data(s, 3, END_STREAM)]);
raw("hpack", "Huffman with EOS inside", (s) => [headers(s, Buffer.concat([S200, Buffer.from([0x00, 0x01, 0x61, 0x84, 0xff, 0xff, 0xff, 0xff])])), data(s, 3, END_STREAM)]);
raw("hpack", "a string longer than the block", (s) => [headers(s, Buffer.concat([S200, Buffer.from([0x00, 0x01, 0x61, 0x7f, 0x7f])])), data(s, 3, END_STREAM)]);
raw("hpack", "a literal indexed past the table size", (s) => [headers(s, Buffer.concat([Buffer.from([0x20]), S200, Buffer.from([0x40, 0x01, 0x61, 0x7f, ...Buffer.alloc(0)])])), data(s, 3, END_STREAM)]);
// ---- push promise
const promise = (sid, promised, block = Buffer.concat([Buffer.from([0x82, 0x86, 0x84, 0x41, 3]), Buffer.from("a.b")])) => frame(PUSH_PROMISE, END_HEADERS, sid, Buffer.concat([u32(promised), block]));
raw("push", "PUSH_PROMISE although push is disabled", (s) => [promise(s, 2), ...ok200(s)]);
raw("push", "PUSH_PROMISE with an odd promised id", (s) => [promise(s, 3), ...ok200(s)]);
raw("push", "PUSH_PROMISE on stream 0", (s) => [promise(0, 2), ...ok200(s)]);
raw("push", "PUSH_PROMISE on an idle stream", (s) => [promise(5, 2), ...ok200(s)]);
raw("push", "1000 PUSH_PROMISEs", (s) => [...Array.from({ length: 1000 }, (_, i) => promise(s, 2 * i + 2)), ...ok200(s)]);
raw("push", "PUSH_PROMISE with a padded body that is too short", (s) => [frame(PUSH_PROMISE, END_HEADERS | PADDED, s, Buffer.from([200, 0, 0, 0, 2])), ...ok200(s)]);
// ---- flow control abuse by the server
raw("flow", "DATA of exactly the client's window", (s) => [headers(s, S200), ...Array.from({ length: 4 }, () => data(s, 16384)), data(s, 16383, END_STREAM)]);
raw("flow", "DATA past the connection window, no END_STREAM", (s) => [headers(s, S200), ...Array.from({ length: 40 }, () => data(s, 16384))]);
raw("flow", "DATA past the connection window across streams", (s) => [headers(s, S200), ...Array.from({ length: 40 }, () => data(s, 16384))], { ignoreWindow: true });
raw("flow", "WINDOW_UPDATE of 0 on the connection", (s) => [wu(0, 0), ...ok200(s)]);
raw("flow", "WINDOW_UPDATE of 0 on the stream", (s) => [headers(s, S200), wu(s, 0), data(s, 3, END_STREAM)]);
raw("flow", "WINDOW_UPDATE past 2^31 - 1 on the connection", (s) => [wu(0, 0x7fffffff), wu(0, 0x7fffffff), ...ok200(s)]);
raw("flow", "WINDOW_UPDATE past 2^31 - 1 on the stream", (s) => [headers(s, S200), wu(s, 0x7fffffff), wu(s, 0x7fffffff), data(s, 3, END_STREAM)]);
raw("flow", "WINDOW_UPDATE on an idle stream", (s) => [wu(9, 5), ...ok200(s)]);
raw("flow", "DATA on stream 0", (s) => [data(0, 5), ...ok200(s)]);
raw("flow", "DATA before HEADERS", (s) => [data(s, 5), ...ok200(s)]);
raw("flow", "DATA on an idle stream", (s) => [data(9, 5), ...ok200(s)]);
raw("flow", "DATA after END_STREAM", (s) => [headers(s, S200), data(s, 3, END_STREAM), data(s, 3)]);
raw("flow", "HEADERS after END_STREAM", (s) => [headers(s, S200, END_HEADERS | END_STREAM), headers(s, S200)]);
raw("flow", "a response on an even stream", (s) => [headers(2, S200, END_HEADERS | END_STREAM), ...ok200(s)]);
raw("flow", "a response on the wrong odd stream", (s) => [headers(3, S200, END_HEADERS | END_STREAM), ...ok200(s)]);
raw("flow", "RST_STREAM before the response", (s) => [rst(s), ...ok200(s)]);
raw("flow", "RST_STREAM with code 0 after the headers", (s) => [headers(s, S200), rst(s, 0)]);
raw("flow", "RST_STREAM(REFUSED_STREAM)", (s) => [rst(s, 7)]);
raw("flow", "RST_STREAM on stream 0", (s) => [rst(0), ...ok200(s)]);
raw("flow", "RST_STREAM of length 3", (s) => [frame(RST_STREAM, 0, s, Buffer.alloc(3)), ...ok200(s)]);
// ---- GOAWAY races
raw("goaway", "GOAWAY(last 0) at once, nothing else", () => [], { first: [goaway(0)] });
raw("goaway", "GOAWAY(last 1) at once, then the response", (s) => ok200(s), { first: [goaway(1)] });
raw("goaway", "GOAWAY(last 0) after the request arrived", (s) => [goaway(0)]);
raw("goaway", "GOAWAY(last 1) then the response", (s) => [goaway(1), ...ok200(s)]);
raw("goaway", "GOAWAY(last 1) then the headers, then the data", (s) => [goaway(1), headers(s, S200), data(s, 3, END_STREAM)]);
raw("goaway", "GOAWAY with an error code then a response", (s) => [goaway(1, 2), ...ok200(s)]);
raw("goaway", "two GOAWAYs, the second with a higher last stream", (s) => [goaway(1), goaway(5), ...ok200(s)]);
raw("goaway", "GOAWAY with the reserved bit", (s) => [frame(GOAWAY, 0, 0, Buffer.concat([u32(0x80000001), u32(0)])), ...ok200(s)]);
raw("goaway", "GOAWAY of length 7", (s) => [frame(GOAWAY, 0, 0, Buffer.alloc(7)), ...ok200(s)]);
raw("goaway", "GOAWAY on stream 1", (s) => [frame(GOAWAY, 0, 1, Buffer.alloc(8)), ...ok200(s)]);
raw("goaway", "connection closed after the headers", (s) => [headers(s, S200)], { closeAfter: true });
raw("goaway", "connection closed after the response", (s) => ok200(s), { closeAfter: true });
raw("goaway", "connection closed before any response", () => [], { closeAfter: true });
// ---- floods
raw("flood", "100000 PINGs", (s) => [...Array.from({ length: 100000 }, () => frame(PING, 0, 0, Buffer.alloc(8))), ...ok200(s)]);
raw("flood", "100000 SETTINGS", (s) => [...Array.from({ length: 100000 }, () => settings([])), ...ok200(s)]);
raw("flood", "100000 WINDOW_UPDATEs", (s) => [...Array.from({ length: 100000 }, () => wu(0, 1)), ...ok200(s)]);
raw("flood", "100000 unknown frames", (s) => [...Array.from({ length: 100000 }, () => frame(0xee, 0, 0, Buffer.alloc(4))), ...ok200(s)]);
raw("flood", "100000 empty DATA frames", (s) => [headers(s, S200), ...Array.from({ length: 100000 }, () => data(s, 0)), data(s, 3, END_STREAM)]);
raw("flood", "100000 PRIORITY frames", (s) => [...Array.from({ length: 100000 }, () => frame(PRIORITY, 0, 3, Buffer.alloc(5))), ...ok200(s)]);
raw("flood", "100000 RST_STREAMs on idle streams", (s) => [...Array.from({ length: 100000 }, (_, i) => rst(2 * i + 3)), ...ok200(s)]);
raw("flood", "a response of 64 MiB", (s) => [headers(s, S200), ...Array.from({ length: 4096 }, () => data(s, 16384))], { ignoreWindow: true });
raw("flood", "a response of 8 MiB with a content-length, all at once", (s) => [headers(s, Buffer.concat([S200, literal("content-length", "8388608")])), ...Array.from({ length: 512 }, () => data(s, 16384)), data(s, 0, END_STREAM)], { ignoreWindow: true });
raw("flood", "100000 1xx responses", (s) => [...Array.from({ length: 100000 }, () => headers(s, status("103"))), ...ok200(s)]);
// ---- node's own server, with options and behaviors a browser would meet
nodeServer("node", "a plain response", {}, (req, res) => { res.end("hello"); });
nodeServer("node", "a 5 MiB response", {}, (req, res) => { res.end(Buffer.alloc(5 * 1048576, 0x61)); });
nodeServer("node", "extreme settings (window 2^31 - 1, frame 2^24 - 1, table 0)", { settings: { initialWindowSize: 2 ** 31 - 1, maxFrameSize: 2 ** 24 - 1, headerTableSize: 0, maxConcurrentStreams: 1 } }, (req, res) => { res.end("hello"); });
nodeServer("node", "a response with trailers", {}, (req, res) => { res.addTrailers({ "x-t": "1" }); res.end("hello"); });
nodeServer("node", "103 early hints, then 200", {}, (req, res) => { res.writeEarlyHints({ link: "</a>; rel=preload" }); res.end("hello"); });
nodeServer("node", "a push attempt", {}, (req, res) => { try { res.createPushResponse({ ":path": "/pushed" }, (e, pr) => { if (!e) pr.end("p"); res.end("hello"); }); } catch (e) { res.end("hello"); } });
nodeServer("node", "GOAWAY after the response headers", {}, (req, res) => { res.write("he"); req.stream.session.goaway(0, 1); setTimeout(() => res.end("llo"), 50); });
nodeServer("node", "session closed in the handler", {}, (req, res) => { res.end("hello"); req.stream.session.close(); });
nodeServer("node", "stream reset in the handler", {}, (req, res) => { req.stream.close(http2.constants.NGHTTP2_CANCEL); });
nodeServer("node", "a response that is cut (destroyed socket)", {}, (req, res) => { res.write("he"); setTimeout(() => req.stream.session.socket.destroy(), 50); });
nodeServer("node", "a slow response (2 s) in pieces", {}, (req, res) => { res.write("a"); setTimeout(() => res.write("b"), 1000); setTimeout(() => res.end("c"), 2000); });
nodeServer("node", "padding in every frame", { paddingStrategy: http2.constants.PADDING_STRATEGY_MAX }, (req, res) => { res.end("hello"); });
nodeServer("node", "headers with 200 fields", {}, (req, res) => { const h = {}; for (let i = 0; i < 200; i++) h["x-" + i] = "v"; res.writeHead(200, h); res.end("hello"); });
nodeServer("node", "a header of 60 KiB", { maxHeaderListSize: 4 * 1048576 }, (req, res) => { res.writeHead(200, { "x-big": "a".repeat(60000) }); res.end("hello"); });

// ---- the harness
function servePort(scenario) {
  return new Promise((resolve) => {
    if (scenario.node) {
      const server = http2.createServer({ ...scenario.node.options });
      server.on("request", scenario.node.handler); server.on("sessionError", () => {}); server.on("error", () => {}); server.on("session", (s) => s.on("error", () => {}));
      server.listen(0, "127.0.0.1", () => resolve({ port: server.address().port, close: () => { try { server.close(); } catch (e) {} } }));
      return;
    }
    const sockets = new Set();
    const server = net.createServer((socket) => {
      sockets.add(socket); socket.on("error", () => {}); socket.on("close", () => sockets.delete(socket));
      let buffer = Buffer.alloc(0), prefaced = false, responded = false;
      if (!scenario.noSettings) socket.write(settings(scenario.settings ?? []));
      for (const f of scenario.first ?? []) socket.write(f);
      socket.on("data", (d) => {
        buffer = Buffer.concat([buffer, d]);
        if (!prefaced) { if (buffer.length < PREFACE_LENGTH) return; buffer = buffer.subarray(PREFACE_LENGTH); prefaced = true; }
        while (buffer.length >= 9) {
          const len = buffer.readUIntBE(0, 3), type = buffer[3], flags = buffer[4], sid = buffer.readUInt32BE(5) & 0x7fffffff;
          if (buffer.length < 9 + len) break;
          buffer = buffer.subarray(9 + len);
          if (type === SETTINGS && !(flags & ACK)) socket.write(settings([], ACK));
          if (type === HEADERS && !responded) {
            responded = true;
            const out = Buffer.concat(scenario.respond(sid));
            socket.write(out, () => { if (scenario.closeAfter) setTimeout(() => socket.end(), 50); });
          }
        }
      });
    });
    server.listen(0, "127.0.0.1", () => resolve({ port: server.address().port, close: () => { for (const s of sockets) s.destroy(); try { server.close(); } catch (e) {} } }));
  });
}
function nodeClient(port) {
  return new Promise((resolve) => {
    let done = false; const finish = (r) => { if (!done) { done = true; clearTimeout(timer); try { session.destroy(); } catch (e) {} resolve(r); } };
    const session = http2.connect(`http://127.0.0.1:${port}`);
    const timer = setTimeout(() => finish("hung"), 12000);
    session.on("error", (e) => finish("error " + (e.code || e.message)));
    session.on("close", () => finish("error closed"));
    const req = session.request({ ":path": "/" });
    let code = 0, bytes = 0;
    req.on("response", (h) => { code = h[":status"]; });
    req.on("data", (d) => { bytes += d.length; });
    req.on("end", () => finish(`ok ${code} ${bytes}`));
    req.on("error", (e) => finish("error " + (e.code || e.message)));
    req.on("close", () => { if (!done) finish(code ? `error closed after ${code}` : "error closed"); });
    req.end();
  });
}
function ourClient(command, args, port) {
  return new Promise((resolve) => {
    const child = spawn(command, [...args, String(port)], { stdio: ["ignore", "pipe", "inherit"] }); let text = "";
    const timer = setTimeout(() => { child.kill(); resolve("hung"); }, 20000);
    child.stdout.on("data", (d) => { text += d; });
    child.on("exit", () => { clearTimeout(timer); const m = /RESULT (ok|error)(.*)/.exec(text); resolve(m ? (m[1] === "ok" ? "ok" + m[2].replace(/ h2$/, "") : "error " + m[2].trim()) : "error no result"); });
  });
}
const klass = (r) => (r.startsWith("ok") ? "ok" : r === "hung" ? "hung" : "error");
// What the protocol leaves to the endpoint (listed with the reason, counted as policy and not as a finding), and the scenarios whose response never ends: node's client waits for ever,
// ours gives up after its timeout or its response limit, which is the same refusal.
const policyFor = (s) => {
  if (s.name === "an extra SETTINGS ACK") return "RFC 9113 6.5.3 does not make an unsolicited SETTINGS ACK an error; ours ignores it";
  if (s.name === "HEAD-like 204 with content-length") return "a server must not send a content-length on a 204 (RFC 9110 8.6); a client may ignore it, ours does (nothing follows)";
  if (s.name === "GOAWAY with an error code then a response") return "streams up to the last stream id may still finish after a GOAWAY (RFC 9113 6.8); ours lets them";
  if (s.name === "two GOAWAYs, the second with a higher last stream") return "a sender must not raise the last stream id; the RFC leaves what a receiver does about it open, ours goes on";
  if (s.name === "headers with 200 fields") return "node's client caps a response at 128 header fields (maxHeaderListPairs); ours at its own limits";
  return "";
};
const endless = (s) => ["DATA past the connection window, no END_STREAM", "DATA past the connection window across streams", "a response of 64 MiB"].includes(s.name);
const rows = []; let findings = 0, stricter = 0, same = 0, differs = 0, hung = 0, policies = 0;
for (const s of scenarios) {
  const results = {};
  for (const who of ["node", "ours"]) {
    const server = await servePort(s);
    results[who] = who === "node" ? await nodeClient(server.port) : await ourClient(process.argv[2], process.argv.slice(3), server.port);
    server.close();
    await new Promise((r) => setTimeout(r, 50));
  }
  if (endless(s) && results.node === "hung") results.node = "error (never ends; the client waits)";
  const o = klass(results.ours), n = klass(results.node);
  let verdict = "same";
  if (o === "hung" || n === "hung") { verdict = "HUNG"; hung++; }
  else if (o === "ok" && n === "error" && policyFor(s)) { verdict = "policy"; policies++; }
  else if (o === "ok" && n === "error") { verdict = "FINDING"; findings++; }
  else if (o === "error" && n === "ok") { verdict = "stricter"; stricter++; }
  else if (o === "ok" && n === "ok" && results.ours !== results.node) { verdict = "differs"; differs++; }
  else same++;
  rows.push(`${verdict.padEnd(8)} [${s.group}] ${s.name}: ours ${results.ours} | node ${results.node}${verdict === "policy" ? "  (" + policyFor(s) + ")" : ""}`);
}
for (const r of rows) console.log(r);
console.log(`http2-client-node: ${scenarios.length} scenarios: ${same} same, ${stricter} stricter, ${policies} policy, ${differs} differ, ${findings} FINDING, ${hung} HUNG`);
process.exit(findings + differs + hung > 0 ? 1 : 0);

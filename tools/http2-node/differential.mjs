// HTTP/2 (abla/http/h2/server) against node:http2 on the same raw frames (h2c with prior knowledge, over TCP on loopback).
//
//   differential.mjs OUR_SERVER_COMMAND...    the command starts an h2c server that prints "listening PORT" (tools/h2spec/server.ab: `server 0 h2only`)
//
// Node's own server (http2.createServer) runs as a child process too. Every case sends the client preface, an empty SETTINGS and then its frames, and reads what comes back
// for a short while; what each server did is summed up as a line of events: H<id> (a response's HEADERS), D<id> (its DATA), R<id>:<code> (RST_STREAM), G:<code> (GOAWAY),
// X (the connection ended). A case is a refusal when the events hold an R or G with a code, or an X. After each case a valid request checks the server still answers.
// The lines on standard output: "FINDING" (node refused and ours did not: no R, G or X from ours), "STRICTER" (ours refused, node did not), "SAME" counts and, for
// floods, the resident memory of each server before and after. The exit status is 1 when there is a FINDING or a server died.
import net from "node:net";
import http2 from "node:http2";
import fs from "node:fs";
import { spawn } from "node:child_process";

const PREFACE = Buffer.from("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
const END_STREAM = 1, END_HEADERS = 4, PADDED = 8, PRIORITY_FLAG = 0x20, ACK = 1;
const DATA = 0, HEADERS = 1, PRIORITY = 2, RST_STREAM = 3, SETTINGS = 4, PUSH_PROMISE = 5, PING = 6, GOAWAY = 7, WINDOW_UPDATE = 8, CONTINUATION = 9;
const u32 = (n) => { const b = Buffer.alloc(4); b.writeUInt32BE(n >>> 0); return b; };
const u16 = (n) => { const b = Buffer.alloc(2); b.writeUInt16BE(n); return b; };
function frame(type, flags, stream, payload = Buffer.alloc(0), options = {}) {
  const head = Buffer.alloc(9); head.writeUIntBE(options.length ?? payload.length, 0, 3); head[3] = type; head[4] = flags; head.writeUInt32BE((stream | (options.reserved ? 0x80000000 : 0)) >>> 0, 5);
  return Buffer.concat([head, payload]);
}
const settings = (pairs, flags = 0, stream = 0) => frame(SETTINGS, flags, stream, Buffer.concat(pairs.map(([id, v]) => Buffer.concat([u16(id), u32(v)]))));
const GET = Buffer.concat([Buffer.from([0x82, 0x86, 0x84, 0x41, 9]), Buffer.from("localhost")]);   // :method GET, :scheme http, :path /, :authority localhost
const get = (stream, flags = END_STREAM | END_HEADERS) => frame(HEADERS, flags, stream, GET);
const rst = (stream, code = 8) => frame(RST_STREAM, 0, stream, u32(code));
const windowUpdate = (stream, n) => frame(WINDOW_UPDATE, 0, stream, u32(n));
const ping = (data = Buffer.alloc(8), flags = 0) => frame(PING, flags, 0, data);
const goaway = (last, code = 0) => frame(GOAWAY, 0, 0, Buffer.concat([u32(last), u32(code)]));
const prio = (stream, dep, weight = 16, exclusive = false) => frame(PRIORITY, 0, stream, Buffer.concat([u32((dep | (exclusive ? 0x80000000 : 0)) >>> 0), Buffer.from([weight])]));
const prefixInt = (prefixBits, first, value) => { // an HPACK integer
  const max = (1 << prefixBits) - 1; if (value < max) return Buffer.from([first | value]);
  const out = [first | max]; let v = BigInt(value) - BigInt(max); while (v >= 128n) { out.push(Number(v & 127n) | 128); v >>= 7n; } out.push(Number(v)); return Buffer.from(out);
};
const literal = (name, value) => Buffer.concat([Buffer.from([0x00]), prefixInt(7, 0, name.length), Buffer.from(name), prefixInt(7, 0, value.length), Buffer.from(value)]);   // without indexing, new name
const block = (...parts) => Buffer.concat([Buffer.from([0x82, 0x86, 0x84, 0x41, 9]), Buffer.from("localhost"), ...parts]);
const hdr = (stream, blockBytes, flags = END_STREAM | END_HEADERS) => frame(HEADERS, flags, stream, blockBytes);
const blk = (b) => hdr(1, b);

const cases = [];
// A case is its frames, or a function of what the server under test announced in its SETTINGS (window, maxFrame, ...) that returns them.
const c = (group, name, ...frames) => cases.push(typeof frames[0] === "function" ? { group, name, make: frames[0] } : { group, name, frames: frames.flat() });
const infoOf = { };
const probe = () => [get(1)];
// ---- connection preface and SETTINGS
c("settings", "valid request", get(1));
c("settings", "ENABLE_PUSH = 2", settings([[2, 2]]), get(1));
c("settings", "ENABLE_PUSH = 1", settings([[2, 1]]), get(1));
c("settings", "INITIAL_WINDOW_SIZE = 2^31", settings([[4, 0x80000000]]), get(1));
c("settings", "INITIAL_WINDOW_SIZE = 2^31 - 1", settings([[4, 0x7fffffff]]), get(1));
c("settings", "MAX_FRAME_SIZE = 16383", settings([[5, 16383]]), get(1));
c("settings", "MAX_FRAME_SIZE = 16384", settings([[5, 16384]]), get(1));
c("settings", "MAX_FRAME_SIZE = 2^24 - 1", settings([[5, 16777215]]), get(1));
c("settings", "MAX_FRAME_SIZE = 2^24", settings([[5, 16777216]]), get(1));
c("settings", "unknown setting id 0x7f", settings([[0x7f, 5]]), get(1));
c("settings", "setting id 0", settings([[0, 5]]), get(1));
c("settings", "HEADER_TABLE_SIZE = 0", settings([[1, 0]]), get(1));
c("settings", "HEADER_TABLE_SIZE = 2^32 - 1", settings([[1, 0xffffffff]]), get(1));
c("settings", "MAX_CONCURRENT_STREAMS = 0", settings([[3, 0]]), get(1));
c("settings", "MAX_HEADER_LIST_SIZE = 0", settings([[6, 0]]), get(1));
c("settings", "SETTINGS length 5", frame(SETTINGS, 0, 0, Buffer.alloc(5)), get(1));
c("settings", "SETTINGS length 7", frame(SETTINGS, 0, 0, Buffer.alloc(7)), get(1));
c("settings", "SETTINGS on stream 1", settings([], 0, 1), get(1));
c("settings", "SETTINGS ACK with a payload", frame(SETTINGS, ACK, 0, Buffer.alloc(6)), get(1));
c("settings", "SETTINGS ACK with no request pending", frame(SETTINGS, ACK, 0), get(1));
c("settings", "repeated setting in one frame", settings([[3, 1], [3, 5], [4, 1000]]), get(1));
c("settings", "100 SETTINGS frames", Array.from({ length: 100 }, () => settings([[3, 100]])), get(1));
// ---- frame sizes and unknown frames
c("frames", "unknown frame type 0xee", frame(0xee, 0, 0, Buffer.from("xx")), get(1));
c("frames", "unknown frame type on a stream", frame(0xee, 0, 1, Buffer.from("xx")), get(1));
c("frames", "frame bigger than 16384", frame(DATA, 0, 1, Buffer.alloc(16385)));
c("frames", "frame length 2^24 - 1 announced, nothing sent", frame(0xee, 0, 0, Buffer.alloc(0), { length: 0xffffff }));
c("frames", "reserved bit set on the stream id", frame(PING, 0, 0, Buffer.alloc(8), { reserved: true }), get(1));
c("frames", "reserved bit on a request stream", frame(HEADERS, END_STREAM | END_HEADERS, 1, GET, { reserved: true }));
c("frames", "PING length 7", frame(PING, 0, 0, Buffer.alloc(7)), get(1));
c("frames", "PING length 9", frame(PING, 0, 0, Buffer.alloc(9)), get(1));
c("frames", "PING on stream 1", frame(PING, 0, 1, Buffer.alloc(8)), get(1));
c("frames", "PING ACK unsolicited", ping(Buffer.alloc(8), ACK), get(1));
c("frames", "PUSH_PROMISE from the client", frame(PUSH_PROMISE, END_HEADERS, 1, Buffer.concat([u32(2), GET])), get(1));
c("frames", "RST_STREAM length 3", frame(RST_STREAM, 0, 1, Buffer.alloc(3)), get(1));
c("frames", "RST_STREAM on stream 0", rst(0), get(1));
c("frames", "RST_STREAM on an idle stream", rst(3), get(1));
c("frames", "WINDOW_UPDATE length 3", frame(WINDOW_UPDATE, 0, 0, Buffer.alloc(3)), get(1));
c("frames", "WINDOW_UPDATE of 0 on the connection", windowUpdate(0, 0), get(1));
c("frames", "WINDOW_UPDATE of 0 on a stream", get(1, END_HEADERS), windowUpdate(1, 0));
c("frames", "WINDOW_UPDATE past 2^31 - 1 on the connection", windowUpdate(0, 0x7fffffff), get(1));
c("frames", "WINDOW_UPDATE past 2^31 - 1 on a stream", get(1, END_HEADERS), windowUpdate(1, 0x7fffffff));
c("frames", "WINDOW_UPDATE on an idle stream", windowUpdate(5, 100), get(1));
// ---- streams: ids, state, padding, priority
c("streams", "stream id 2 (even) from the client", get(2));
c("streams", "stream ids going down", get(3), get(1));
c("streams", "stream id reused after the response", get(1), get(1));
c("streams", "HEADERS on a closed stream", get(1), hdr(1, GET, END_HEADERS));
c("streams", "DATA on a closed stream", get(1), frame(DATA, 0, 1, Buffer.from("x")));
c("streams", "DATA on stream 0", frame(DATA, 0, 0, Buffer.from("x")), get(1));
c("streams", "DATA on an idle stream", frame(DATA, 0, 3, Buffer.from("x")), get(1));
c("streams", "HEADERS on stream 0", frame(HEADERS, END_HEADERS | END_STREAM, 0, GET), get(1));
c("streams", "stream id 2^31 - 1", get(0x7fffffff));
c("streams", "gap in the ids (1 then 101)", get(1), get(101));
c("streams", "HEADERS twice on one stream (trailers without END_STREAM)", get(1, END_HEADERS), hdr(1, Buffer.from([]), END_HEADERS));
c("streams", "trailers with END_STREAM", get(1, END_HEADERS), hdr(1, Buffer.alloc(0), END_HEADERS | END_STREAM));
c("streams", "padded HEADERS", frame(HEADERS, PADDED | END_HEADERS | END_STREAM, 1, Buffer.concat([Buffer.from([3]), GET, Buffer.alloc(3)])));
c("streams", "padded HEADERS, pad length = payload", frame(HEADERS, PADDED | END_HEADERS | END_STREAM, 1, Buffer.concat([Buffer.from([GET.length + 1]), GET])), get(3));
c("streams", "padded HEADERS, pad length > payload", frame(HEADERS, PADDED | END_HEADERS | END_STREAM, 1, Buffer.concat([Buffer.from([200]), GET])), get(3));
c("streams", "padded DATA on a request", get(1, END_HEADERS), frame(DATA, PADDED | END_STREAM, 1, Buffer.concat([Buffer.from([2]), Buffer.from("hi"), Buffer.alloc(2)])));
c("streams", "padded DATA, pad length > payload", get(1, END_HEADERS), frame(DATA, PADDED | END_STREAM, 1, Buffer.concat([Buffer.from([9]), Buffer.from("hi")])));
c("streams", "HEADERS with PRIORITY", frame(HEADERS, PRIORITY_FLAG | END_HEADERS | END_STREAM, 1, Buffer.concat([u32(0), Buffer.from([10]), GET])));
c("streams", "HEADERS depending on itself", frame(HEADERS, PRIORITY_FLAG | END_HEADERS | END_STREAM, 1, Buffer.concat([u32(1), Buffer.from([10]), GET])), get(3));
c("streams", "HEADERS with PRIORITY too short", frame(HEADERS, PRIORITY_FLAG | END_HEADERS | END_STREAM, 1, Buffer.alloc(3)), get(3));
c("priority", "PRIORITY on stream 0", prio(0, 1), get(1));
c("priority", "PRIORITY length 4", frame(PRIORITY, 0, 1, Buffer.alloc(4)), get(3));
c("priority", "PRIORITY length 6", frame(PRIORITY, 0, 1, Buffer.alloc(6)), get(3));
c("priority", "PRIORITY depending on itself", prio(1, 1), get(3));
c("priority", "PRIORITY on an idle stream", prio(7, 0), get(1));
c("priority", "PRIORITY on a closed stream", get(1), prio(1, 0), get(3));
c("priority", "PRIORITY with the exclusive bit", prio(1, 0, 255, true), get(3));
c("priority", "1000 PRIORITY frames on different idle streams", Array.from({ length: 1000 }, (_, i) => prio(2 * i + 3, 0)), get(1));
c("priority", "10000 PRIORITY frames on one stream", Array.from({ length: 10000 }, () => prio(3, 0)), get(1));
// ---- GOAWAY
c("goaway", "GOAWAY then a request", goaway(0), get(1));
c("goaway", "GOAWAY (last stream 1) then a request on stream 1", goaway(1), get(1));
c("goaway", "GOAWAY with a huge last stream id", goaway(0x7fffffff), get(1));
c("goaway", "GOAWAY with an error then a request", goaway(0, 2), get(1));
c("goaway", "GOAWAY with debug data", frame(GOAWAY, 0, 0, Buffer.concat([u32(0), u32(0), Buffer.from("bye")])), get(1));
c("goaway", "GOAWAY length 7", frame(GOAWAY, 0, 0, Buffer.alloc(7)), get(1));
c("goaway", "GOAWAY on stream 1", frame(GOAWAY, 0, 1, Buffer.alloc(8)), get(3));
c("goaway", "GOAWAY with the reserved bit in the last stream", frame(GOAWAY, 0, 0, Buffer.concat([u32(0x80000001), u32(0)])), get(1));
c("goaway", "two GOAWAYs", goaway(0), goaway(0));
// ---- flow control (the server's windows start at 65535)
const body = (n) => Buffer.alloc(n, 0x61);
const chunks = (total, max) => { const out = []; for (let left = total; left > 0; left -= max) out.push(Math.min(left, max)); return out; };
const dataFrames = (stream, total, max, last = false) => chunks(total, max).map((n, k, a) => frame(DATA, last && k === a.length - 1 ? END_STREAM : 0, stream, body(n)));
c("flow", "DATA of exactly the stream window", (i) => [get(1, END_HEADERS), dataFrames(1, i.window, i.maxFrame, true)]);
c("flow", "DATA of the stream window + 1", (i) => [get(1, END_HEADERS), dataFrames(1, i.window + 1, i.maxFrame)]);
c("flow", "DATA of the stream window + 10000", (i) => [get(1, END_HEADERS), dataFrames(1, i.window + 10000, i.maxFrame)]);
const spread = (i, total) => { const per = Math.min(i.window, 49152), streams = Math.ceil(total / per), out = [];
  for (let s = 0; s < streams; s++) out.push(get(2 * s + 1, END_HEADERS));
  for (let s = 0; s < streams; s++) out.push(dataFrames(2 * s + 1, Math.min(per, total - s * per), i.maxFrame, true)); return out; };
c("flow", "DATA of exactly the connection window (65535) over several streams", (i) => spread(i, 65535));
c("flow", "DATA of the connection window + 1 over several streams", (i) => spread(i, 65536));
c("flow", "DATA of the connection window + 100000 over several streams", (i) => spread(i, 165535));
c("flow", "DATA past a smaller initial window", settings([[4, 100]]), get(1, END_HEADERS), frame(DATA, 0, 1, body(200)));
c("flow", "DATA after the initial window went to 0", settings([[4, 0]]), get(1, END_HEADERS), frame(DATA, 0, 1, body(1)));
c("flow", "initial window lowered below used (negative window), then data", get(1, END_HEADERS), frame(DATA, 0, 1, body(1000)), settings([[4, 10]]), frame(DATA, 0, 1, body(1)));
c("flow", "window raised past 2^31 - 1 by a SETTINGS after a WINDOW_UPDATE", get(1, END_HEADERS), windowUpdate(1, 0x7fffff00), settings([[4, 0x7fffffff]]));
c("flow", "empty DATA frames, 1000", get(1, END_HEADERS), Array.from({ length: 1000 }, () => frame(DATA, 0, 1)));
c("flow", "empty DATA frames, 100000", get(1, END_HEADERS), Array.from({ length: 100000 }, () => frame(DATA, 0, 1)));
// ---- CONTINUATION
c("continuation", "HEADERS, CONTINUATION", hdr(1, GET.subarray(0, 4), 0), frame(CONTINUATION, END_HEADERS, 1, GET.subarray(4)));
c("continuation", "CONTINUATION on stream 0", hdr(1, GET.subarray(0, 4), 0), frame(CONTINUATION, END_HEADERS, 0, GET.subarray(4)));
c("continuation", "CONTINUATION on another stream", hdr(1, GET.subarray(0, 4), 0), frame(CONTINUATION, END_HEADERS, 3, GET.subarray(4)));
c("continuation", "another frame between HEADERS and CONTINUATION", hdr(1, GET.subarray(0, 4), 0), ping(), frame(CONTINUATION, END_HEADERS, 1, GET.subarray(4)));
c("continuation", "CONTINUATION with no HEADERS", frame(CONTINUATION, END_HEADERS, 1, GET), get(1));
c("continuation", "CONTINUATION after END_HEADERS", get(1, END_HEADERS), frame(CONTINUATION, END_HEADERS, 1, Buffer.alloc(0)));
c("continuation", "empty CONTINUATIONs, 1000", hdr(1, GET.subarray(0, 4), 0), Array.from({ length: 1000 }, () => frame(CONTINUATION, 0, 1)), frame(CONTINUATION, END_HEADERS, 1, GET.subarray(4)));
c("continuation", "empty CONTINUATIONs, 100000, never ending", hdr(1, GET.subarray(0, 4), 0), Array.from({ length: 100000 }, () => frame(CONTINUATION, 0, 1)));
c("continuation", "a header block of 1 MiB in CONTINUATIONs", hdr(1, GET.subarray(0, 4), 0), Array.from({ length: 64 }, () => frame(CONTINUATION, 0, 1, Buffer.alloc(16384, 0x82))), frame(CONTINUATION, END_HEADERS, 1, GET.subarray(4)));
c("continuation", "a header block of 16 MiB in CONTINUATIONs, never ending", hdr(1, GET.subarray(0, 4), 0), Array.from({ length: 1024 }, () => frame(CONTINUATION, 0, 1, Buffer.alloc(16384, 0x82))));
c("continuation", "a 64 KiB header value", hdr(1, block(literal("x-big", "a".repeat(65536))).subarray(0, 16000), 0), ...(() => { const b = block(literal("x-big", "a".repeat(65536))); const out = []; for (let o = 16000; o < b.length; o += 16000) out.push(frame(CONTINUATION, o + 16000 >= b.length ? END_HEADERS : 0, 1, b.subarray(o, o + 16000))); return out; })());
c("continuation", "300 headers", hdr(1, block(...Array.from({ length: 300 }, (_, i) => literal("x-" + i, "v"))), END_HEADERS | END_STREAM));
c("continuation", "5000 headers", ...(() => { const b = block(...Array.from({ length: 5000 }, (_, i) => literal("x-" + i, "value"))); const out = [hdr(1, b.subarray(0, 16000), 0)]; for (let o = 16000; o < b.length; o += 16000) out.push(frame(CONTINUATION, o + 16000 >= b.length ? END_HEADERS : 0, 1, b.subarray(o, o + 16000))); return out; })());
// A header block cut into HEADERS and CONTINUATION frames at every kind of place: between fields, inside a field's name index, inside a string length, inside a string, in the one-byte-per-frame extreme.
for (const cut of [1, 2, 3, 4, 5, 6, 10, GET.length - 1]) c("continuation", `request split in HEADERS + CONTINUATION after byte ${cut}`, hdr(1, GET.subarray(0, cut), 0), frame(CONTINUATION, END_HEADERS, 1, GET.subarray(cut)), get(3));
c("continuation", "request in one-byte fragments", hdr(1, GET.subarray(0, 1), 0), [...GET.subarray(1)].map((b, k, a) => frame(CONTINUATION, k === a.length - 1 ? END_HEADERS : 0, 1, Buffer.from([b]))), get(3));
c("continuation", "an empty HEADERS fragment and the block in CONTINUATION", hdr(1, Buffer.alloc(0), 0), frame(CONTINUATION, END_HEADERS, 1, GET), get(3));
c("continuation", "a request with a literal split in the middle of the value", hdr(1, block(literal("x-a", "abcdefgh")).subarray(0, 20), 0), frame(CONTINUATION, END_HEADERS, 1, block(literal("x-a", "abcdefgh")).subarray(20)), get(3));
// content-length and other smuggling shapes
c("smuggling", "content-length twice, equal", blk(Buffer.concat([GET, literal("content-length", "0"), literal("content-length", "0")])), get(3));
c("smuggling", "content-length twice, different", blk(Buffer.concat([GET, literal("content-length", "0"), literal("content-length", "5")])), get(3));
c("smuggling", "content-length: 0, 0", blk(Buffer.concat([GET, literal("content-length", "0, 0")])), get(3));
c("smuggling", "content-length: +0", blk(Buffer.concat([GET, literal("content-length", "+0")])), get(3));
c("smuggling", "content-length: 00", blk(Buffer.concat([GET, literal("content-length", "00")])), get(3));
c("smuggling", "content-length: 0x0", blk(Buffer.concat([GET, literal("content-length", "0x0")])), get(3));
c("smuggling", "content-length: ' 0'", blk(Buffer.concat([GET, literal("content-length", " 0")])), get(3));
c("smuggling", "content-length: 18446744073709551616", blk(Buffer.concat([GET, literal("content-length", "18446744073709551616")])), get(3));
c("smuggling", "content-length: 5 with 5 bytes of body", hdr(1, Buffer.concat([GET, literal("content-length", "5")]), END_HEADERS), frame(DATA, END_STREAM, 1, Buffer.from("hello")));
c("smuggling", "content-length: 5 with 6 bytes of body", hdr(1, Buffer.concat([GET, literal("content-length", "5")]), END_HEADERS), frame(DATA, END_STREAM, 1, Buffer.from("hello!")), get(3));
c("smuggling", "content-length: 5 with 4 bytes of body", hdr(1, Buffer.concat([GET, literal("content-length", "5")]), END_HEADERS), frame(DATA, END_STREAM, 1, Buffer.from("hell")), get(3));
c("smuggling", "transfer-encoding: chunked", blk(Buffer.concat([GET, literal("transfer-encoding", "chunked")])), get(3));
c("smuggling", "transfer-encoding: identity", blk(Buffer.concat([GET, literal("transfer-encoding", "identity")])), get(3));
c("smuggling", "upgrade: h2c", blk(Buffer.concat([GET, literal("upgrade", "h2c")])), get(3));
c("smuggling", "keep-alive header", blk(Buffer.concat([GET, literal("keep-alive", "5")])), get(3));
c("smuggling", "proxy-connection header", blk(Buffer.concat([GET, literal("proxy-connection", "keep-alive")])), get(3));
c("smuggling", "host and :authority that differ", blk(Buffer.concat([GET, literal("host", "evil.example")])));
c("smuggling", ":authority with userinfo", hdr(1, Buffer.from([0x82, 0x86, 0x84, 0x41, 11, ...Buffer.from("user@a.test")]), END_STREAM | END_HEADERS), get(3));
c("smuggling", ":path without a leading slash", hdr(1, Buffer.from([0x82, 0x86, 0x44, 3, ...Buffer.from("abc"), 0x41, 9, ...Buffer.from("localhost")]), END_STREAM | END_HEADERS), get(3));
c("smuggling", ":path with a space", hdr(1, Buffer.from([0x82, 0x86, 0x44, 4, ...Buffer.from("/a b"), 0x41, 9, ...Buffer.from("localhost")]), END_STREAM | END_HEADERS), get(3));
for (const n of [40, 200, 1000, 5000]) c("continuation", `a header block in ${n} one-byte CONTINUATION frames`, (() => { const b = block(literal("x-a", "v".repeat(n))); const rest = [...b.subarray(1, Math.min(b.length, n + 20))]; const tail = b.subarray(Math.min(b.length, n + 20));
  return [hdr(1, b.subarray(0, 1), 0), rest.map((byte) => frame(CONTINUATION, 0, 1, Buffer.from([byte]))), frame(CONTINUATION, END_HEADERS, 1, tail), get(3)]; })());
c("flood", "a request body of 1 MiB sent at once", (i) => [get(1, END_HEADERS), dataFrames(1, 1048576, i.maxFrame, true)]);
c("flood", "a request body of 64 MiB sent at once, never ending", (i) => [get(1, END_HEADERS), dataFrames(1, 67108864, i.maxFrame)]);
c("flood", "100 streams each with a 1 MiB body, never ending", (i) => [Array.from({ length: 100 }, (_, s) => get(2 * s + 1, END_HEADERS)), Array.from({ length: 100 }, (_, s) => dataFrames(2 * s + 1, 1048576, i.maxFrame))]);
// ---- rapid reset and other floods
const storm = (n) => Array.from({ length: n }, (_, i) => [get(2 * i + 1, END_HEADERS | END_STREAM), rst(2 * i + 1)]).flat();
c("flood", "rapid reset, 100 streams", storm(100), get(201));
c("flood", "rapid reset, 1000 streams", storm(1000), get(2001));
c("flood", "rapid reset, 20000 streams", storm(20000));
c("flood", "rapid reset without END_STREAM, 5000", Array.from({ length: 5000 }, (_, i) => [get(2 * i + 1, END_HEADERS), rst(2 * i + 1)]).flat());
c("flood", "5000 streams opened, never finished", Array.from({ length: 5000 }, (_, i) => get(2 * i + 1, END_HEADERS)));
c("flood", "PING flood, 100000", Array.from({ length: 100000 }, () => ping()));
c("flood", "SETTINGS flood, 100000", Array.from({ length: 100000 }, () => settings([])));
c("flood", "WINDOW_UPDATE flood on the connection, 100000", Array.from({ length: 100000 }, () => windowUpdate(0, 1)));
c("flood", "unknown frame flood, 100000", Array.from({ length: 100000 }, () => frame(0xee, 0, 0, Buffer.alloc(4))));
c("flood", "invalid frames flood (RST_STREAM on idle streams), 20000", Array.from({ length: 20000 }, (_, i) => rst(2 * i + 101)));
c("flood", "requests flood (30000, each answered)", Array.from({ length: 30000 }, (_, i) => get(2 * i + 1)));
// ---- HPACK
const raw = (...bytes) => Buffer.from(bytes.flat());
c("hpack", "dynamic table size update to 0 at the start", blk(Buffer.concat([raw(0x20), GET])));
c("hpack", "dynamic table size update to 4096 (the limit)", blk(Buffer.concat([prefixInt(5, 0x20, 4096), GET])));
c("hpack", "dynamic table size update to 4097", blk(Buffer.concat([prefixInt(5, 0x20, 4097), GET])), get(3));
c("hpack", "dynamic table size update after a field", blk(Buffer.concat([GET, raw(0x20)])));
c("hpack", "two table size updates at the start", blk(Buffer.concat([raw(0x20), prefixInt(5, 0x20, 100), GET])));
c("hpack", "three table size updates at the start", blk(Buffer.concat([raw(0x20), raw(0x20), raw(0x20), GET])));
c("hpack", "table size update past 2^32", blk(Buffer.concat([prefixInt(5, 0x20, 2 ** 32 + 5), GET])), get(3));
c("hpack", "table size update then a smaller SETTINGS limit", settings([[1, 256]]), blk(Buffer.concat([prefixInt(5, 0x20, 300), GET])), get(3));
c("hpack", "index 0", blk(raw(0x80)), get(3));
c("hpack", "index past the tables", blk(raw(0xff, 0x80, 0x01)), get(3));
c("hpack", "index 62 (empty dynamic table)", blk(Buffer.concat([GET, raw(0xbe)])), get(3));
c("hpack", "indexed field with an integer of 2^32", blk(Buffer.concat([GET, prefixInt(7, 0x80, 2 ** 32)])), get(3));
c("hpack", "indexed field with an integer of 2^63", blk(Buffer.concat([GET, prefixInt(7, 0x80, 2n ** 63n)])), get(3));
c("hpack", "an integer that never ends (20 continuation bytes)", blk(Buffer.concat([GET, raw(0xff), Buffer.alloc(20, 0xff), raw(0x01)])), get(3));
c("hpack", "an integer with 5 padding bytes of zero (overlong)", blk(Buffer.concat([GET, raw(0xff, 0x80, 0x80, 0x80, 0x80, 0x00)])), get(3));
c("hpack", "string length past the block", blk(Buffer.concat([GET, raw(0x00, 0x05), Buffer.from("x-a"), raw(0x7f, 0x7f)])), get(3));
c("hpack", "string length 2^32", blk(Buffer.concat([GET, raw(0x00), prefixInt(7, 0, 2 ** 32), Buffer.from("abc")])), get(3));
c("hpack", "block cut in the middle of a field", blk(Buffer.concat([GET, raw(0x41)])), get(3));
c("hpack", "block cut in the middle of an integer", blk(Buffer.concat([GET, raw(0x7f, 0x80)])), get(3));
c("hpack", "literal never indexed", blk(Buffer.concat([GET, raw(0x10, 0x01), Buffer.from("a"), raw(0x01), Buffer.from("b")])));
c("hpack", "literal with incremental indexing, then used", hdr(1, Buffer.concat([GET, raw(0x40, 0x01), Buffer.from("a"), raw(0x01), Buffer.from("b")])), hdr(3, Buffer.concat([GET, raw(0xbe)])));
c("hpack", "indexing a field bigger than the table", blk(Buffer.concat([GET, raw(0x40, 0x01), Buffer.from("a"), prefixInt(7, 0, 5000), Buffer.alloc(5000, 0x62)])).subarray(0, 9 + 6000), get(3));
// Huffman: "a" is 00011 (5 bits); the padding must be the most significant bits of the EOS code (all 1s) and under 8 bits
const huff = (...bytes) => Buffer.concat([Buffer.from([0x80 | bytes.length]), Buffer.from(bytes)]);
const withHuffValue = (valueBytes) => Buffer.concat([GET, raw(0x00, 0x01), Buffer.from("a"), huff(...valueBytes)]);
c("hpack", "Huffman string, valid padding", blk(withHuffValue([0x1f])));                      // 00011 111
c("hpack", "Huffman string, padding of zeros", blk(withHuffValue([0x18])), get(3));          // 00011 000
c("hpack", "Huffman string, padding of 8 one bits", blk(withHuffValue([0x1f, 0xff])), get(3));
c("hpack", "Huffman string, EOS in the middle", blk(withHuffValue([0xff, 0xff, 0xff, 0xff])), get(3));
c("hpack", "Huffman string, padding of 7 one bits after a 1-bit remainder", blk(withHuffValue([0xff, 0x7f, 0xff].slice(0, 1))), get(3));
c("hpack", "Huffman string, empty", blk(Buffer.concat([GET, raw(0x00, 0x01), Buffer.from("a"), raw(0x80)])));
c("hpack", "Huffman name, valid", blk(Buffer.concat([GET, raw(0x00), Buffer.from([0x81, 0x1f]), raw(0x01), Buffer.from("v")])));
c("hpack", "pseudo-header after a regular header", blk(Buffer.concat([GET.subarray(0, 3), literal("x-a", "1"), literal(":authority", "h")])), get(3));
c("hpack", "uppercase header name", blk(Buffer.concat([GET, literal("X-Up", "1")])), get(3));
c("hpack", "connection-specific header", blk(Buffer.concat([GET, literal("connection", "close")])), get(3));
c("hpack", "te: trailers", blk(Buffer.concat([GET, literal("te", "trailers")])));
c("hpack", "te: gzip", blk(Buffer.concat([GET, literal("te", "gzip")])), get(3));
c("hpack", "missing :path", blk(Buffer.from([0x82, 0x86, 0x41, 9, ...Buffer.from("localhost")])), get(3));
c("hpack", "duplicate :method", blk(Buffer.from([0x82, 0x82, 0x86, 0x84, 0x41, 9, ...Buffer.from("localhost")])), get(3));
c("hpack", "unknown pseudo-header", blk(Buffer.concat([GET, literal(":foo", "1")])), get(3));
c("hpack", "empty :path", blk(Buffer.from([0x82, 0x86, 0x44, 0x00, 0x41, 9, ...Buffer.from("localhost")])), get(3));
c("hpack", "content-length wrong for the body", hdr(1, Buffer.concat([GET, literal("content-length", "5")]), END_HEADERS), frame(DATA, END_STREAM, 1, Buffer.from("abc")), get(3));
c("hpack", "content-length twice", blk(Buffer.concat([GET, literal("content-length", "0"), literal("content-length", "0")])), get(3));
c("hpack", "a space in a header name", blk(Buffer.concat([GET, literal("x a", "1")])), get(3));
c("hpack", "a NUL in a header value", blk(Buffer.concat([GET, literal("x-a", "a\0b")])), get(3));
c("hpack", "a line feed in a header value", blk(Buffer.concat([GET, literal("x-a", "a\nb")])), get(3));
c("hpack", "an empty header name", blk(Buffer.concat([GET, literal("", "1")])), get(3));
c("hpack", "CONNECT with :path", hdr(1, Buffer.from([0x02, 0x00, 0x84, 0x41, 9, ...Buffer.from("localhost")]), END_STREAM | END_HEADERS));
c("hpack", "the HPACK table state after a refused block (a second request)", blk(Buffer.concat([GET, raw(0x80)])), get(3));
// ---- the harness
async function listen(server, kind) { return new Promise((resolve, reject) => { server.listen(0, "127.0.0.1", () => resolve(server.address().port)); }); }
function startNode() {
  const script = "const http2 = require('node:http2'); const s = http2.createServer(); s.on('stream', (st) => { st.on('error', () => {}); try { st.respond({ ':status': 200 }); st.end('hello h2\\n'); } catch (e) {} }); s.on('session', (x) => x.on('error', () => {})); s.on('error', () => {}); s.listen(0, '127.0.0.1', () => console.log('listening', s.address().port));";
  return start(process.execPath, ["-e", script]);
}
function start(command, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, { stdio: ["ignore", "pipe", "inherit"] }); let text = "";
    const timer = setTimeout(() => reject(new Error("no listening line from " + command)), 20000);
    child.stdout.on("data", (d) => { text += d; const m = /listening (\d+)/.exec(text); if (m) { clearTimeout(timer); resolve({ child, port: Number(m[1]) }); } });
    child.on("exit", () => reject(new Error(command + " exited")));
  });
}
const rss = (pid) => { try { return Number(/VmRSS:\s+(\d+)/.exec(fs.readFileSync(`/proc/${pid}/status`, "utf8"))[1]); } catch (e) { return -1; } };
function parse(chunks) {
  const events = []; let data = Buffer.concat(chunks); let at = 0;
  while (data.length - at >= 9) {
    const length = data.readUIntBE(at, 3), type = data[at + 3], flags = data[at + 4], stream = data.readUInt32BE(at + 5) & 0x7fffffff;
    if (data.length - at - 9 < length) break;
    const payload = data.subarray(at + 9, at + 9 + length); at += 9 + length;
    if (type === HEADERS) events.push("H" + stream); else if (type === DATA) { if (events[events.length - 1] !== "D" + stream) events.push("D" + stream); }
    else if (type === RST_STREAM) events.push(`R${stream}:${payload.length >= 4 ? payload.readUInt32BE(0) : "?"}`);
    else if (type === GOAWAY) events.push(`G:${payload.length >= 8 ? payload.readUInt32BE(4) : "?"}`);
  }
  return events;
}
function talk(port, frames, settleMs = 500, maxMs = 6000) {
  return new Promise((resolve) => {
    const chunks = []; let ended = false, lastData = Date.now(); const started = Date.now();
    const socket = net.connect({ host: "127.0.0.1", port }, () => {
      const all = Buffer.concat([PREFACE, settings([]), ...frames]);
      socket.write(all);
    });
    socket.on("data", (d) => { chunks.push(d); lastData = Date.now(); });
    socket.on("error", () => { ended = true; });
    socket.on("close", () => { ended = true; });
    const tick = setInterval(() => {
      if (ended || Date.now() - lastData > settleMs && Date.now() - started > settleMs || Date.now() - started > maxMs) {
        clearInterval(tick); const events = parse(chunks); if (ended) events.push("X"); socket.destroy(); resolve(events);
      }
    }, 25);
  });
}
const refused = (events) => events.some((e) => e === "X" || (e.startsWith("G:") && e !== "G:0") || (e.startsWith("R") && !e.endsWith(":0") ));
const summary = (events) => { const out = []; let hs = 0; for (const e of events) { if (e[0] === "H") hs++; else if (e[0] !== "D") out.push(e); } return `${hs ? hs + "xH" : ""}${out.length ? " " + out.slice(0, 4).join(" ") : ""}${out.length > 4 ? " ..." : ""}`.trim() || "-"; };
// What a server announced in its SETTINGS: the frame it sends right after the preface.
function serverInfo(port) {
  return new Promise((resolve) => {
    const info = { window: 65535, maxFrame: 16384, maxStreams: -1, table: 4096 }; const chunks = [];
    const socket = net.connect({ host: "127.0.0.1", port }, () => socket.write(Buffer.concat([PREFACE, settings([])])));
    socket.on("data", (d) => { chunks.push(d); });
    const done = () => { socket.destroy(); const data = Buffer.concat(chunks);
      if (data.length >= 9 && data[3] === SETTINGS) { const n = data.readUIntBE(0, 3); for (let at = 9; at + 6 <= 9 + n && at + 6 <= data.length; at += 6) { const id = data.readUInt16BE(at), v = data.readUInt32BE(at + 2); if (id === 4) info.window = v; if (id === 5) info.maxFrame = v; if (id === 3) info.maxStreams = v; if (id === 1) info.table = v; } }
      resolve(info); };
    setTimeout(done, 400);
  });
}
async function alive(port) { const events = await talk(port, [get(1)], 300, 3000); return events.includes("H1"); }

const ours = await start(process.argv[2], process.argv.slice(3));
const node = await startNode();
const servers = { ours, node };
const infos = { ours: await serverInfo(ours.port), node: await serverInfo(node.port) };
console.log("announced: ours " + JSON.stringify(infos.ours) + " node " + JSON.stringify(infos.node));
// Differences that are the protocol leaving the choice to the server (RFC 9113): listed with the reason, counted as "policy", not as findings.
const policy = (k) => { if (k.name === "a request body of 1 MiB sent at once") return "the client sends past the window it has seen; ours counts a frame against the window granted by the time it is read; node, which answers without reading the body, resets the stream without an error or runs out of window, whichever comes first"; if (k.name === "request in one-byte fragments") return "both servers cap the CONTINUATION frames of a header block (ours 32 and 128 KiB: H2_MAX_CONTINUATIONS); node's cap on tiny ones is lower"; if (k.name.startsWith("DATA of the stream window +")) return "this server credits a stream window as it buffers the body (bounded by the body limit, answered 413); node, which does not read the body, runs out of window"; if (k.group === "goaway" && k.name !== "GOAWAY length 7" && k.name !== "GOAWAY on stream 1") return "after a GOAWAY from the client a server may go on answering (RFC 9113 6.8); node closes"; if (k.name === "PING ACK unsolicited") return "an unsolicited PING ACK is ignored (RFC 9113 6.7)"; return ""; };
let findings = 0, stricter = 0, same = 0, dead = 0, policies = 0; const rows = [];
for (const k of cases) {
  const out = {}; const memory = {};
  for (const [name, server] of Object.entries(servers)) {
    const before = rss(server.child.pid);
    const frames = (k.make ? k.make(infos[name]) : k.frames).flat(Infinity);
    out[name] = await talk(server.port, frames, k.group === "flood" ? 800 : 400, k.group === "flood" ? 15000 : 6000);
    memory[name] = [before, rss(server.child.pid)];
    if (!(await alive(server.port))) { out[name].push("DEAD"); }
  }
  const o = refused(out.ours), n = refused(out.node);
  let verdict = "same";
  if (out.ours.includes("DEAD") || out.node.includes("DEAD")) { verdict = "DEAD"; dead++; }
  else if (n && !o && policy(k)) { verdict = "policy"; policies++; }
  else if (n && !o) { verdict = "FINDING"; findings++; }
  else if (o && !n) { verdict = "stricter"; stricter++; }
  else same++;
  const mem = k.group === "flood" ? `  rss KiB ours ${memory.ours[0]}->${memory.ours[1]} node ${memory.node[0]}->${memory.node[1]}` : "";
  rows.push(`${verdict.padEnd(8)} [${k.group}] ${k.name}: ours ${summary(out.ours)} | node ${summary(out.node)}${mem}${verdict === "policy" ? "  (" + policy(k) + ")" : ""}`);
  if (verdict === "DEAD") {   // a server that died or hung is restarted for the next cases
    for (const [name, server] of Object.entries(servers)) if (!(await alive(server.port))) { server.child.kill(); servers[name] = name === "ours" ? await start(process.argv[2], process.argv.slice(3)) : await startNode(); }
  }
}
for (const row of rows) console.log(row);
console.log(`http2-node: ${cases.length} cases: ${same} same, ${stricter} stricter, ${policies} policy, ${findings} FINDING, ${dead} DEAD`);
for (const server of Object.values(servers)) server.child.kill();
process.exit(findings + dead > 0 ? 1 : 0);

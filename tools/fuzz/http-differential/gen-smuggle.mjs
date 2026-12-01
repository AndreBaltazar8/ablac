// Request smuggling cases for the framing differential, in gen.mjs's format (<id>\t<tags>\t<hex of the stream>): a fixed list
// of hand-made streams, one family per framing question, then seeded combinations of them. Each stream is one request
// followed by a marker request, so a parser that ends the first request in another place frames a different second one.
//   node gen-smuggle.mjs <seed> <count> > cases.tsv     (count: the combinations after the fixed list)
// The families: Content-Length with Transfer-Encoding (cl-te), duplicate or invalid Content-Length (cl), chunk sizes and
// what follows them (chunk), obsolete line folding (fold), bare CR or LF (eol), whitespace before the colon (colon), and long
// lines and heads (long).
let state = Number(process.argv[2] ?? 1) >>> 0;
const count = Number(process.argv[3] ?? 1000);
const random = () => { state = (state + 0x6d2b79f5) >>> 0; let t = state; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
const below = (n) => Math.floor(random() * n);
const pick = (a) => a[below(a.length)];
const CRLF = "\r\n";
const MARKER = `GET /smuggled HTTP/1.1${CRLF}Host: x${CRLF}${CRLF}`;
const out = [];
const emit = (tags, stream) => out.push(`${out.length}\t${tags}\t${Buffer.from(stream, "latin1").toString("hex")}`);

// A request from its head lines (after the request line) and body; `line` is the request line, `end` each line's ending.
const request = (headers, body = "", { line = "POST /p HTTP/1.1", end = CRLF, last = CRLF } = {}) =>
    line + end + headers.map((h) => h + end).join("") + last + body;
// A chunked body of "hello" and "!" with the given size spellings, and the last chunk.
const chunked = (s1 = "5", s2 = "1", last = "0" + CRLF + CRLF) => `${s1}${CRLF}hello${CRLF}${s2}${CRLF}!${CRLF}${last}`;
const BODY = chunked();

// --- cl-te: both framings at once, in both orders, with Transfer-Encoding values that may or may not mean chunked.
const teValues = ["chunked", "Chunked", " chunked", "chunked ", "\tchunked", "chunked, identity", "identity, chunked", "gzip, chunked",
    "chunked, gzip", "chunked,chunked", "identity", "xchunked", "chunked;q=1", "\"chunked\"", ",chunked", "chunked,", ""];
for (const te of teValues) {
    for (const cl of [BODY.length, 0, 5, BODY.length - 5]) {
        emit("cl-te,order-cl", request(["Host: x", `Content-Length: ${cl}`, `Transfer-Encoding: ${te}`], BODY) + MARKER);
        emit("cl-te,order-te", request(["Host: x", `Transfer-Encoding: ${te}`, `Content-Length: ${cl}`], BODY) + MARKER);
    }
    emit("cl-te,http10", request(["Host: x", `Transfer-Encoding: ${te}`], BODY, { line: "POST /p HTTP/1.0" }) + MARKER);
    emit("cl-te,two-te", request(["Host: x", "Transfer-Encoding: chunked", `Transfer-Encoding: ${te}`], BODY) + MARKER);
    emit("cl-te,two-te-rev", request(["Host: x", `Transfer-Encoding: ${te}`, "Transfer-Encoding: chunked"], BODY) + MARKER);
}
// Transfer-Encoding or Content-Length in a trailer, and a GET with a body.
emit("cl-te,trailer-te", request(["Host: x", "Transfer-Encoding: chunked"], chunked("5", "1", `0${CRLF}Transfer-Encoding: chunked${CRLF}${CRLF}`)) + MARKER);
emit("cl-te,trailer-cl", request(["Host: x", "Transfer-Encoding: chunked"], chunked("5", "1", `0${CRLF}Content-Length: 50${CRLF}${CRLF}`)) + MARKER);
emit("cl-te,get-body", request(["Host: x", "Content-Length: 5"], "hello", { line: "GET /p HTTP/1.1" }) + MARKER);
emit("cl-te,get-chunked", request(["Host: x", "Transfer-Encoding: chunked"], BODY, { line: "GET /p HTTP/1.1" }) + MARKER);

// --- cl: one or two Content-Length fields with odd values. The body is "hello" plus the marker.
const clValues = ["5", "5, 5", "5,5", "5 ,5", "5, 6", "5 5", "+5", "05", "0005", "0x5", "5.0", "-5", "", " ", " 5", "5 ", "\t5",
    "5\t", "5\x0b", "5\x00", "1e1", "99999999999999999999", "18446744073709551621", "9223372036854775813", "4294967301", "５",
    "5;", "5\"", "\"5\"", ",5", "5,", "5,,5"];
for (const value of clValues) {
    emit("cl,one", request(["Host: x", `Content-Length: ${value}`], "hello") + MARKER);
    emit("cl,two-same", request(["Host: x", "Content-Length: 5", `Content-Length: ${value}`], "hello") + MARKER);
    emit("cl,two-rev", request(["Host: x", `Content-Length: ${value}`, "Content-Length: 5"], "hello") + MARKER);
}
emit("cl,name-case", request(["Host: x", "content-length: 5", "CONTENT-LENGTH: 6"], "hello!") + MARKER);

// --- chunk: chunk-size spellings, what ends the size line and the data, extensions, the last chunk.
const sizes = ["5", "05", "000000000000000000005", "0x5", "+5", "-5", " 5", "5 ", "5\t", "\t5", "5;", "5;a", "5 ;a", "5;a=b", "5; a=b",
    "5;a=\"b\"", "5;a=\"b;c\"", "5;a=\"\r\n\"", "5;a\x00", "5;a=b\x7f", "5\r", "5\rx", "ffffffffffffffff5", "10000000000000005",
    "1000000000000000000000005", "5\x00", "５", "5g", "g", ""];
for (const size of sizes) emit("chunk,size", request(["Host: x", "Transfer-Encoding: chunked"], chunked(size)) + MARKER);
const dataEnds = ["\r\n", "\n", "\r", "", " \r\n", "\r\r\n", "\r\n\r\n", "xx\r\n"];
for (const after of dataEnds) {
    emit("chunk,data-end", request(["Host: x", "Transfer-Encoding: chunked"], `5${CRLF}hello${after}1${CRLF}!${CRLF}0${CRLF}${CRLF}`) + MARKER);
}
const sizeEnds = ["\n", "\r", "\r\r\n", " \n", "\n\r"];
for (const e of sizeEnds) emit("chunk,size-end", request(["Host: x", "Transfer-Encoding: chunked"], `5${e}hello${CRLF}0${CRLF}${CRLF}`) + MARKER);
const lasts = [`0${CRLF}${CRLF}`, `00${CRLF}${CRLF}`, `0;x=1${CRLF}${CRLF}`, `0 ${CRLF}${CRLF}`, `0\n\n`, `0${CRLF}\n`, `0\n${CRLF}`,
    `0${CRLF}X: y${CRLF}${CRLF}`, `0${CRLF}X: y\n${CRLF}`, `0${CRLF}X : y${CRLF}${CRLF}`, `0${CRLF}X: y${CRLF} z${CRLF}${CRLF}`,
    `0${CRLF}X y${CRLF}${CRLF}`, `0${CRLF}${CRLF.repeat(2)}`, `0${CRLF}`, `0x0${CRLF}${CRLF}`, `-0${CRLF}${CRLF}`];
for (const last of lasts) emit("chunk,last", request(["Host: x", "Transfer-Encoding: chunked"], chunked("5", "1", last)) + MARKER);

// --- fold: an obsolete line fold (a line starting with a space or tab) in or after framing fields.
const folds = [
    ["Transfer-Encoding:", " chunked"], ["Transfer-Encoding: chunked", " , identity"], ["Transfer-Encoding: identity", " , chunked"],
    ["Transfer-Encoding:", "\tchunked"], ["Content-Length:", " 5"], ["Content-Length: 5", " 5"], ["Content-Length: 1", " 0"],
    ["X-A: b", " Transfer-Encoding: chunked"], ["X-A: b", "\tContent-Length: 50"], ["X-A: b", " c"],
];
for (const [first, cont] of folds) {
    const te = first.startsWith("Transfer") || cont.includes("Transfer");
    emit("fold", request(["Host: x", first, cont, ...(te ? [] : ["Content-Length: 5"])], te ? BODY : "hello") + MARKER);
    emit("fold,with-cl", request(["Host: x", first, cont, "Content-Length: 5"], te ? BODY : "hello") + MARKER);
}
// A fold right after the request line, and one before the end of the head.
emit("fold,first", "POST /p HTTP/1.1\r\n Content-Length: 5\r\nHost: x\r\n\r\nhello" + MARKER);
emit("fold,last", request(["Host: x", "Content-Length: 5", " "], "hello") + MARKER);

// --- eol: bare CR or LF as line endings or inside lines.
const eols = ["\n", "\r", "\r\r\n", "\n\r"];
for (const e of eols) {
    emit("eol,line", request(["Host: x", "Content-Length: 5"], "hello", { end: e }) + MARKER);
    emit("eol,request-line", `POST /p HTTP/1.1${e}Host: x${CRLF}Content-Length: 5${CRLF}${CRLF}hello` + MARKER);
    emit("eol,cl-line", `POST /p HTTP/1.1${CRLF}Host: x${CRLF}Content-Length: 5${e}${CRLF}hello` + MARKER);
    emit("eol,te-line", `POST /p HTTP/1.1${CRLF}Host: x${CRLF}Transfer-Encoding: chunked${e}${CRLF}${BODY}` + MARKER);
    emit("eol,head-end", request(["Host: x", "Content-Length: 5"], "hello", { last: e }) + MARKER);
}
const inside = ["X-A: b\rc", "X-A: b\nc", "X\r-A: b", "Content-Length: 5\r6", "Content-Length: \r5", "Transfer-Encoding: chunked\rx",
    "Transfer-Encoding: \rchunked", "X-A: b\r Content-Length: 50", "X-A: b\n Content-Length: 50", "X-A: b\nContent-Length: 50"];
for (const h of inside) {
    const te = h.includes("Transfer");
    emit("eol,inside", request(["Host: x", h, ...(te ? [] : ["Content-Length: 5"])], te ? BODY : "hello") + MARKER);
}
emit("eol,in-target", "POST /p\rq HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhello" + MARKER);
emit("eol,in-method", "PO\rST /p HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhello" + MARKER);

// --- colon: whitespace or other bytes before the colon of a field name, and an empty name.
const names = ["Content-Length ", "Content-Length\t", " Content-Length", "\tContent-Length", "Content-Length  ", "Content-Length\x0b",
    "Content-Length\x00", "Content Length", "Content-Length\r", "Content_Length", "Content-Length:"];
for (const n of names) {
    emit("colon,cl", request(["Host: x", `${n}: 5`], "hello") + MARKER);
    emit("colon,cl-te", request(["Host: x", `${n}: 5`, "Transfer-Encoding: chunked"], BODY) + MARKER);
    const te = n.replace("Content-Length", "Transfer-Encoding").replace("Content_Length", "Transfer_Encoding").replace("Content Length", "Transfer Encoding");
    emit("colon,te", request(["Host: x", `${te}: chunked`, "Content-Length: 5"], BODY) + MARKER);
}
emit("colon,empty-name", request(["Host: x", ": 5", "Content-Length: 5"], "hello") + MARKER);
emit("colon,no-colon", request(["Host: x", "Content-Length 5"], "hello") + MARKER);
emit("colon,host", request(["Host : x", "Content-Length: 5"], "hello") + MARKER);

// --- long: lines and heads near the usual limits (8 KiB, 16 KiB llhttp's server default, 64 KiB Abla's default).
for (const n of [4000, 8180, 8200, 16300, 16400, 32000, 65400, 65600, 70000]) {
    emit("long,target", request(["Host: x", "Content-Length: 5"], "hello", { line: `POST /${"a".repeat(n)} HTTP/1.1` }) + MARKER);
    emit("long,value", request(["Host: x", `X-Long: ${"v".repeat(n)}`, "Content-Length: 5"], "hello") + MARKER);
    emit("long,name", request(["Host: x", `X-${"n".repeat(n)}: v`, "Content-Length: 5"], "hello") + MARKER);
    emit("long,many", request(["Host: x", ...Array.from({ length: Math.ceil(n / 20) }, (_, i) => `X-${i}: ${"v".repeat(12)}`), "Content-Length: 5"], "hello") + MARKER);
    emit("long,chunk-ext", request(["Host: x", "Transfer-Encoding: chunked"], chunked(`5;${"e".repeat(n)}`)) + MARKER);
    emit("long,trailer", request(["Host: x", "Transfer-Encoding: chunked"], chunked("5", "1", `0${CRLF}X-T: ${"t".repeat(n)}${CRLF}${CRLF}`)) + MARKER);
    emit("long,cl-zeros", request(["Host: x", `Content-Length: ${"0".repeat(n)}5`], "hello") + MARKER);
    emit("long,size-zeros", request(["Host: x", "Transfer-Encoding: chunked"], chunked(`${"0".repeat(n)}5`)) + MARKER);
}
// --- limit: where llhttp's limits are counted. Trailers against the head (alone and together with a long head), chunk
// extensions one long one and many short ones (per message?), zero-padded size lines.
const manyChunks = (n, ext, pad = "") => Array.from({ length: n }, () => `${pad}1${ext}${CRLF}x${CRLF}`).join("") + `0${CRLF}${CRLF}`;
for (const n of [16300, 16330, 16360, 16400]) {
    emit("limit,trailer-alone", request(["Host: x", "Transfer-Encoding: chunked"], chunked("5", "1", `0${CRLF}X-T: ${"t".repeat(n)}${CRLF}${CRLF}`)) + MARKER);
    emit("limit,ext-alone", request(["Host: x", "Transfer-Encoding: chunked"], chunked(`5;${"e".repeat(n)}`)) + MARKER);
}
for (const [head, trailer] of [[6000, 6000], [9000, 9000], [12000, 6000], [2000, 15000]]) {
    emit("limit,head-and-trailer", request(["Host: x", `X-H: ${"h".repeat(head)}`, "Transfer-Encoding: chunked"], chunked("5", "1", `0${CRLF}X-T: ${"t".repeat(trailer)}${CRLF}${CRLF}`)) + MARKER);
}
for (const [count, size] of [[3, 6000], [2, 9000]]) {
    const trailers = Array.from({ length: count }, (_, i) => `X-T${i}: ${"t".repeat(size)}${CRLF}`).join("");
    emit("limit,trailers-sum", request(["Host: x", "Transfer-Encoding: chunked"], chunked("5", "1", `0${CRLF}${trailers}${CRLF}`)) + MARKER);
}
for (const [count, length] of [[100, 100], [200, 100], [1000, 20], [2000, 10], [20, 1000]]) {
    emit("limit,ext-sum", request(["Host: x", "Transfer-Encoding: chunked"], manyChunks(count, `;${"e".repeat(length - 1)}`)) + MARKER);
}
for (const [count, zeros] of [[100, 200], [10, 2000], [1, 16400]]) {
    emit("limit,size-zeros-sum", request(["Host: x", "Transfer-Encoding: chunked"], manyChunks(count, "", "0".repeat(zeros))) + MARKER);
}
emit("limit,head-and-ext", request(["Host: x", `X-H: ${"h".repeat(12000)}`, "Transfer-Encoding: chunked"], chunked(`5;${"e".repeat(6000)}`)) + MARKER);
// Transfer-Encoding alone with whitespace around chunked.
for (const te of [" chunked", "chunked ", "\tchunked", "chunked\t", " \tchunked", "chunked \t", "\t chunked \t", "  chunked  "]) {
    emit("cl-te,te-only-ws", request(["Host: x", `Transfer-Encoding: ${te}`], BODY) + MARKER);
}
const fixed = out.length;

// --- combinations: a CL, chunked or CL+TE request with one to three perturbations from the families above.
const perturb = [
    (h) => h.map((x) => x.replace(": ", " : ")),
    (h) => h.map((x) => x.replace(": ", ":\t")),
    (h) => [...h.slice(0, 1), " x", ...h.slice(1)],
    (h) => [...h, `Content-Length: ${pick(clValues)}`],
    (h) => [...h, `Transfer-Encoding: ${pick(teValues)}`],
    (h) => [pick(["X-A: b\rc", "X-A: b\r Transfer-Encoding: chunked"]), ...h],
    (h) => [...h, `X-Long: ${"v".repeat(pick([8200, 16400, 66000]))}`],
];
for (let i = 0; i < count; i++) {
    const tags = new Set(["combo"]);
    const mode = pick(["cl", "chunked", "both", "both-rev"]);
    tags.add(`mode-${mode}`);
    let headers = ["Host: x"];
    let body = "hello";
    if (mode === "cl") headers.push("Content-Length: 5");
    else if (mode === "chunked") { headers.push("Transfer-Encoding: chunked"); body = chunked(pick(sizes)); }
    else {
        body = chunked(pick(sizes), "1", pick(lasts));
        const cl = `Content-Length: ${pick([body.length, 5, 0])}`;
        headers.push(...(mode === "both" ? [cl, "Transfer-Encoding: chunked"] : ["Transfer-Encoding: chunked", cl]));
    }
    const n = 1 + below(3);
    for (let k = 0; k < n; k++) { const p = below(perturb.length); tags.add(`p${p}`); headers = perturb[p](headers); }
    const end = random() < 0.85 ? CRLF : pick(eols);
    if (end !== CRLF) tags.add("eol");
    emit([...tags].sort().join(","), request(headers, body, { end }) + MARKER);
}
console.log(out.join("\n"));
console.error(`gen-smuggle: ${fixed} fixed streams, ${out.length - fixed} combinations`);

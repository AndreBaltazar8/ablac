import fs from "node:fs";
// Randomized cases for abla/date (tests/cases/date-differential) with JavaScript's Date's answers: utcDate's fields,
// utcIso8601 (Date#toISOString, six-digit signed years included), httpDate (Date#toUTCString, for years 0000 to 9999, the
// range abla/date promises), utcMilliseconds and dayOfYear (setUTCFullYear and setUTCHours on valid fields), dateLeapYear
// and dateDaysInMonth (the last day of the month), and utcIso8601Parse and httpDateParse on texts Date wrote, damaged at
// a random place. Times cover Date's whole range (+-8.64e15 ms), with weight on days around 1970, year 0, leap days and the
// year 10000. Parsing follows abla/date's documented grammar (Date.parse takes far more): an ISO date, or date, "T", time,
// optional ".mmm", "Z" or a numeric offset; an IMF-fixdate with the right weekday; valid fields; the value then is Date's.
//   node date-differential.mjs cases SEED COUNT | expected SEED COUNT | compare CASES EXPECTED ANSWERS
const [mode, seedText = "1", countText = "1000"] = process.argv.slice(2);
let seed = Number(seedText) >>> 0 || 1;
const next = () => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed; };
const below = (n) => next() % n;
const pick = (items) => items[below(items.length)];
const hex = (s) => s.length === 0 ? "-" : Buffer.from(s, "latin1").toString("hex");
const limit = 8640000000000000;
const day = 86400000;
// A time: anywhere in Date's range, or near a day that tends to break calendar code.
function time() {
    const r = below(6);
    if (r === 0) return Math.floor((next() / 4294967296 * 2 - 1) * limit);
    const anchors = [0, -1, 951782400000, -62135596800000, -62198755200000, -62167219200000, 253402300800000, 4107542400000, -2208988800000, -8640000000000000, 8640000000000000, 1709164800000, 68256000000000];
    const t = pick(anchors) + (below(2) ? 1 : -1) * (below(4) === 0 ? below(400) * day * 365 : below(3 * day));
    return Math.max(-limit, Math.min(limit, t));
}
const pad = (n, w) => `${n}`.padStart(w, "0");
// A text with one damage, or none.
function damage(s) {
    const r = below(8);
    if (r < 3) return s;
    const at = below(s.length);
    if (r === 3) return s.slice(0, at) + pick("0123456789-:TZ., +x9") + s.slice(at + 1);
    if (r === 4) return s.slice(0, at) + s.slice(at + 1);
    if (r === 5) return s.slice(0, at) + pick("0Z ") + s.slice(at);
    if (r === 6) return s.toLowerCase();
    return s.replace(/\d\d/, () => pick(["00", "13", "24", "29", "30", "31", "32", "59", "60", "99"]));
}
const isoText = (t) => { const s = new Date(t).toISOString(); const r = below(3); return r === 0 ? s.slice(0, s.indexOf("T")) : r === 1 ? s.replace(/\.\d{3}Z$/, "Z") : s; };
// utcIso8601Parse's grammar: [+-]yyyyyy or yyyy, "-mm-dd", then optionally "Thh:mm:ss" [".mmm"] zone; "-000000" isn't a year.
function isoParse(s) {
    const m = /^(?:([+-])(\d{6})|(\d{4}))-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{3}))?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d))?$/.exec(s);
    if (!m || (m[1] === "-" && m[2] === "000000")) return null;
    const year = m[3] !== undefined ? Number(m[3]) : (m[1] === "-" ? -1 : 1) * Number(m[2]);
    const local = fromFields(year, Number(m[4]), Number(m[5]), Number(m[6] ?? 0), Number(m[7] ?? 0), Number(m[8] ?? 0), Number(m[9] ?? 0));
    if (local === null || !m[6] || s.endsWith("Z")) return local;
    // Ask Node to apply the zone in a year within Date's range.
    const cycles = Math.floor((year - 1600) / 400);
    const stamp = String(year - cycles * 400) + s.slice(m[3] === undefined ? 7 : 4);
    return BigInt(Date.parse(stamp)) + BigInt(cycles) * 146097n * BigInt(day);
}
// The time of valid fields (Date's), or null when any is out of range (Date would roll it over). abla/date takes years past
// Date's range: the Gregorian calendar repeats every 400 years (146097 days), so the year moves into 1600 to 1999 by whole
// cycles for Date, and the cycles come back as days, added as BigInt (times past 2^53 ms are exact integers in Abla).
function fromFields(year, month, dayOfMonth, hour, minute, second, ms) {
    if (month < 1 || month > 12 || dayOfMonth < 1 || hour > 23 || minute > 59 || second > 59) return null;
    const cycles = Math.floor((year - 1600) / 400);
    const d = new Date(0);
    d.setUTCFullYear(year - cycles * 400, month - 1, dayOfMonth);
    d.setUTCHours(hour, minute, second, ms);
    if (d.getUTCDate() !== dayOfMonth) return null;
    return BigInt(d.getTime()) + BigInt(cycles) * 146097n * BigInt(day);
}
const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
// httpDateParse's grammar: "Www, dd Mmm yyyy hh:mm:ss GMT", exactly 29 bytes, the right weekday, valid fields.
function httpParse(s) {
    const m = /^(Sun|Mon|Tue|Wed|Thu|Fri|Sat), (\d{2}) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$/.exec(s);
    if (!m) return null;
    const t = fromFields(Number(m[4]), months.indexOf(m[3]) + 1, Number(m[2]), Number(m[5]), Number(m[6]), Number(m[7]), 0);
    return t !== null && weekdays[new Date(Number(t)).getUTCDay()] === m[1] ? t : null;
}
const inHttpRange = (t) => t >= -62167219200000 && t < 253402300800000;
const ops = {
    fields: () => { const t = time(), d = new Date(t); return [[`${t}`], [d.getUTCFullYear(), d.getUTCMonth() + 1, d.getUTCDate(), d.getUTCHours(), d.getUTCMinutes(), d.getUTCSeconds(), d.getUTCMilliseconds(), d.getUTCDay()].join(" ")]; },
    iso8601: () => { const t = time(); return [[`${t}`], hex(new Date(t).toISOString())]; },
    httpDate: () => { let t = time(); if (!inHttpRange(t)) t = ((t % 253402300800000) + 253402300800000) % 253402300800000 - 62167219200000 + 1; return [[`${t}`], hex(new Date(t).toUTCString())]; },
    utcMilliseconds: () => { const d = new Date(time()); const f = [d.getUTCFullYear(), d.getUTCMonth() + 1, d.getUTCDate(), d.getUTCHours(), d.getUTCMinutes(), d.getUTCSeconds(), d.getUTCMilliseconds()]; return [f.map(String), `${d.getTime()}`]; },
    dayOfYear: () => { const d = new Date(time()), y = d.getUTCFullYear(), m = d.getUTCMonth() + 1, dd = d.getUTCDate(); return [[`${y}`, `${m}`, `${dd}`], `${(fromFields(y, m, dd, 0, 0, 0, 0) - fromFields(y, 1, 1, 0, 0, 0, 0)) / BigInt(day) + 1n}`]; },
    leapYear: () => { const y = pick([below(3000), -below(3000), pick([0, 100, 200, 400, 1900, 2000, 2100, -100, -400, -4, 4, 1600, 275760, -271821])]); const d = new Date(0); d.setUTCFullYear(y, 1, 29); return [[`${y}`], `${d.getUTCMonth() === 1}`]; },
    daysInMonth: () => { const y = pick([below(3000), -below(3000), 2000, 1900, 2100, 0, -1]), m = 1 + below(12); const d = new Date(0); d.setUTCFullYear(y, m, 0); return [[`${y}`, `${m}`], `${d.getUTCDate()}`]; },
    // Now and then the year "-000000", which toISOString never writes and abla/date refuses (it isn't a year).
    isoParse: () => {
        let s = isoText(time());
        if (s.endsWith("Z") && below(2)) {
            const pair = n => String(n).padStart(2, "0");
            s = s.slice(0, -1) + pick(["+", "-"]) + pair(below(24)) + ":" + pair(below(60));
        }
        if (below(20) === 0) s = "-000000" + s.slice(s.indexOf("-", 1));
        s = damage(s);
        const t = isoParse(s);
        return [[hex(s)], t === null ? "null" : `${t}`];
    },
    httpParse: () => { let t = time(); if (!inHttpRange(t)) t = 951782400000 + below(400) * day; const s = damage(new Date(t).toUTCString()); const v = httpParse(s); return [[hex(s)], v === null ? "null" : `${v}`]; },
};
const names = Object.keys(ops);
if (mode === "compare") {
    const [casesFile, expectedFile, answersFile] = process.argv.slice(3);
    const lines = (f) => fs.readFileSync(f, "utf8").split("\n").slice(0, -1);
    const cases = lines(casesFile), expected = lines(expectedFile), answers = lines(answersFile);
    let differ = 0;
    for (let i = 0; i < cases.length; i++) if (expected[i] !== answers[i]) { differ += 1; if (differ <= 8) console.log(`${cases[i].slice(0, 300)}\tnode ${expected[i]}\tabla ${answers[i]}`); }
    if (cases.length !== answers.length) { console.log(`${answers.length} answers for ${cases.length} cases`); differ += 1; }
    console.log(differ === 0 ? `all ${cases.length} equal` : `${differ} of ${cases.length} differ`);
    process.exit(differ === 0 ? 0 : 1);
}
if (mode !== "cases" && mode !== "expected") { console.error("usage: node date-differential.mjs cases|expected SEED COUNT, or compare CASES EXPECTED ANSWERS"); process.exit(2); }
const count = Number(countText);
for (let i = 0; i < count; i++) {
    const name = names[i % names.length];
    const [args, want] = ops[name]();
    console.log(mode === "cases" ? [name, ...args].join(" ") : want);
}

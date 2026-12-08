import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

const [chrome, caseDirectory, scenarioFile, ...flags] = process.argv.slice(2);
const caseRoot = resolve(caseDirectory);
const harness = fileURLToPath(new URL(".", import.meta.url));
const scenario = "/case/" + scenarioFile.split(sep).map(encodeURIComponent).join("/");
const contentTypes = {
    ".html": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8",
    ".wasm": "application/wasm",
};

let report;
let fail;
const result = new Promise((resolve, reject) => {
    report = resolve;
    fail = reject;
});
const server = createServer(async (request, response) => {
    if (!flags.includes("--no-isolation")) {
        response.setHeader("Cross-Origin-Opener-Policy", "same-origin");
        response.setHeader("Cross-Origin-Embedder-Policy", "require-corp");
    }
    try {
        const pathname = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
        if (request.method === "POST" && pathname === "/result") {
            request.setEncoding("utf8");
            let body = "";
            for await (const chunk of request) body += chunk;
            const data = JSON.parse(body);
            response.writeHead(204).end();
            report(data);
            return;
        }

        const isCase = pathname.startsWith("/case/");
        const root = isCase ? caseRoot : harness;
        const path = resolve(root, pathname === "/" ? "browser.html" : pathname.split("/").slice(2).join("/"));
        const subpath = relative(root, path);
        if (request.method !== "GET" || isAbsolute(subpath) || subpath === ".." ||
            subpath.startsWith(".." + sep) ||
            (!isCase && pathname !== "/" && pathname !== "/harness/worker.mjs")) {
            response.writeHead(404).end();
            return;
        }

        const bytes = await readFile(path);
        response.setHeader("Content-Type", contentTypes[extname(path)] ?? "application/octet-stream");
        response.end(bytes);
    } catch {
        response.writeHead(404).end();
    }
});

const profile = await mkdtemp(join(tmpdir(), "abla-wasm-chrome-"));
let browser;
let timer;
try {
    server.listen(0, "127.0.0.1");
    await once(server, "listening");
    const { port } = server.address();
    const url = new URL(`http://127.0.0.1:${port}/`);
    url.searchParams.set("scenario", scenario);
    if (flags.includes("--page-host")) url.searchParams.set("page-host", "");
    browser = spawn(chrome, [
        "--headless", "--no-first-run", "--no-default-browser-check",
        "--disable-background-networking", `--user-data-dir=${profile}`, url.href,
    ], { stdio: ["ignore", "ignore", "pipe"] });
    let diagnostics = "";
    browser.stderr.setEncoding("utf8").on("data", (chunk) => {
        diagnostics = (diagnostics + chunk).slice(-4096);
    });
    browser.once("error", fail);
    browser.once("exit", (code, signal) => fail(new Error(`Chrome exited (${signal ?? code})\n${diagnostics}`)));
    timer = setTimeout(() => fail(new Error(`Chrome smoke timed out\n${diagnostics}`)), 30_000);
    const outcome = await result;
    if (!outcome.ok) throw new Error(outcome.error);
    console.log("wasm threads: Chrome scenario passed");
    if (outcome.report !== undefined) console.log(JSON.stringify(outcome.report));
} finally {
    clearTimeout(timer);
    server.close();
    if (browser && browser.exitCode === null && browser.signalCode === null && browser.pid) {
        const closed = once(browser, "close");
        browser.kill("SIGKILL");
        await closed;
    }
    await rm(profile, { recursive: true, force: true });
}

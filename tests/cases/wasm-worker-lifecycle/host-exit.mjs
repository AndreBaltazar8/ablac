// Used only by the Node lifecycle checks. Exits without a protocol reply.
self.addEventListener("message", ({ data }) => {
    if (data.type === "bootstrap") self.postMessage({ type: "ready" });
    if (data.type === "invoke" || data.type === "test-exit") process.exit(0);
});

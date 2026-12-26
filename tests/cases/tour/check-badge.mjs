export default async function check() {
    const frame = document.createElement("iframe");
    frame.src = new URL("index.html", import.meta.url);
    const loaded = new Promise(resolve => { frame.onload = resolve; });
    document.body.append(frame);
    await loaded;
    const find = name => frame.contentDocument.querySelector(name);
    const button = find("button");
    while (button.disabled) await new Promise(resolve => setTimeout(resolve, 20));
    button.click();
    while (!find("output").textContent) await new Promise(resolve => setTimeout(resolve, 20));
    const label = find("pre").textContent;
    const next = find("output").textContent;
    if (label !== "Zoë 🎈: 41\n" || next !== "42") throw Error(JSON.stringify({ label, next }));
}

export default async function check() {
    const frame = document.createElement("iframe");
    frame.src = new URL("index.html", import.meta.url);
    const loaded = new Promise(resolve => { frame.onload = resolve; });
    document.body.append(frame);
    await loaded;
    const page = frame.contentDocument;
    const button = page.querySelector("button");
    // A module script's top-level await may finish after the frame loads.
    if (button.disabled) await new Promise(resolve => {
        const observer = new MutationObserver(() => {
            observer.disconnect();
            resolve();
        });
        observer.observe(button, { attributeFilter: ["disabled"] });
    });
    for (const [people, expected] of [[3, 334], [4, 250]]) {
        if (people === 4) page.querySelectorAll("input")[1].value = people;
        button.click();
        const actual = page.querySelector("output").value;
        if (actual !== expected + " cents per person") throw new Error(`Party of ${people}: got "${actual}"`);
    }
}

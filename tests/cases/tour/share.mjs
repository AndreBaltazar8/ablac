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
    const [bill, party] = page.querySelectorAll("input");
    for (const [amount, people, expected] of [["1000", "3", 334], ["1000", "4", 250], ["1e2", "2", 50], ["125", "1.0", 125]]) {
        bill.value = amount;
        party.value = people;
        if (!bill.checkValidity() || !party.checkValidity()) throw new Error("Expected valid numbers");
        button.click();
        const actual = page.querySelector("output").value;
        if (actual !== expected + " cents per person") throw new Error(`Party of ${people}: got "${actual}"`);
    }
}

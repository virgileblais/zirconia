// Body of a WKWebView callAsyncJavaScript call. "source" and "dark" are
// structured arguments. Never turn note contents into executable script.
try {
    mermaid.initialize({
        startOnLoad: false,
        securityLevel: "strict",
        htmlLabels: false,
        theme: dark ? "dark" : "neutral",
        fontFamily: "Helvetica, Arial, sans-serif",
        flowchart: { htmlLabels: false },
        maxTextSize: 100000,
        maxEdges: 1500
    });
    const { svg, width, height } = await mermaid.render("diagram", source);
    if (![width, height].every(n => Number.isFinite(n) && n > 0)) {
        throw new Error("The diagram has no visible geometry.");
    }
    // Decode as a static image. No diagram markup enters the document DOM.
    const ratio = Math.min(3, 4096 / Math.max(width, height), Math.sqrt(6000000 / (width * height)));
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(width * ratio));
    canvas.height = Math.max(1, Math.round(height * ratio));
    const sized = svg.replace(/<svg\b[^>]*>/, tag => tag
        .replace(/\s(?:width|height)="[^"]*"/g, "")
        .replace(/max-width:[^;"]*;?/, "")
        .replace(/>$/, ' width="' + canvas.width + '" height="' + canvas.height + '">'));
    const image = new Image();
    image.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(sized);
    await image.decode();
    const context = canvas.getContext("2d");
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    return { png: canvas.toDataURL("image/png").split(",")[1], width, height,
        cost: canvas.width * canvas.height * 4 };
} catch (error) {
    return { error: String(error?.message || error).slice(0, 1200) };
}

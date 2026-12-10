function fitFormula() {
    const formula = document.getElementById("formula");
    const content = formula.firstElementChild;
    if (!content || content.classList.contains("message")) return;
    const compact = document.documentElement.classList.contains("compact-preview");
    const width = Math.max(1, formula.clientWidth - (compact ? 0 : 28));
    const height = Math.max(1, formula.clientHeight - (compact ? 0 : 12));
    const scale = Math.min(1, width / Math.max(content.scrollWidth, 1),
        height / Math.max(content.scrollHeight, 1));
    content.style.transform = scale < 1 ? "scale(" + scale + ")" : "";
}

function typeset(expression, content, display, macros) {
    katex.render(expression, content, {
        displayMode: display,
        macros: {
            "\\ensuremath": "#1",
            "\\xspace": "",
            "\\mbox": "\\text{#1}",
            "\\bm": "\\boldsymbol{#1}",
            "\\mathbbm": "\\mathbb{#1}",
            "\\qedhere": "\\quad\\square",
            "\\qed": "\\quad\\square",
            "\\intertext": "\\text{#1}\\\\",
            "\\shortintertext": "\\text{#1}\\\\",
            "\\allowdisplaybreaks": "",
            ...macros,
            "\\label": "\\YanYeDiscard{#1}",
            "\\YanYeDiscard": "{\\def\\YanYeLabel{#1}}"
        },
        maxExpand: 500,
        maxSize: 40,
        strict: "ignore",
        trust: false
    });
}

window.addEventListener("resize", fitFormula);

function previewExpression(expression) {
    const environments = {
        equation: "equation*",
        align: "align*",
        alignat: "alignat*",
        gather: "gather*",
        flalign: "aligned",
        eqnarray: "aligned",
        multline: "gathered"
    };
    return expression.replace(
        /\\(begin|end)\s*\{\s*(equation|align|alignat|gather|flalign|eqnarray|multline)\*?\s*\}/g,
        (_, boundary, name) => "\\" + boundary + "{" + environments[name] + "}"
    );
}

async function renderFormula(expression, display, dark, macros) {
    document.documentElement.classList.toggle("dark", dark);
    const formula = document.getElementById("formula");
    formula.replaceChildren();
    if (!expression) return;
    try {
        const content = document.createElement("div");
        formula.append(content);
        typeset(previewExpression(expression), content, display, macros);
        await document.fonts.ready;
        fitFormula();
    } catch (error) {
        const message = document.createElement("span");
        message.className = "message";
        message.textContent = "当前公式暂无法预览";
        message.title = error.message;
        formula.replaceChildren(message);
    }
}

let sourceRender = 0;

async function renderInSource(formula, dark, size, clear) {
    const generation = ++sourceRender;
    const page = document.documentElement;
    const host = document.getElementById("formula");
    page.classList.add("source-formula");
    page.classList.toggle("dark", dark);
    page.style.fontSize = size + "px";
    if (clear || !formula.expression) host.replaceChildren();
    if (!formula.expression) return null;

    const content = document.createElement("div");
    try {
        typeset(previewExpression(formula.expression), content, true, formula.macros);
    } catch {
        return null;
    }
    // Load the fonts with the old preview still visible, then swap the completed render.
    content.style.cssText = "position:absolute;visibility:hidden;width:max-content";
    document.body.append(content);
    try {
        content.getBoundingClientRect();
        if (document.fonts.status === "loading") await document.fonts.ready;
        if (generation !== sourceRender) return null;
        content.removeAttribute("style");
        host.replaceChildren(content);
        fitFormula();
        return [content.offsetWidth, content.offsetHeight];
    } finally {
        if (content.parentNode === document.body) content.remove();
    }
}

async function renderFloatingPreview(formula, display, dark, size) {
    const page = document.documentElement;
    page.classList.add("floating-preview");
    page.classList.toggle("compact-preview", !display);
    page.style.fontSize = display ? "" : size + "px";
    await renderFormula(formula.expression, display, dark, formula.macros);
    if (display) return [410, 94];
    const content = document.querySelector("#formula > div");
    return content ? [content.offsetWidth, content.offsetHeight] : null;
}

async function renderFormulaAtlas(formulas, size) {
    document.documentElement.classList.add("formula-atlas");
    document.documentElement.style.fontSize = size + "px";
    const formula = document.getElementById("formula");
    formula.replaceChildren();
    const samples = formulas.map(({ expression, macros }) => {
        const sample = document.createElement("div");
        sample.className = "formula-sample";
        const content = document.createElement("span");
        const baseline = document.createElement("span");
        baseline.className = "formula-baseline";
        try {
            typeset(expression, content, false, macros);
        } catch {
            return null;
        }
        sample.append(content, baseline);
        formula.append(sample);
        return { sample, baseline };
    });
    // Force font discovery before waiting for KaTeX's web fonts.
    for (const entry of samples) {
        if (entry) entry.sample.getBoundingClientRect();
    }
    await document.fonts.ready;
    const width = document.documentElement.clientWidth;
    let x = 0;
    let y = 0;
    let rowHeight = 0;
    return samples.map(entry => {
        if (!entry) return null;
        const { sample, baseline } = entry;
        const bounds = sample.getBoundingClientRect();
        const w = Math.ceil(bounds.width);
        const h = Math.ceil(bounds.height);
        if (w > width || h > 128) {
            sample.remove();
            return null;
        }
        const baselineY = baseline.getBoundingClientRect().top - bounds.top;
        if (x + w > width) {
            x = 0;
            y += rowHeight;
            rowHeight = 0;
        }
        sample.style.left = x + "px";
        sample.style.top = y + "px";
        const result = [x, y, w, h, baselineY];
        x += w;
        rowHeight = Math.max(rowHeight, h);
        return result;
    });
}

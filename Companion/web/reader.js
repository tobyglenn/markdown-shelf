"use strict";
// Turns Markdown into a page. The apps call showMarkdown() after the page loads.

/** The file part of a relative address, or "" for anything else. */
function relativePath(address) {
  if (!address || address.startsWith("#") || hasScheme(address)) return "";
  const path = address.split(/[?#]/)[0];
  try { return decodeURIComponent(path); } catch { return path; /* A stray % is part of the name. */ }
}

const hasScheme = (address) => /^([a-z][a-z0-9+.-]*:|\/\/)/i.test(address);
// Keep export metadata outside the document. Only a link rewritten by this
// reader can have its original, sanitized destination restored on export.
const originals = new WeakMap();
const relativeImages = new WeakMap();

function slug(text, used, nextSuffix) {
  const base = text.trim().toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, "").replace(/\s/g, "-") || "section";
  let name = base;
  let n = nextSuffix.get(base) || 1;
  while (used.has(name)) name = `${base}-${n++}`;
  nextSuffix.set(base, n);
  used.add(name);
  return name;
}

/**
 * options.assets: address that relative image paths are appended to.
 * options.links: address that relative link paths are appended to.
 * options.scale: text size multiplier.
 * options.stay: keep the reading position, for a newer version of the same document.
 */
function showMarkdown(text, options = {}) {
  const page = document.getElementById("document");
  const markdown = text.replace(/^\uFEFF/, "").replace(/^---\r?\n[\s\S]*?\r?\n(---|\.\.\.)\r?\n/, "");
  const parser = window.markdownit({ html: true, linkify: true })
    .use(window.markdownitTaskLists).use(window.markdownitFootnote);

  // Styles are removed below, so table alignment moves to an attribute first.
  const html = parser.render(markdown).replace(/(<t[hd]) style="text-align:(left|center|right)"/g, '$1 align="$2"');
  const clean = window.DOMPurify.sanitize(html, {
    RETURN_DOM_FRAGMENT: true,
    USE_PROFILES: { html: true },
    ALLOW_DATA_ATTR: false,
    FORBID_TAGS: ["style", "form", "button", "textarea", "select", "iframe", "object", "embed", "audio", "video", "source", "area", "template"],
    FORBID_ATTR: ["style", "srcset", "ping", "formaction", "background", "autofocus", "target", "download"],
    ALLOWED_URI_REGEXP: /^(?:(?:https?|mailto|tel):|[^a-z]|[a-z+.-]+(?:[^a-z+.\-:]|$))/i,
  });

  for (const image of clean.querySelectorAll("img")) {
    const source = image.getAttribute("src");
    const path = relativePath(source);
    if (path) {
      relativeImages.set(image, path);
      image.src = (options.assets || "") + encodeURIComponent(path);
    } else if (source && !/^(?:https?:\/\/|\/\/|data:image\/(?:png|gif|jpeg|webp|avif|bmp|heic|svg\+xml)[;,])/i.test(source)) {
      image.removeAttribute("src");
    }
    image.referrerPolicy = "no-referrer";
    image.loading = "lazy";
    image.addEventListener("error", () => {
      const note = document.createElement("span");
      note.className = "missing";
      note.textContent = image.alt ? `Image not available: ${image.alt}` : "Image not available";
      image.replaceWith(note);
    }, { once: true });
  }
  // The page's own address would swallow a leading "../", so the path travels whole.
  for (const link of clean.querySelectorAll("a[href]")) {
    const path = relativePath(link.getAttribute("href"));
    if (!path) continue;
    originals.set(link, link.getAttribute("href"));
    link.href = (options.links || "") + encodeURIComponent(path);
  }
  for (const input of clean.querySelectorAll("input")) {
    if (input.type !== "checkbox") input.remove();
    else {
      input.removeAttribute("src");
      input.disabled = true;
    }
  }
  for (const table of clean.querySelectorAll("table")) {
    const box = document.createElement("div");
    box.className = "table";
    table.replaceWith(box);
    box.append(table);
  }
  const used = new Set();
  const nextSuffix = new Map();
  for (const heading of clean.querySelectorAll("h1, h2, h3, h4, h5, h6")) heading.id = slug(heading.textContent, used, nextSuffix);
  for (const code of clean.querySelectorAll("pre code[class*=language-]")) {
    const language = /language-([\w+#.-]+)/.exec(code.className)?.[1];
    // Keep very large code listings readable without blocking the web view.
    if (language && window.hljs.getLanguage(language) && !code.childElementCount && code.textContent.length <= 100000) {
      window.hljs.highlightElement(code);
    }
  }

  const top = options.stay ? window.scrollY : 0;
  page.replaceChildren(clean);
  setScale(options.scale || 1);
  window.scrollTo(0, top);
  return document.querySelector("h1")?.textContent || "";
}

function setScale(scale) {
  document.documentElement.style.setProperty("--scale", String(scale));
}

/** The apps supply a new random marker for each export. Only real, relative
 * image nodes can request embedding. Ordinary text is never treated as a URL. */
function exportedDocument(marker) {
  const page = document.getElementById("document");
  const copy = page.cloneNode(true);
  const links = page.querySelectorAll("a");
  copy.querySelectorAll("a").forEach((link, index) => {
    const original = originals.get(links[index]);
    if (original) link.setAttribute("href", original);
  });
  const images = page.querySelectorAll("img");
  const indices = new Map();
  copy.querySelectorAll("img").forEach((image, index) => {
    const path = relativeImages.get(images[index]);
    if (!path) return;
    if (!indices.has(path)) indices.set(path, indices.size);
    image.setAttribute("src", marker + indices.get(path));
  });
  return { body: copy.innerHTML, sources: Array.from(indices.keys()) };
}

// Synthetic document routes only work inside a live reader. Do not turn them
// into broken PDF annotations. Keep ordinary web URLs and restore the view.
const printLinks = new WeakMap();
function prepareForPrint() {
  for (const link of document.querySelectorAll("main a[href]")) {
    if (!originals.has(link)) continue;
    printLinks.set(link, link.getAttribute("href"));
    link.removeAttribute("href");
  }
}

function finishPrinting() {
  for (const link of document.querySelectorAll("main a")) {
    if (!printLinks.has(link)) continue;
    link.setAttribute("href", printLinks.get(link));
    printLinks.delete(link);
  }
}

window.addEventListener("beforeprint", prepareForPrint);
window.addEventListener("afterprint", finishPrinting);

document.addEventListener("click", (event) => {
  const link = event.target.closest("a[href]");
  const target = link?.getAttribute("href") || "";
  if (!target.startsWith("#")) return;
  event.preventDefault();
  let id = target.slice(1);
  try { id = decodeURIComponent(id); } catch { /* Use it as written. */ }
  const targetElement = document.getElementById("document").querySelector("#" + CSS.escape(id || "top"));
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  targetElement?.scrollIntoView({ behavior: reduceMotion ? "instant" : "smooth" });
});

"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const { JSDOM } = require("jsdom");

const web = path.resolve(__dirname, "../../web");
const read = (file) => fs.readFileSync(path.join(web, file), "utf8");

function reader(t, prefix = "shelf://") {
  const { window } = new JSDOM(read("reader.html"), { runScripts: "outside-only", url: prefix + "app/reader.html" });
  t.after(() => window.close());
  const { document } = window;
  const main = document.getElementById("document");
  for (const script of document.querySelectorAll("script[src]")) {
    window.eval(read(script.getAttribute("src")) + "\n" +
      (script.getAttribute("src") === "reader.js" ? "window.render = showMarkdown; window.exportPage = exportedDocument;" : ""));
  }
  const scroll = [];
  window.scrollTo = (x, y) => scroll.push(y);
  const show = (text, opts) => window.render(text, { assets: prefix + "image/", links: prefix + "link/", ...opts });
  const share = () => {
    const { body, sources } = window.exportPage("nonced-");
    const html = document.createElement("main");
    html.innerHTML = body;
    return { html, sources: [...sources] };
  };
  return { window, main, show, share, scroll };
}

for (const prefix of ["shelf://", "https://shelf.invalid/"]) {
  test("bundled renderer, local images, links and embedded export on " + prefix, (t) => {
    const { main, show, share } = reader(t, prefix);
    assert.equal(show("\uFEFF---\r\ntitle: Metadata\r\n---\r\n# Trip 🏕\n\n" +
      "[Next](../new%20day.md?one#packing) ![Map](img/caf%C3%A9%20plan.png)\n\n" +
      "![Again](img/caf%C3%A9%20plan.png) ![Alt](../next.png) ![Web](https://example.com/a.png)"), "Trip 🏕");
    assert.doesNotMatch(main.textContent, /Metadata/);
    assert.equal(main.querySelector("a").getAttribute("href"), prefix + "link/..%2Fnew%20day.md");
    assert.equal(main.querySelector("img").getAttribute("src"), prefix + "image/img%2Fcaf%C3%A9%20plan.png");
    const { html, sources } = share();
    assert.deepEqual(sources, ["img/café plan.png", "../next.png"]);
    assert.deepEqual([...html.querySelectorAll("img")].map(el => el.getAttribute("src")),
      ["nonced-0", "nonced-0", "nonced-1", "https://example.com/a.png"]);
    assert.equal(html.querySelector("a").getAttribute("href"), "../new%20day.md?one#packing");
    assert.ok(!html.innerHTML.includes(prefix));
    assert.ok(main.querySelector("img").getAttribute("src").startsWith(prefix));
    show("Second document");
    assert.deepEqual(share().sources, []);
  });
}

test("export metadata can only come from rewritten, sanitized nodes", (t) => {
  const { main, show, share } = reader(t);
  show('<a data-original="private.md">no link</a> <a href="https://example.org" data-original="wrong.md">external</a> ' +
       '<a href="doc.md#intro" data-original="wrong.md">document</a>\n\n' +
       '<span title="shelf://image/secret.png">shelf://image/example.png</span>\n\n' +
       '<input type="text" value="old"> <form>form</form> <iframe>inert</iframe>');
  const { html, sources } = share();
  assert.deepEqual(sources, []);
  for (const container of [main, html]) {
    assert.equal(container.querySelector("a").getAttribute("href"), null);
    assert.equal(container.querySelectorAll("a")[1].getAttribute("href"), "https://example.org");
    assert.equal(container.querySelectorAll("iframe, form, input, [data-original]").length, 0);
  }
  assert.equal(html.querySelectorAll("a")[2].getAttribute("href"), "doc.md#intro");
});

test("vector graphics and formulas written as markup are left out", (t) => {
  const { show, main } = reader(t);
  show('Before\n\n<svg viewBox="0 0 1 1"><rect width="1" height="1"/></svg>\n\n<math><mi>x</mi></math>\n\nAfter ![Plan](plan.svg)');
  assert.equal(main.querySelectorAll("svg, rect, math, mi").length, 0);
  assert.match(main.textContent, /Before[\s\S]*After/);
  assert.ok(main.querySelector("img").getAttribute("src").endsWith("plan.svg"));
});

test("wide tables scroll on screen instead of splitting words", (t) => {
  const { window } = reader(t);
  const sheet = window.document.createElement("style");
  sheet.textContent = read("reader.css");
  window.document.head.append(sheet);
  const cell = [...sheet.sheet.cssRules].find(rule => rule.selectorText === "th, td");
  assert.equal(cell.style.getPropertyValue("overflow-wrap"), "break-word");
});

test("tables, code, footnotes and task checkboxes render in the shared document", (t) => {
  const { show, main, share } = reader(t);
  show("# Notes\n\n| Day | Miles |\n| --- | ---: |\n| Sat | 8 |\n\n- [x] Tent\n- [ ] Map\n\n" +
       "~~~js\nconst x = 1;\n~~~\n\nMore[^1]\n\n[^1]: Details");
  assert.equal(main.querySelector(".table th:last-child").getAttribute("align"), "right");
  assert.equal(main.querySelectorAll("input[type=checkbox]:disabled").length, 2);
  assert.equal(main.querySelectorAll("input:checked").length, 1);
  assert.ok(main.querySelector("pre .hljs-keyword"));
  assert.equal(share().html.querySelector("a.footnote-backref").getAttribute("href"), "#fnref1");
});

test("unique fragments scroll the intended heading and respect reduced motion", (t) => {
  const { window, show, main } = reader(t);
  show("# Document\n# Café\n# Café\n# Café-1\n# Café\n\n[First](#document) [Second](#caf%C3%A9-1)");
  assert.deepEqual([...main.querySelectorAll("h1")].map(h => h.id), ["document", "café", "café-1", "café-1-1", "café-2"]);
  const visits = [];
  window.HTMLElement.prototype.scrollIntoView = function (opt) { visits.push([this.tagName, this.id, opt.behavior]); };
  window.matchMedia = () => ({ matches: true });
  main.querySelectorAll("a").forEach(link => link.click());
  assert.deepEqual(visits, [["H1", "document", "instant"], ["H1", "café-1", "instant"]]);
});

test("refresh keeps reading position and new documents start at the top", (t) => {
  const { window, show, scroll } = reader(t);
  show("# A");
  window.scrollY = 234;
  show("# Updated", { stay: true, scale: 1.4 });
  assert.equal(window.document.documentElement.style.getPropertyValue("--scale"), "1.4");
  show("# B");
  assert.deepEqual(scroll, [0, 234, 0]);
});

test("broken images show their alt text, and large code blocks remain plain", (t) => {
  const { window, show, main, share } = reader(t);
  show("![Trail map](missing.png)\n\n~~~js\n" + "a".repeat(100001) + "\n~~~");
  main.querySelector("img").dispatchEvent(new window.Event("error"));
  assert.equal(main.querySelector(".missing").textContent, "Image not available: Trail map");
  assert.deepEqual(share().sources, []);
  assert.equal(main.querySelector("pre code").textContent.length, 100002);
  assert.equal(main.querySelector("pre .hljs"), null);
});

test("printing omits private link routes and restores the interactive page", (t) => {
  const { window, show, main, share } = reader(t);
  show("[Next](day2.md) [Web](https://example.org/) [Introduction](#intro)");
  const [file, web, anchor] = main.querySelectorAll("a");
  const internal = file.getAttribute("href");
  window.dispatchEvent(new window.Event("beforeprint"));
  window.dispatchEvent(new window.Event("beforeprint"));
  assert.equal(file.getAttribute("href"), null);
  assert.equal(file.textContent, "Next");
  assert.equal(web.getAttribute("href"), "https://example.org/");
  assert.equal(anchor.getAttribute("href"), "#intro");
  assert.equal(share().html.querySelector("a").getAttribute("href"), "day2.md");
  window.dispatchEvent(new window.Event("afterprint"));
  assert.equal(file.getAttribute("href"), internal);
});

// Copyright (c) 2026 Cloudflare, Inc.
// Licensed under the Apache 2.0 license found in the LICENSE file or at:
// https://opensource.org/licenses/Apache-2.0

// CDP smoke test against a running Kitesurf engine.
//
//   mise run smoke            # KITESURF_PORT from mise.toml, i.e. the source build on 8800
//   PORT=8799 mise run smoke  # the prebuilt container
//
// Kitesurf speaks the Chrome DevTools Protocol, so puppeteer-core can drive
// it without a browser binary. The engine is expected at
// ws://127.0.0.1:<PORT>/devtools/browser.
import fs from "node:fs";
import path from "node:path";
import puppeteer from "puppeteer-core";

const PORT = process.env.PORT ?? process.env.KITESURF_PORT ?? "8799";
const OUT = process.env.OUT ?? "artifacts/screenshots";

const TARGETS = [
  { name: "example", url: "https://example.com/" },
  { name: "news-ycombinator", url: "https://news.ycombinator.com/" },
  { name: "todomvc-react", url: "https://todomvc.com/examples/react/dist/", settle: 1500 },
];

const endpoint = `ws://127.0.0.1:${PORT}/devtools/browser`;
const browser = await puppeteer.connect({
  browserWSEndpoint: endpoint,
  defaultViewport: { width: 1280, height: 800 },
});

fs.mkdirSync(OUT, { recursive: true });
const results = [];

for (const target of TARGETS) {
  const page = await browser.newPage();
  const started = Date.now();
  try {
    const response = await page.goto(target.url, { waitUntil: "domcontentloaded", timeout: 45000 });
    if (target.settle) await new Promise((resolve) => setTimeout(resolve, target.settle));
    const title = await page.title();
    const text = (await page.evaluate(() => document.body ? document.body.innerText : "")).replace(/\s+/g, " ").trim();
    const shot = path.join(OUT, `${target.name}.png`);
    await page.screenshot({ path: shot });
    results.push({
      name: target.name,
      url: target.url,
      status: response ? response.status() : null,
      title,
      ms: Date.now() - started,
      textChars: text.length,
      textHead: text.slice(0, 160),
      shot,
      ok: true,
    });
  } catch (error) {
    results.push({ name: target.name, url: target.url, ok: false, error: String(error?.message ?? error) });
  } finally {
    await page.close().catch(() => {});
  }
}

await browser.disconnect();

const summary = { endpoint, port: PORT, results };
fs.writeFileSync(path.join(OUT, "smoke-results.json"), JSON.stringify(summary, null, 2));
console.log(JSON.stringify(summary, null, 2));

const failed = results.filter((result) => !result.ok);
process.exit(failed.length === 0 ? 0 : 1);

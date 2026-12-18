"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const source = fs.readFileSync("Safari/Extension/popup.js", "utf8");
const pattern = "https://example.test/*";
const other = "https://other.test/*";

async function popup({url = "https://example.test/files", allowed = false, enable = true, sites = [other]} = {}) {
  let injected = 0, requested = 0, click;
  const els = Object.fromEntries(["auto", "site", "check", "label", "status"].map(id => [id, {
    hidden: id === "check", disabled: id === "auto", textContent: "", attrs: {},
    setAttribute: function(key, value) { this.attrs[key] = value; },
    addEventListener: (event, fn) => { assert.equal(event, "click"); click = fn; },
  }]));
  const browser = {
    tabs: {query: async () => [{id: 1, url}]},
    storage: {local: {
      get: async () => ({autoSites: [...sites]}),
      set: async data => { sites = [...data.autoSites]; },
    }},
    permissions: {
      contains: async ({origins}) => { assert.equal(origins[0], pattern); return allowed; },
      request: async () => { requested++; return (allowed = enable); },
      remove: async () => { allowed = false; return true; },
    },
    runtime: {sendMessage: async ({type, enabled}) => {
      assert.equal(type, "set-site");
      sites = enabled ? [...new Set([...sites, pattern])] : sites.filter(site => site !== pattern);
      return {ok: true};
    }},
    scripting: {registerContentScripts: () => {}, executeScript: async () => { injected++; }},
  };
  const document = {getElementById: id => els[id]};
  await vm.runInNewContext(source, {URL, browser, document});
  return {els, click, values: () => ({requested, injected, sites})};
}

(async () => {
  let result = await popup();
  assert.equal(result.els.site.textContent, "example.test");
  assert.equal(result.els.auto.attrs["aria-pressed"], "false");
  assert.equal(result.els.check.hidden, true);
  await result.click();
  assert.equal(result.els.auto.attrs["aria-pressed"], "true");
  assert.equal(result.els.check.hidden, false);
  assert.equal(result.els.status.textContent, "");
  assert.deepEqual(result.values(), {requested: 1, injected: 1, sites: [other, pattern]});
  await result.click();
  assert.equal(result.els.check.hidden, true);
  assert.equal(result.els.auto.attrs["aria-pressed"], "false");
  assert.deepEqual(result.values().sites, [other]);
  await result.click();
  assert.equal(result.els.check.hidden, false);
  assert.equal(result.values().requested, 2);

  result = await popup({allowed: true, sites: [pattern, other]});
  assert.equal(result.els.check.hidden, false);
  result = await popup({enable: false});
  await result.click();
  assert.equal(result.els.check.hidden, true);
  assert.match(result.els.status.textContent, /website settings/);
  assert.equal(result.values().injected, 0);
  result = await popup({url: "about:blank"});
  assert.equal(result.els.auto.hidden, true);
  console.log("Safari popup checks passed");
})().catch(error => { console.error(error); process.exitCode = 1; });

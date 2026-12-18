"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
(async () => {
  let onMessage, onClick, sites = [], registered = [], requests = [];
  const injected = [], sent = [];
  const urls = new Map([[1, "https://one.test/files"], [2, "https://two.test/"]]);
  const grants = new Set();
  const idle = {addListener() {}};
  const browser = {
    storage: {local: {
      get: async () => ({autoSites: [...sites]}),
      set: async settings => { await new Promise(setImmediate); sites = [...settings.autoSites]; },
    }},
    tabs: {get: async id => ({id, url: urls.get(id)})},
    scripting: {
      getRegisteredContentScripts: async () => registered,
      unregisterContentScripts: async () => { registered = []; },
      registerContentScripts: async scripts => { registered = scripts; },
      executeScript: async ({target}) => { injected.push(target.tabId); },
    },
    permissions: {
      contains: async ({origins}) => origins.every(site => grants.has(site)),
      request: async ({origins}) => {
        requests.push(...origins);
        for (const site of origins) grants.add(site);
        return true;
      },
      onRemoved: idle, onAdded: idle,
    },
    contextMenus: { onClicked: {addListener: fn => { onClick = fn; }} },
    runtime: {
      sendNativeMessage: async (_, message) => { sent.push(message); return {accepted:true}; },
      onStartup: idle, onInstalled: idle,
      getURL: () => "safari-web-extension://test/",
      onMessage: {addListener: fn => { onMessage = fn; }},
    },
  };
  vm.runInNewContext(fs.readFileSync("Safari/Extension/background.js", "utf8"), {browser, URL, setTimeout: (fn, ms) => setTimeout(fn, ms).unref()});
  const sender = {url: "safari-web-extension://test/popup.html"};
  const set = (tabId, pattern, enabled) => onMessage({type: "set-site", tabId, pattern, enabled}, sender);
  const one = "https://one.test/*", two = "https://two.test/*";
  await Promise.all([set(1, one, true), set(2, two, true)]);
  assert.deepEqual(sites.sort(), [one,two]);
  assert.deepEqual(injected, []);
  await onClick({menuItemId:"toreo-enable-site", pageUrl:urls.get(1)}, {id:1, url:urls.get(1)});
  assert.deepEqual(requests,[one]);
  assert.ok(injected.includes(1));
  assert.equal(registered[0].matches[0],one);
  const msg = {type:"auto", id:"a412307a-cb72-4e0b-8d31-fc0b035573de", url:"https://files.test/download?file=a.zip&sig=a%2Bb#fragment"};
  const from = {url:urls.get(1)};
  const results = await Promise.all([onMessage(msg,from),onMessage(msg,from)]);
  assert.ok(results.every(r => r.accepted));
  assert.equal(sent.length,1);
  assert.equal(sent[0].url,msg.url.split("#")[0]);
  assert.equal((await onMessage(msg,{url:urls.get(2)})).accepted,false);
  assert.equal(sent.length,1);
  for (const url of ["https://drive.google.com/drive/u/0/folders/id","https://www.dropbox.com/scl/fo/id/share"]) {
    assert.equal((await onMessage({...msg,url,id:url},from)).accepted,false);
  }
  assert.equal(sent.length,1);
  console.log("PASS folder links stay in Safari");
  console.log("PASS signed query reaches native once, fragment removed, site without permission rejected");
  await Promise.all([set(1, one, false), set(2, two, true)]);
  assert.deepEqual(sites, [two]);
  assert.equal(registered.length, 0);
  assert.equal((await set(1, two, true)).ok, false);
  console.log("PASS concurrent website choices persist; context menu requests permission for that site; disabling unregisters capture");
})().catch(error => { console.error(error); process.exitCode = 1; });

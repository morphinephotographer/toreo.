const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const { webcrypto } = require("node:crypto");
(async () => {
  const callbacks = [];
  const replays = [];
  const native = [];
  let reply, storageChanged;
  class Anchor {
    constructor(href = "", attrs = {}) { this.href = href; this.attrs = attrs; }
    getAttribute(k) { return this.attrs[k] ?? null; }
    hasAttribute(k) { return k in this.attrs; }
    click() { replays.push(this.href); }
    remove() {}
  }
  const ctx = vm.createContext({ URL, location:new URL("https://site.test/page"), HTMLAnchorElement:Anchor, crypto:webcrypto,
    addEventListener: (_, callback) => callbacks.push(callback),
    document:{createElement: () => new Anchor(), documentElement:{append(){}}},
    browser:{storage:{
      local:{get:async () => ({autoSites:["https://site.test/*"]})},
      onChanged:{addListener: callback => { storageChanged = callback; }}
    }, runtime:{sendMessage: msg => { native.push(msg); return new Promise(resolve => { reply = resolve; }); }}}
  });
  const capture = fs.readFileSync("Safari/Extension/capture.js", "utf8");
  vm.runInContext(capture, ctx);
  vm.runInContext(capture, ctx);
  assert.equal(callbacks.length, 1);
  await new Promise(setImmediate);
  let prevented = 0;
  const click = (link, fields = {}) => callbacks[0]({isTrusted:true, button:0,
    composedPath:()=>[link], preventDefault:()=>{prevented++;}, ...fields});
  click(new Anchor("https://site.test/page", {href:"/page"}));
  click(new Anchor("blob:https://site.test/123", {href:"blob:x", download:"x"}));
  click(new Anchor("https://site.test/a.zip", {href:"/a.zip"}), {metaKey:true});
  click(new Anchor("https://site.test/a.zip", {href:"/a.zip"}), {defaultPrevented:true});
  assert.equal(prevented, 0);
  const zip = new Anchor("https://site.test/a.zip", {href:"/a.zip"});
  click(zip);
  click(zip);
  assert.equal(native.length, 1);
  reply({accepted:true});
  await new Promise(setImmediate);
  assert.equal(replays.length, 0);
  click(zip);
  reply({accepted:false});
  await new Promise(setImmediate);
  assert.deepEqual(replays, ["https://site.test/a.zip"]);
  const before = prevented;
  storageChanged({autoSites:{newValue:[]}}, "local");
  click(zip);
  assert.equal(native.length, 2);
  assert.equal(prevented, before);
  storageChanged({autoSites:{newValue:["https://site.test/*"]}}, "local");
  click(zip);
  assert.equal(native.length, 3);
  reply({accepted:true});
  await new Promise(setImmediate);
  const handlers = [];
  const mf = vm.createContext({URL, location:new URL("https://www.mediafire.com/file/test/example.dmg/file?action=check"),
    HTMLAnchorElement:Anchor, crypto:webcrypto, addEventListener:(_,fn)=>handlers.push(fn),
    browser:{storage:{local:{get:async()=>({autoSites:["https://www.mediafire.com/*"]})},
      onChanged:{addListener(){}}}, runtime:ctx.browser.runtime}});
  vm.runInContext(capture,mf);
  await new Promise(setImmediate);
  let stopped=0;
  const direct = new Anchor("https://download123.mediafire.com/test/example.dmg?test=1",{href:"test"});
  direct.target="_blank";
  const simulate=(anchor,fields={})=>handlers[0]({isTrusted:true,button:0,composedPath:()=>[anchor],
    preventDefault(){},stopImmediatePropagation(){stopped++},...fields});
  simulate(direct,{metaKey:true});
  simulate(new Anchor(mf.location.href,{href:"page"}));
  assert.equal(stopped,0);
  simulate(direct);
  assert.equal(stopped,1);
  assert.equal(native.length,4);
  assert.equal(native.at(-1).url,direct.href);
  reply({accepted:true});
  await new Promise(setImmediate);
  const token = new Anchor("https://download42.mediafire.com/opaque",{href:"opaque"});
  token.id = "downloadButton";
  token.target = "_blank";
  simulate(token);
  assert.equal(native.length,5);
  assert.equal(native.at(-1).url, token.href);
  reply({accepted:true});
  await new Promise(setImmediate);
  simulate(Object.assign(new Anchor("https://download42.mediafire.com.fake.test/opaque",{href:"opaque"}),{id:"downloadButton"}));
  assert.equal(native.length,5);
  console.log("PASS opaque MediaFire button and domain boundary");
  for (const href of [
    "https://site.test/download?filename=a%20b.zip&sig=a%2Bb",
    "https://site.test/export.php?file=recording.mp3",
    "https://site.test/id?download=archive.7z",
    "https://site.test/id?response-content-disposition=attachment%3B%20filename%3Dx",
    "https://site.test/a%2Emp3",
    "https://github.com/team/repo/releases/latest/download/tool",
    "https://www.dropbox.com/scl/fi/key/item?dl=1"
  ]) {
    const count = native.length;
    click(new Anchor(href,{href}));
    assert.equal(native.length,count+1,href);
    assert.equal(native.at(-1).url,href);
    reply({accepted:true});
    await new Promise(setImmediate);
  }
  console.log("PASS signed URLs, encoded paths, attachments, exports, releases and Dropbox");
  const count = native.length;
  for (const href of ["https://site.test/page?file=a.zip","https://site.test/download?file=https://other.test/a.zip",
      "https://site.test/?download=1","https://www.dropbox.com/scl/fi/key/file.zip?dl=0",
      "https://github.com/team/repo/blob/main/report.pdf","https://site.test/?response-content-disposition=inline"]) {
    click(new Anchor(href,{href}));
  }
  click(zip,{cancelable:false});
  assert.equal(native.length,count);
  console.log("PASS preview pages, ambiguous parameters and noncancelable clicks untouched");
  console.log("PASS MediaFire direct download before page handler, new tab, landing page ignored");
  console.log("PASS normal/modified clicks untouched; no duplicate handoff; one browser fallback; toggle off/on without page reload");
})().catch(err => { console.error(err); process.exitCode = 1; });

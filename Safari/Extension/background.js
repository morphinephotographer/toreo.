"use strict";
const api = globalThis.browser;
const app = "local.rill.torrent";
const menu = "toreo-download";
const registrations = new Map();
let reconcileQueue = Promise.resolve();
let siteWrites = Promise.resolve();
let menuWrites = Promise.resolve();
function setSite(pattern, enabled) {
  const update = siteWrites.then(async () => {
    const sites = new Set((await api.storage.local.get("autoSites")).autoSites || []);
    if (enabled) sites.add(pattern);
    else sites.delete(pattern);
    await api.storage.local.set({autoSites: [...sites]});
  });
  siteWrites = update.catch(() => {});
  return update;
}
async function injectIfEnabled(pattern, tabId) {
  const sites = (await api.storage.local.get("autoSites")).autoSites || [];
  if (sites.includes(pattern) && await api.permissions.contains({origins: [pattern]})) {
    const current = await api.tabs.get(tabId).catch(() => null);
    if (sitePattern(current?.url) === pattern) {
      await api.scripting.executeScript({target: {tabId}, files: ["capture.js"]}).catch(() => {});
    }
  }
}
async function applySite(pattern, enabled, tabId) {
  await setSite(pattern, enabled);
  await scheduleReconcile();
  if (enabled) await injectIfEnabled(pattern, tabId);
}
function scheduleReconcile() {
  const update = reconcileQueue.then(reconcile);
  reconcileQueue = update.catch(() => {});
  return update;
}
function sitePattern(raw) {
  try {
    const url = new URL(raw);
    if (!["https:", "http:"].includes(url.protocol) || !url.hostname) return null;
    return url.protocol + "//" + url.hostname + "/*";
  } catch { return null; }
}
async function reconcile() {
  const settings = (await api.storage.local.get("autoSites")).autoSites || [];
  const matches = [];
  for (const site of settings) {
    if (await api.permissions.contains({origins:[site]})) matches.push(site);
  }
  if (!api.scripting.registerContentScripts) return;
  const old = await api.scripting.getRegisteredContentScripts({ids: ["toreo-capture"]});
  if (old.length) await api.scripting.unregisterContentScripts({ids: ["toreo-capture"]});
  if (matches.length) await api.scripting.registerContentScripts([{
    id: "toreo-capture", js: ["capture.js"], matches, allFrames: false, runAt: "document_idle"
  }]);
}
async function send(raw, id) {
  try {
    const u = new URL(raw);
    if (!["https:", "http:"].includes(u.protocol) || u.username || u.password || raw.length > 8192) {
      return {accepted: false, reason: "Not a direct HTTP(S) link."};
    }
    if (u.protocol === "https:" && !u.port &&
        ((u.hostname === "drive.google.com" && /^\/drive\/(?:u\/[0-9]+\/)?folders\//.test(u.pathname)) ||
         (/^(?:www\.)?dropbox\.com$/.test(u.hostname) && /^\/(?:scl\/fo|sh)\//.test(u.pathname)))) {
      return {accepted: false, reason: "Choose a single file."};
    }
    u.hash = "";
    return await api.runtime.sendNativeMessage(app, {url: u.href, id});
  } catch {
    return {accepted: false, reason: "Toreo did not accept the link."};
  }
}
function ensureMenu() {
  menuWrites = menuWrites.then(() => api.contextMenus.removeAll()).then(() => {
    api.contextMenus.create({id: menu, title: "Download with Toreo", contexts: ["link"]});
    api.contextMenus.create({id: "toreo-enable-site", title: "Enable automatic downloads for this site", contexts: ["page", "link"]});
  }).catch(() => {});
}
api.runtime.onInstalled.addListener(() => { ensureMenu(); scheduleReconcile().catch(() => {}); });
api.runtime.onStartup.addListener(() => { ensureMenu(); scheduleReconcile().catch(() => {}); });
api.permissions.onRemoved?.addListener(() => { scheduleReconcile().catch(() => {}); });
api.permissions.onAdded?.addListener(() => { scheduleReconcile().catch(() => {}); });
api.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId === "toreo-enable-site") {
    const pattern = sitePattern(info.pageUrl || tab?.url);
    if (!pattern || tab?.id == null) return;
    // Safari requires the request to start inside the user's menu gesture.
    const request = api.permissions.request({origins: [pattern]});
    await Promise.allSettled([request, applySite(pattern, true, tab.id)]);
    await scheduleReconcile();
    await injectIfEnabled(pattern, tab.id);
    return;
  }
  if (info.menuItemId === menu && info.linkUrl) {
    const r = await send(info.linkUrl, crypto.randomUUID());
    if (r?.accepted !== true && sitePattern(info.linkUrl)) await api.tabs.create({url: info.linkUrl});
  }
});
api.runtime.onMessage.addListener((msg, sender) => {
  if (msg?.type === "auto") return (async () => {
    const pattern = sitePattern(sender.url || sender.tab?.url);
    const settings = (await api.storage.local.get("autoSites")).autoSites || [];
    if (!pattern || !settings.includes(pattern) || !(await api.permissions.contains({origins: [pattern]}))) return {accepted:false};
    // A retry of the same message must return the same in-flight handoff.
    if (typeof msg.id !== "string") return {accepted:false};
    if (!registrations.has(msg.id)) {
      registrations.set(msg.id, send(msg.url, msg.id));
      setTimeout(() => registrations.delete(msg.id), 60_000);
    }
    return registrations.get(msg.id);
  })();
  if (sender.url?.startsWith(api.runtime.getURL(""))) {
    if (msg?.type === "set-site" && typeof msg.enabled === "boolean") return (async () => {
      const tab = await api.tabs.get(msg.tabId);
      const pattern = sitePattern(tab.url);
      if (!pattern || msg.pattern !== pattern) return {ok: false};
      await applySite(pattern, msg.enabled, msg.tabId);
      return {ok: true};
    })();
  }
  return undefined;
});

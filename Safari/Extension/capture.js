"use strict";
(() => {
  const marker = "__toreoDirectDownloadV1";
  if (globalThis[marker]) return;
  globalThis[marker] = true;
  const pending = new WeakSet();
  const pattern = location.protocol + "//" + location.hostname + "/*";
  let enabled = false;
  let changed = false;
  const applies = sites => Array.isArray(sites) && sites.includes(pattern);
  browser.storage.onChanged.addListener((changes, area) => {
    if (area === "local" && changes.autoSites) {
      changed = true;
      enabled = applies(changes.autoSites.newValue);
    }
  });
  browser.storage.local.get("autoSites").then(({autoSites}) => {
    if (!changed) enabled = applies(autoSites);
  }).catch(() => {});
  const extensions = /\.(?:zip|zst|tbz2|txz|7z|rar|tar|gz|tgz|bz2|xz|dmg|pkg|iso|pdf|epub|docx?|xlsx?|pptx?|csv|mp3|m4a|aac|ogg|opus|aiff?|webm|m4v|avi|mp4|mov|mkv|wav|flac|psd|psb|exr|tif|tiff|raw|dng|rw2|raf|cr[23]|nef)$/i;
  const mediafire = /^(?:www\.)?mediafire\.com$/i.test(location.hostname);
  function filePath(url) {
    const name = url.pathname.split("/").pop();
    try { return extensions.test(decodeURIComponent(name)); }
    catch { return extensions.test(name); }
  }
  function explicitDownload(url) {
    const params = url.searchParams;
    const disposition = params.get("response-content-disposition");
    if (/^\s*attachment(?:\s*;|$)/i.test(disposition || "")) return true;
    const value = params.get("download");
    if (value && extensions.test(value) && !/[\\/:]/.test(value)) return true;
    if (/^(?:www\.)?dropbox\.com$/i.test(url.hostname) && /^\/s(?:cl\/fi)?\//.test(url.pathname))
      return params.get("dl") === "1";
    if (url.hostname === "github.com" && /^\/[^/]+\/[^/]+\/releases\/(?:download\/[^/]+|latest\/download)\/[^/]+$/.test(url.pathname))
      return true;
    if (!/\/(?:download|export)(?:\.[a-z]+)?\/?$/i.test(url.pathname) &&
        !/^(?:1|true)$/i.test(value || "")) return false;
    return ["filename", "file", "name"].some(key => {
      const name = params.get(key);
      return name && !/[\\/:]/.test(name) && extensions.test(name);
    });
  }
  function capture(event, early = false) {
    if (!enabled || !event.isTrusted || event.defaultPrevented || event.button !== 0 ||
        event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    const link = event.composedPath().find(x => x instanceof HTMLAnchorElement);
    if (!link || !link.hasAttribute("href") || link.hasAttribute("ping")) return;
    let url;
    try { url = new URL(link.href); } catch { return; }
    if (!["https:", "http:"].includes(url.protocol) || url.username || url.password ||
        url.href.length > 8192 || event.cancelable === false) return;
    const file = filePath(url);
    const direct = mediafire && url.protocol === "https:" &&
      /^download[0-9]*\.mediafire\.com$/i.test(url.hostname) &&
      (link.id === "downloadButton" || file);
    if (early && !direct) return;
    if (link.target && link.target !== "_self" && link.target !== "_blank") return;
    if (!direct && !link.hasAttribute("download") && !explicitDownload(url)) {
      if (!file || link.target === "_blank") return;
      if (/^(?:www\.)?dropbox\.com$/i.test(url.hostname) ||
          (url.hostname === "github.com" && /^\/[^/]+\/[^/]+\/blob\//.test(url.pathname))) return;
    }
    if (early) event.stopImmediatePropagation();
    // Ask only once on repeated clicks while Safari is waiting for the native handler.
    event.preventDefault();
    if (pending.has(link)) return;
    pending.add(link);
    const original = url.href;
    const downloadName = link.getAttribute("download");
    const target = link.target;
    const policy = link.getAttribute("referrerpolicy");
    const rel = link.getAttribute("rel");
    function fallback() {
      // Recreate only the native link action; do not run the site's click handler twice.
      const next = document.createElement("a");
      next.href = original;
      if (target) next.target = target;
      next.rel = [rel, target === "_blank" ? "noopener" : ""].filter(Boolean).join(" ");
      if (downloadName !== null) next.setAttribute("download", downloadName);
      if (policy) next.setAttribute("referrerpolicy", policy);
      next.hidden = true;
      document.documentElement.append(next);
      next.click();
      next.remove();
    }
    (async () => {
      let accepted = false;
      try {
        const reply = await browser.runtime.sendMessage({type:"auto", url:original, id:crypto.randomUUID()});
        accepted = reply?.accepted === true;
      } catch { /* Safari fallback */ }
      pending.delete(link);
      if (!accepted) fallback();
    })();
  }
  // Bubble at the top after page listeners: respect downloads that the site handles itself.
  if (mediafire) addEventListener("click", event => capture(event, true), true);
  addEventListener("click", event => capture(event));
})();

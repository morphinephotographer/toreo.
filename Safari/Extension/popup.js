"use strict";
(async () => {
  const button = document.getElementById("auto");
  const site = document.getElementById("site");
  const check = document.getElementById("check");
  const label = document.getElementById("label");
  const status = document.getElementById("status");
  const [tab] = await browser.tabs.query({active: true, currentWindow: true});
  let url;
  try { url = new URL(tab?.url); } catch {}
  if (!url || !["https:", "http:"].includes(url.protocol) || tab?.id == null || !browser.scripting?.registerContentScripts) {
    button.hidden = true;
    status.textContent = "Auto-downloads are available on websites only.";
    return;
  }
  const pattern = url.protocol + "//" + url.hostname + "/*";
  site.textContent = url.hostname;
  site.title = url.hostname;
  let optedIn = ((await browser.storage.local.get("autoSites")).autoSites || []).includes(pattern);
  let granted = await browser.permissions.contains({origins: [pattern]});

  function render() {
    const enabled = optedIn && granted;
    label.textContent = enabled ? "Auto-downloads on" : "Allow on this site";
    button.setAttribute("aria-pressed", String(enabled));
    button.title = enabled ? "Turn off automatic downloads on this site" : "Allow automatic downloads on this site";
    check.hidden = !enabled;
  }

  render();
  button.disabled = false;
  button.addEventListener("click", async () => {
    button.disabled = true;
    status.textContent = "";
    try {
      const enable = !(optedIn && granted);
      // Send the explicit choice to the background page before Safari can close
      // this popup. Only the background page writes autoSites.
      const save = browser.runtime.sendMessage({type: "set-site", enabled: enable, pattern, tabId: tab.id});
      const request = enable && !granted ? browser.permissions.request({origins: [pattern]}) : null;
      const [saved] = await Promise.allSettled([save, request]);
      if (saved.status !== "fulfilled" || saved.value?.ok !== true) throw new Error("Site setting not saved");
      if (!enable) {
        await browser.permissions.remove({origins: [pattern]});
      } else if (await browser.permissions.contains({origins: [pattern]})) {
        await browser.scripting.executeScript({target: {tabId: tab.id}, files: ["capture.js"]}).catch(() => {});
      }
    } catch {
      status.textContent = "Couldn’t update auto-downloads. Try again.";
    } finally {
      try {
        optedIn = ((await browser.storage.local.get("autoSites")).autoSites || []).includes(pattern);
        granted = await browser.permissions.contains({origins: [pattern]});
        if (optedIn && !granted && !status.textContent) {
          status.textContent = "Allow this site for Toreo in Safari’s website settings.";
        }
      } catch {
        optedIn = granted = false;
        status.textContent = "Couldn’t read Safari settings. Reopen Toreo to retry.";
      }
      render();
      button.disabled = false;
    }
  });
})().catch(() => {
  document.getElementById("auto").hidden = true;
  document.getElementById("status").textContent = "Couldn’t read Safari settings. Reopen Toreo to retry.";
});

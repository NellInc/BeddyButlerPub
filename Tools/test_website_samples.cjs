"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const HTMLMediaElement = {
  NETWORK_EMPTY: 0,
  NETWORK_IDLE: 1,
  NETWORK_LOADING: 2,
  NETWORK_NO_SOURCE: 3
};
const statuses = new Map();
const progresses = new Map();
const retries = new Map();
const toggles = new Map();
const players = ["shy", "insistent", "zombie"].map(name => {
  const id = `sample-${name}`;
  statuses.set(`${id}-status`, { textContent: "" });
  progresses.set(`${id}-progress`, { hidden: true, value: 0, max: 100 });
  toggles.set(`${id}-toggle`, { hidden: true, textContent: "Hear sample", attributes: {}, handlers: {},
    focus() { document.activeElement = this; },
    setAttribute(k, v) { this.attributes[k] = v; },
    addEventListener(k, f) { this.handlers[k] = f; }
  });
  retries.set(id, { hidden: true, handlers: {}, addEventListener(k, f) { this.handlers[k] = f; } });
  return { id, error: null, networkState: HTMLMediaElement.NETWORK_IDLE, loadCalls: 0, ended: false, paused: true, currentTime: 0, duration: 8, handlers: {},
    addEventListener(k, f) { const prior = this.handlers[k]; this.handlers[k] = () => { prior?.(); f(); }; },
    // Browser order: pause() fires "pause", then rejects a still-pending play() with AbortError.
    pause() {
      this.paused = true; this.handlers.pause?.();
      const pending = this.pending; this.pending = null;
      pending?.reject(Object.assign(new Error("The play() request was interrupted by a call to pause()."), { name: "AbortError" }));
    },
    load() { this.loadCalls += 1; this.error = null; this.networkState = HTMLMediaElement.NETWORK_IDLE; },
    play() {
      this.paused = false; this.handlers.play();
      return new Promise((resolve, reject) => {
        const entry = { reject };
        this.pending = entry;
        queueMicrotask(() => { if (this.pending === entry) { this.pending = null; this.handlers.playing?.(); resolve(); } });
      });
    }
  };
});
const docHandlers = {}, winHandlers = {};
const document = {
  hidden: false,
  activeElement: null,
  querySelectorAll: () => players,
  getElementById: id => statuses.get(id) || progresses.get(id) || toggles.get(id),
  querySelector: selector => retries.get(selector.match(/data-player="([^"]+)"/)[1]),
  addEventListener(k, f) { docHandlers[k] = f; }
};
vm.runInNewContext(fs.readFileSync(path.join(__dirname,"../Website/assets/samples.js"), "utf8"), {
  document, window: { addEventListener(k,f) { winHandlers[k] = f; } }, HTMLMediaElement
});
const settle = async () => { for (let i = 0; i < 4; i++) await Promise.resolve(); };
const quiet = id => statuses.get(`${id}-status`).textContent === "" && retries.get(id).hidden;
(async () => {
  assert.ok(players.every(p => p.paused && p.volume === 0.85));
  assert.ok(players.every(p => p.hidden));
  assert.ok([...toggles.values()].every(t => !t.hidden && t.attributes["data-playing"] === "false"));
  const shyToggle = toggles.get("sample-shy-toggle");
  shyToggle.handlers.click();
  assert.equal(players[0].paused, false);
  assert.equal(progresses.get("sample-shy-progress").hidden, false);
  players[0].currentTime = 4;
  players[0].handlers.timeupdate();
  assert.equal(progresses.get("sample-shy-progress").value, 50);
  assert.equal(shyToggle.textContent, "Pause sample");
  assert.equal(shyToggle.attributes["aria-label"], "Pause sample, Shy");
  assert.equal(shyToggle.attributes["data-playing"], "true");
  shyToggle.handlers.click();
  assert.equal(players[0].paused, true);
  assert.equal(shyToggle.textContent, "Hear sample");
  assert.equal(shyToggle.attributes["data-playing"], "false");
  shyToggle.handlers.click();
  players[0].currentTime = 4.2;
  toggles.get("sample-insistent-toggle").handlers.click();
  assert.equal(players[0].currentTime, 0);
  assert.equal(progresses.get("sample-shy-progress").hidden, true);
  assert.equal(progresses.get("sample-shy-progress").value, 0);
  assert.equal(progresses.get("sample-insistent-progress").hidden, false);
  assert.equal(shyToggle.attributes["aria-label"], "Hear sample, Shy");
  assert.equal(toggles.get("sample-insistent-toggle").attributes["aria-label"], "Pause sample, Insistent");
  assert.ok(players[0].paused && !players[1].paused && players[2].paused);
  players[1].currentTime = 3.1;
  players[1].ended = true;
  players[1].handlers.ended();
  assert.equal(players[1].currentTime, 0);
  assert.equal(progresses.get("sample-insistent-progress").hidden, true);
  assert.equal(progresses.get("sample-insistent-progress").value, 0);
  assert.equal(toggles.get("sample-insistent-toggle").attributes["data-playing"], "false");
  players[1].ended = false;
  // Switching samples and double-toggling while play() is still pending is not a failure.
  await settle();
  assert.ok(quiet("sample-shy") && quiet("sample-insistent"));
  toggles.get("sample-insistent-toggle").handlers.click();
  shyToggle.handlers.click();
  toggles.get("sample-zombie-toggle").handlers.click();
  await settle();
  assert.ok(players[0].paused && players[1].paused && !players[2].paused);
  assert.ok(players.every(p => quiet(p.id)));
  toggles.get("sample-zombie-toggle").handlers.click();
  toggles.get("sample-zombie-toggle").handlers.click();
  toggles.get("sample-zombie-toggle").handlers.click();
  await settle();
  assert.ok(players[2].paused && quiet("sample-zombie"));
  retries.get("sample-shy").handlers.click();
  winHandlers.pagehide();
  await settle();
  assert.ok(players.every(p => p.paused && quiet(p.id)));
  players[1].error = { code: 4 }; players[1].networkState = HTMLMediaElement.NETWORK_NO_SOURCE; players[1].handlers.error();
  assert.match(statuses.get("sample-insistent-status").textContent, /could not play/);
  assert.equal(retries.get("sample-insistent").hidden, false);
  document.activeElement = retries.get("sample-insistent");
  retries.get("sample-insistent").handlers.click();
  assert.equal(retries.get("sample-insistent").hidden, true);
  assert.equal(document.activeElement, toggles.get("sample-insistent-toggle"), "focus moves off the hidden retry button");
  // Clicking the primary "Hear sample" toggle after a transient failure reloads and recovers cleanly.
  players[0].pause();
  players[0].error = { code: 4 }; players[0].networkState = HTMLMediaElement.NETWORK_NO_SOURCE; players[0].handlers.error();
  assert.match(statuses.get("sample-shy-status").textContent, /could not play/);
  assert.equal(retries.get("sample-shy").hidden, false);
  const priorShyLoads = players[0].loadCalls;
  shyToggle.handlers.click();
  assert.equal(statuses.get("sample-shy-status").textContent, "Loading sample…");
  await settle();
  assert.equal(players[0].loadCalls, priorShyLoads + 1, "primary toggle must call load() after sample.error");
  assert.equal(players[0].error, null);
  assert.equal(players[0].paused, false);
  assert.equal(retries.get("sample-shy").hidden, true);
  assert.equal(statuses.get("sample-shy-status").textContent, "");
  // Primary toggle also reloads when networkState === NETWORK_NO_SOURCE even if error is null.
  shyToggle.handlers.click();
  players[0].networkState = HTMLMediaElement.NETWORK_NO_SOURCE;
  const loadsBeforeNoSource = players[0].loadCalls;
  shyToggle.handlers.click();
  await settle();
  assert.equal(players[0].loadCalls, loadsBeforeNoSource + 1, "primary toggle must call load() on NETWORK_NO_SOURCE");
  assert.equal(players[0].paused, false);
  document.hidden = true; docHandlers.visibilitychange();
  assert.ok(players.every(p => p.paused));
  await players[0].play(); winHandlers.pagehide();
  assert.ok(players.every(p => p.paused));
  players[2].play = () => {
    players[2].paused = false;
    players[2].handlers.play();
    return Promise.reject(new Error("unsupported format"));
  };
  toggles.get("sample-zombie-toggle").handlers.click();
  await settle();
  assert.equal(players[2].paused, true);
  assert.equal(toggles.get("sample-zombie-toggle").attributes["data-playing"], "false");
  assert.equal(toggles.get("sample-zombie-toggle").textContent, "Hear sample");
  assert.match(statuses.get("sample-zombie-status").textContent, /could not play/);
  assert.equal(retries.get("sample-zombie").hidden, false);
  console.log("Audio controller passed: custom button wiring and labels, no autoplay, exclusive playback, errors, retry/rejection, no false error on pause/switch while loading, hidden-tab and page-exit pause.");
})().catch(error => { console.error(error); process.exitCode = 1; });

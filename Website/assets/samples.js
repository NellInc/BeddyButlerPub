"use strict";
// Original audio stays local to this site; playback always requires a user action.
const samples = [...document.querySelectorAll("audio")];
const NETWORK_NO_SOURCE = typeof HTMLMediaElement !== "undefined" ? HTMLMediaElement.NETWORK_NO_SOURCE : 3;
for (const sample of samples) {
  const status = document.getElementById(`${sample.id}-status`);
  const progress = document.getElementById(`${sample.id}-progress`);
  const retry = document.querySelector(`[data-player="${sample.id}"]`);
  const say = message => { if (status) status.textContent = message; };
  const resetProgress = () => {
    if (!progress) return;
    progress.value = 0;
    progress.hidden = true;
  };
  const syncProgress = () => {
    if (!progress) return;
    const duration = sample.duration;
    if (typeof duration === "number" && Number.isFinite(duration) && duration > 0) {
      const ratio = Math.max(0, Math.min(1, (sample.currentTime || 0) / duration));
      progress.value = Math.round(ratio * 100);
    }
  };
  const failed = () => {
    if (!sample.paused) sample.pause();
    resetProgress();
    updateToggle();
    say("This sample could not play. Check your connection, then try again.");
    if (retry) retry.hidden = false;
  };
  // pause() while play() is pending rejects with AbortError; that is not a failure.
  const playFailed = error => { if (error?.name !== "AbortError") failed(); };
  const toggle = document.getElementById(`${sample.id}-toggle`);
  const persona = sample.id.replace("sample-", "");
  const title = persona.charAt(0).toUpperCase() + persona.slice(1);
  const updateToggle = () => {
    if (!toggle) return;
    const playing = !sample.paused && !sample.ended;
    toggle.textContent = playing ? "Pause sample" : "Hear sample";
    toggle.setAttribute("aria-label", `${playing ? "Pause" : "Hear"} sample, ${title}`);
    toggle.setAttribute("data-playing", String(playing));
  };
  if (toggle) {
    toggle.hidden = false;
    sample.hidden = true;
    updateToggle();
    toggle.addEventListener("click", () => {
      if (sample.paused) {
        if (sample.error || sample.networkState === NETWORK_NO_SOURCE) {
          say("Loading sample…");
          sample.load();
        }
        sample.play().catch(playFailed);
      } else {
        sample.pause();
      }
    });
    for (const event of ["play", "pause", "ended", "error"]) sample.addEventListener(event, updateToggle);
  }
  sample.volume = 0.85;
  sample.addEventListener("play", () => {
    for (const other of samples) {
      if (other !== sample) {
        other.pause();
        if (typeof other.currentTime === "number") other.currentTime = 0;
        const otherProgress = document.getElementById(`${other.id}-progress`);
        if (otherProgress) {
          otherProgress.value = 0;
          otherProgress.hidden = true;
        }
      }
    }
    if (progress) {
      progress.hidden = false;
      syncProgress();
    }
    if (retry) {
      if (toggle && document.activeElement === retry) toggle.focus({ preventScroll: true });
      retry.hidden = true;
    }
  });
  sample.addEventListener("playing", () => say(""));
  sample.addEventListener("timeupdate", syncProgress);
  sample.addEventListener("pause", () => {
    if (!sample.error && !sample.ended) say("");
  });
  sample.addEventListener("ended", () => {
    if (typeof sample.currentTime === "number") sample.currentTime = 0;
    resetProgress();
    say("");
  });
  sample.addEventListener("error", failed);
  if (retry) retry.addEventListener("click", () => {
    say("Loading sample…");
    sample.load();
    sample.play().catch(playFailed);
  });
}
const pauseSamples = () => samples.forEach(sample => sample.pause());
window.addEventListener("pagehide", pauseSamples);
document.addEventListener("visibilitychange", () => {
  if (document.hidden) pauseSamples();
});

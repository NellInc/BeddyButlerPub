"use strict";
const video = document.getElementById("explainer-video");
const overlay = document.getElementById("explainer-overlay");
const errorNote = document.getElementById("explainer-error");

if (video && overlay) {
  const hideOverlay = () => {
    overlay.hidden = true;
  };
  const showOverlay = () => {
    if (video.currentTime === 0 || video.ended) overlay.hidden = false;
  };

  overlay.hidden = false;
  overlay.addEventListener("click", () => {
    hideOverlay();
    const playPromise = video.play();
    if (playPromise && typeof playPromise.catch === "function") {
      playPromise.catch(() => {
        overlay.hidden = false;
      });
    }
  });

  video.addEventListener("play", () => {
    hideOverlay();
    if (errorNote) errorNote.hidden = true;
    for (const audio of document.querySelectorAll("audio")) {
      if (!audio.paused) audio.pause();
    }
  });

  video.addEventListener("ended", showOverlay);
  video.addEventListener("error", () => {
    if (errorNote) errorNote.hidden = false;
  });

  for (const audio of document.querySelectorAll("audio")) {
    audio.addEventListener("play", () => {
      if (!video.paused) video.pause();
    });
  }

  const pauseVideo = () => {
    if (!video.paused) video.pause();
  };
  window.addEventListener("pagehide", pauseVideo);
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) pauseVideo();
  });
}

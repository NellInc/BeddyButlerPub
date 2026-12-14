"use strict";
const video = document.getElementById("explainer-video");
const overlay = document.getElementById("explainer-overlay");
const errorNote = document.getElementById("explainer-error");

if (video && overlay) {
  const hideOverlay = () => {
    overlay.hidden = true;
    video.controls = true;
  };
  const showOverlay = () => {
    if ((video.paused && video.currentTime === 0) || video.ended) {
      overlay.hidden = false;
      video.controls = false;
    }
  };

  const failed = () => {
    hideOverlay();
    if (errorNote) errorNote.hidden = false;
  };
  const recovered = () => {
    if (video.error) return;
    if (errorNote) errorNote.hidden = true;
    showOverlay();
  };
  video.addEventListener("error", failed);
  video.addEventListener("loadedmetadata", recovered);
  video.addEventListener("canplay", recovered);
  if (video.error) failed();
  else showOverlay();
  overlay.addEventListener("click", () => {
    const keyboardFocus = overlay === document.activeElement;
    hideOverlay();
    if (keyboardFocus) video.focus({ preventScroll: true });
    const playPromise = video.play();
    if (playPromise && typeof playPromise.catch === "function") {
      playPromise.catch(() => {
        if (video.error || video.networkState === HTMLMediaElement.NETWORK_NO_SOURCE) return failed();
        showOverlay();
        if (!overlay.hidden && keyboardFocus && document.activeElement === video) overlay.focus({ preventScroll: true });
      });
    }
  });

  // Seeking from the poster or replay screen can leave playback paused.
  video.addEventListener("seeking", hideOverlay);
  video.addEventListener("play", () => {
    hideOverlay();
    if (errorNote) errorNote.hidden = true;
    for (const audio of document.querySelectorAll("audio")) {
      if (!audio.paused) audio.pause();
    }
  });

  video.addEventListener("ended", showOverlay);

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

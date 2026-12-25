"use strict";
const video = document.getElementById("explainer-video");
const overlay = document.getElementById("explainer-overlay");
const errorNote = document.getElementById("explainer-error");

if (video && overlay) {
  const CLICK_SHIELD_MS = 250;
  const DOUBLE_CLICK_GUARD_MS = 700;
  let overlayActivatedAt = 0;
  let intentionalPause = false;
  let shieldTimer = null;

  const isWithinDoubleClickGuard = () =>
    overlayActivatedAt > 0 && Date.now() - overlayActivatedAt < DOUBLE_CLICK_GUARD_MS;

  const clearClickShield = () => {
    if (shieldTimer !== null) {
      window.clearTimeout(shieldTimer);
      shieldTimer = null;
    }
    if (video.classList) video.classList.remove("explainer-click-shield");
  };

  const armClickShield = () => {
    clearClickShield();
    if (video.classList) video.classList.add("explainer-click-shield");
    shieldTimer = window.setTimeout(() => {
      shieldTimer = null;
      if (video.classList) video.classList.remove("explainer-click-shield");
    }, CLICK_SHIELD_MS);
  };

  const hideOverlay = () => {
    overlay.hidden = true;
    video.controls = true;
  };
  const showOverlay = () => {
    // A full-screen video covers the overlay and still needs its own controls.
    if (document.fullscreenElement === video) return;
    if ((video.paused && video.currentTime === 0) || video.ended) {
      const videoHadFocus = document.activeElement === video;
      overlay.hidden = false;
      video.controls = false;
      // Without its controls the video cannot keep the keyboard focus.
      if (videoHadFocus) overlay.focus({ preventScroll: true });
    }
  };

  const failed = () => {
    overlayActivatedAt = 0;
    clearClickShield();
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
    overlayActivatedAt = Date.now();
    intentionalPause = false;
    armClickShield();
    hideOverlay();
    if (keyboardFocus) video.focus({ preventScroll: true });
    const playPromise = video.play();
    if (playPromise && typeof playPromise.catch === "function") {
      playPromise.catch(error => {
        if (video.error || video.networkState === HTMLMediaElement.NETWORK_NO_SOURCE) return failed();
        if (error && error.name === "AbortError" && isWithinDoubleClickGuard()) return;
        overlayActivatedAt = 0;
        clearClickShield();
        showOverlay();
      });
    }
  });

  // Belt-and-suspenders guard in case a trailing click still reaches native video controls
  // (e.g., Blink's ~300ms double-click-to-fullscreen disambiguation pausing around ~360ms).
  video.addEventListener("click", event => {
    if (isWithinDoubleClickGuard() && event && typeof event.preventDefault === "function") {
      event.preventDefault();
    }
  });

  video.addEventListener("pause", () => {
    if (intentionalPause) {
      intentionalPause = false;
      return;
    }
    if (!video.ended && !video.error && !document.hidden && isWithinDoubleClickGuard()) {
      overlayActivatedAt = 0;
      const resumePromise = video.play();
      if (resumePromise && typeof resumePromise.catch === "function") {
        resumePromise.catch(() => {
          if (video.error || video.networkState === HTMLMediaElement.NETWORK_NO_SOURCE) return failed();
          clearClickShield();
          showOverlay();
        });
      }
    }
  });

  // Seeking from the poster or replay screen can leave playback paused.
  video.addEventListener("seeking", hideOverlay);
  video.addEventListener("play", () => {
    intentionalPause = false;
    hideOverlay();
    if (errorNote) errorNote.hidden = true;
    for (const audio of document.querySelectorAll("audio")) {
      if (!audio.paused) audio.pause();
      if (typeof audio.currentTime === "number" && audio.currentTime !== 0) audio.currentTime = 0;
      const progress = audio.id ? document.getElementById(`${audio.id}-progress`) : null;
      if (progress) {
        progress.value = 0;
        progress.hidden = true;
      }
    }
  });

  video.addEventListener("ended", () => {
    overlayActivatedAt = 0;
    clearClickShield();
    showOverlay();
  });
  // Leaving full screen after the film has ended brings the replay button back.
  document.addEventListener("fullscreenchange", showOverlay);

  const pauseVideo = () => {
    overlayActivatedAt = 0;
    clearClickShield();
    if (!video.paused) {
      intentionalPause = true;
      video.pause();
    }
  };

  for (const audio of document.querySelectorAll("audio")) {
    audio.addEventListener("play", pauseVideo);
  }

  window.addEventListener("pagehide", pauseVideo);
  document.addEventListener("visibilitychange", () => {
    // Picture in picture is for watching while another tab is open.
    if (document.hidden && document.pictureInPictureElement !== video) pauseVideo();
  });
}

"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const EXPLAINER_SOURCE = fs.readFileSync(
  path.join(__dirname, "../Website/assets/explainer.js"),
  "utf8"
);

const HTMLMediaElement = {
  NETWORK_EMPTY: 0,
  NETWORK_IDLE: 1,
  NETWORK_LOADING: 2,
  NETWORK_NO_SOURCE: 3
};

const settle = async () => {
  for (let i = 0; i < 4; i++) await Promise.resolve();
};

function makeEmitter() {
  const listeners = new Map();
  return {
    addEventListener(type, fn) {
      const list = listeners.get(type) || [];
      list.push(fn);
      listeners.set(type, list);
    },
    dispatch(type, event) {
      for (const fn of listeners.get(type) || []) fn(event);
    }
  };
}

function createHarness(options = {}) {
  const videoEvents = makeEmitter();
  const overlayEvents = makeEmitter();
  const docEvents = makeEmitter();
  const winEvents = makeEmitter();

  let activeElement = null;
  let now = options.startTime ?? 1000;
  let nextTimerId = 1;
  const timers = new Map();
  const focusCalls = [];
  const videoClasses = new Set();

  const overlay = {
    id: "explainer-overlay",
    hidden: options.overlayHidden ?? true,
    addEventListener: overlayEvents.addEventListener,
    dispatch: overlayEvents.dispatch,
    focus(opts) {
      activeElement = overlay;
      focusCalls.push({ target: "overlay", opts });
    }
  };

  const errorNote = options.omitErrorNote
    ? null
    : {
        id: "explainer-error",
        hidden: options.errorHidden ?? true
      };

  const audioEvents = makeEmitter();
  const audioProgress = {
    id: "sample-shy-progress",
    hidden: true,
    value: 0
  };
  const audio = {
    id: "sample-shy",
    paused: true,
    currentTime: 0,
    pauseCalls: 0,
    addEventListener: audioEvents.addEventListener,
    dispatch: audioEvents.dispatch,
    pause() {
      this.paused = true;
      this.pauseCalls += 1;
    }
  };

  const video = {
    id: "explainer-video",
    controls: options.controls ?? true,
    error: options.error ?? null,
    networkState: options.networkState ?? HTMLMediaElement.NETWORK_NO_SOURCE,
    paused: options.paused ?? true,
    currentTime: options.currentTime ?? 0,
    ended: options.ended ?? false,
    pauseCalls: 0,
    classList: {
      add: name => videoClasses.add(name),
      remove: name => videoClasses.delete(name),
      contains: name => videoClasses.has(name)
    },
    addEventListener: videoEvents.addEventListener,
    dispatch: videoEvents.dispatch,
    focus(opts) {
      activeElement = video;
      focusCalls.push({ target: "video", opts });
    },
    pause() {
      this.paused = true;
      this.pauseCalls += 1;
      this.dispatch("pause");
    },
    play() {
      if (options.onPlay) return options.onPlay(video);
      video.paused = false;
      video.dispatch("play");
      return Promise.resolve();
    }
  };

  const elements = new Map([
    ["explainer-video", video],
    ["explainer-overlay", overlay],
    ["explainer-error", errorNote],
    ["sample-shy-progress", audioProgress]
  ]);

  const document = {
    hidden: false,
    get activeElement() {
      return activeElement;
    },
    set activeElement(el) {
      activeElement = el;
    },
    getElementById: id => elements.get(id) ?? null,
    querySelectorAll: selector => (selector === "audio" ? [audio] : []),
    addEventListener: docEvents.addEventListener,
    dispatch: docEvents.dispatch
  };

  const windowObj = {
    addEventListener: winEvents.addEventListener,
    dispatch: winEvents.dispatch,
    setTimeout(fn, delay) {
      const id = nextTimerId++;
      timers.set(id, { fn, runAt: now + delay });
      return id;
    },
    clearTimeout(id) {
      timers.delete(id);
    }
  };

  vm.runInNewContext(EXPLAINER_SOURCE, {
    document,
    window: windowObj,
    HTMLMediaElement,
    Date: { now: () => now }
  });

  return {
    video,
    overlay,
    errorNote,
    audio,
    audioProgress,
    document,
    window: windowObj,
    focusCalls,
    pendingTimers: () => timers.size,
    advanceTime(ms) {
      now += ms;
      for (const [id, timer] of [...timers.entries()]) {
        if (timer.runAt <= now) {
          timers.delete(id);
          timer.fn();
        }
      }
    }
  };
}

(async () => {
  // 1. Cold Safari/WebKit load: networkState === NETWORK_NO_SOURCE before loadstart.
  {
    const { video, overlay, errorNote } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_NO_SOURCE
    });
    assert.equal(errorNote.hidden, true, "cold load must not show error on init");
    assert.equal(overlay.hidden, false, "cold load must show play overlay on init");
    assert.equal(video.controls, false, "native controls hidden while overlay is shown on startup");

    video.networkState = HTMLMediaElement.NETWORK_LOADING;
    video.dispatch("loadstart");
    assert.equal(errorNote.hidden, true);
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false);

    video.networkState = HTMLMediaElement.NETWORK_IDLE;
    video.dispatch("loadedmetadata");
    assert.equal(errorNote.hidden, true);
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false, "native controls remain hidden on loadedmetadata at rest");

    video.dispatch("canplay");
    assert.equal(errorNote.hidden, true);
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false, "native controls remain hidden on canplay at rest");
  }

  // 2. Click-to-play before canplay fires: recovery events must not re-show overlay or hide controls while playing.
  {
    const { video, overlay, errorNote, document, focusCalls } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_NO_SOURCE,
      onPlay(v) {
        // Real browser sets paused=false before loadedmetadata/canplay finish while currentTime is still 0.
        v.paused = false;
        return Promise.resolve();
      }
    });
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false);
    document.activeElement = overlay;
    overlay.dispatch("click");
    assert.equal(overlay.hidden, true, "overlay hides immediately on click");
    assert.equal(video.controls, true, "native controls turn on when overlay hides on click");
    assert.equal(video.paused, false);
    assert.equal(video.currentTime, 0);
    assert.equal(focusCalls.at(-1).target, "video");

    video.networkState = HTMLMediaElement.NETWORK_LOADING;
    video.dispatch("loadstart");
    video.dispatch("loadedmetadata");
    assert.equal(overlay.hidden, true, "loadedmetadata must not re-show overlay while playing at t=0");
    assert.equal(video.controls, true, "loadedmetadata must keep native controls on while playing at t=0");
    assert.equal(errorNote.hidden, true);

    video.networkState = HTMLMediaElement.NETWORK_IDLE;
    video.dispatch("canplay");
    assert.equal(overlay.hidden, true, "canplay must not re-show overlay while playing at t=0");
    assert.equal(video.controls, true, "canplay must keep native controls on while playing at t=0");
    assert.equal(errorNote.hidden, true);
    await settle();
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true);
  }

  // 3a. Genuine load failure already present before script init.
  {
    const { video, overlay, errorNote } = createHarness({
      error: { code: 4 },
      networkState: HTMLMediaElement.NETWORK_NO_SOURCE
    });
    assert.equal(overlay.hidden, true, "pre-init video.error hides overlay");
    assert.equal(video.controls, true, "pre-init video.error keeps native controls enabled");
    assert.equal(errorNote.hidden, false, "pre-init video.error shows error note");

    // Recovery events must ignore stale events while video.error is still set.
    video.dispatch("loadedmetadata");
    video.dispatch("canplay");
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true);
    assert.equal(errorNote.hidden, false);
  }

  // 3b. Async error event after healthy init, followed by recovery if error clears.
  {
    const { video, overlay, errorNote } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_LOADING
    });
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false);
    assert.equal(errorNote.hidden, true);

    video.error = { code: 4 };
    video.dispatch("error");
    assert.equal(overlay.hidden, true, "async error event hides overlay");
    assert.equal(video.controls, true, "async error event re-enables native controls");
    assert.equal(errorNote.hidden, false, "async error event shows error note");

    // If media subsequently recovers with video.error cleared at rest, error clears and overlay returns.
    video.error = null;
    video.networkState = HTMLMediaElement.NETWORK_IDLE;
    video.dispatch("canplay");
    assert.equal(errorNote.hidden, true);
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false, "recovery back to rest overlay hides native controls");
  }

  // 4a. play() rejection with NETWORK_NO_SOURCE shows error, hides overlay, and keeps controls on.
  {
    const { video, overlay, errorNote } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_NO_SOURCE,
      onPlay(v) {
        v.paused = true;
        v.networkState = HTMLMediaElement.NETWORK_NO_SOURCE;
        return Promise.reject(Object.assign(new Error("No supported source"), { name: "NotSupportedError" }));
      }
    });
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false);
    overlay.dispatch("click");
    await settle();
    assert.equal(overlay.hidden, true, "NETWORK_NO_SOURCE rejection must hide overlay");
    assert.equal(video.controls, true, "NETWORK_NO_SOURCE rejection must keep native controls on");
    assert.equal(errorNote.hidden, false, "NETWORK_NO_SOURCE rejection must show error note");
  }

  // 4b. play() rejection without video.error or NETWORK_NO_SOURCE (e.g. autoplay policy) restores overlay, hides controls, and restores focus.
  {
    const { video, overlay, errorNote, document, focusCalls } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_IDLE,
      onPlay(v) {
        v.paused = true;
        return Promise.reject(Object.assign(new Error("Not allowed"), { name: "NotAllowedError" }));
      }
    });
    document.activeElement = overlay;
    overlay.dispatch("click");
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true);
    await settle();
    assert.equal(errorNote.hidden, true, "autoplay/policy rejection must not show error note");
    assert.equal(overlay.hidden, false, "autoplay/policy rejection must restore overlay");
    assert.equal(video.controls, false, "autoplay/policy rejection must hide native controls again");
    assert.equal(document.activeElement, overlay, "keyboard focus returns to restored overlay");
    assert.equal(focusCalls.at(-1).target, "overlay");
  }

  // 5. Playback interactions: play event, audio exclusivity, ended, seeking, and page/tab pause.
  {
    const { video, overlay, audio, audioProgress, document, window: win } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_IDLE
    });
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false);

    audio.paused = false;
    audio.currentTime = 4.2;
    audioProgress.hidden = false;
    audioProgress.value = 53;
    overlay.dispatch("click");
    await settle();
    assert.equal(video.paused, false);
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true, "native controls enabled during playback");
    assert.equal(audio.paused, true, "playing explainer pauses playing audio samples");
    assert.equal(audio.currentTime, 0, "playing explainer resets audio sample currentTime to 0");
    assert.equal(audioProgress.value, 0, "playing explainer resets sample progress value to 0");
    assert.equal(audioProgress.hidden, true, "playing explainer hides sample progress bar");

    audio.paused = false;
    audio.dispatch("play");
    assert.equal(video.paused, true, "playing audio sample pauses explainer video");
    assert.equal(video.controls, true, "native controls remain enabled when paused mid-video");

    video.currentTime = 201.6;
    video.ended = true;
    video.dispatch("ended");
    assert.equal(overlay.hidden, false, "ended restores replay overlay");
    assert.equal(video.controls, false, "ended hides native controls behind replay overlay");

    video.dispatch("seeking");
    assert.equal(overlay.hidden, true, "seeking hides overlay");
    assert.equal(video.controls, true, "seeking re-enables native controls");

    // Direct native play event from rest also hides overlay and enables native controls.
    video.currentTime = 0;
    video.ended = false;
    video.paused = true;
    video.dispatch("canplay");
    assert.equal(overlay.hidden, false);
    assert.equal(video.controls, false);
    video.paused = false;
    video.dispatch("play");
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true, "play event enables native controls");

    document.hidden = true;
    document.dispatch("visibilitychange");
    assert.equal(video.paused, true, "hidden tab pauses video");

    video.paused = false;
    win.dispatch("pagehide");
    assert.equal(video.paused, true, "pagehide pauses video");
  }

  // 6a. Rapid physical double-click on overlay: arms 250ms CSS click shield and recovers from delayed Blink shadow-DOM pause (360ms).
  {
    let playCount = 0;
    const { video, overlay, errorNote, advanceTime, pendingTimers } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_IDLE,
      onPlay(v) {
        playCount += 1;
        v.paused = false;
        v.dispatch("play");
        return Promise.resolve();
      }
    });
    assert.equal(video.classList.contains("explainer-click-shield"), false, "no click shield before activation");
    overlay.dispatch("click");
    assert.equal(playCount, 1);
    assert.equal(video.paused, false);
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true);
    assert.equal(video.classList.contains("explainer-click-shield"), true, "250ms click shield armed immediately on overlay click");
    assert.equal(pendingTimers(), 1);

    advanceTime(35);
    assert.equal(video.classList.contains("explainer-click-shield"), true, "click shield remains active during double-click interval");
    const clickEvent = {
      defaultPrevented: false,
      preventDefault() {
        this.defaultPrevented = true;
      }
    };
    video.dispatch("click", clickEvent);
    assert.equal(clickEvent.defaultPrevented, true, "second click within guard window calls preventDefault");

    advanceTime(215); // total 250ms
    assert.equal(video.classList.contains("explainer-click-shield"), false, "click shield clears after 250ms");
    assert.equal(pendingTimers(), 0);

    // Simulate Blink shadow-DOM delayed double-click-to-fullscreen disambiguation firing pause at 360ms (t=0.22s).
    advanceTime(110); // total 360ms
    video.currentTime = 0.22;
    video.paused = true;
    video.dispatch("pause");
    await settle();
    assert.equal(playCount, 2, "delayed 360ms Blink shadow-DOM pause is absorbed and resumed");
    assert.equal(video.paused, false, "video remains playing after delayed Blink double-click pause");
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true);
    assert.equal(errorNote.hidden, true);

    // Subsequent intentional pause after 700ms guard window stays paused.
    advanceTime(400); // total 760ms
    video.currentTime = 1.5;
    video.paused = true;
    video.dispatch("pause");
    await settle();
    assert.equal(playCount, 2, "pause after 700ms guard window is respected");
    assert.equal(video.paused, true);
  }

  // 6a-2. Click shield clears immediately on failed() and ended before the 250ms timer expires.
  {
    const { video, overlay, pendingTimers } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_IDLE
    });
    overlay.dispatch("click");
    assert.equal(video.classList.contains("explainer-click-shield"), true);
    assert.equal(pendingTimers(), 1);
    video.ended = true;
    video.dispatch("ended");
    assert.equal(video.classList.contains("explainer-click-shield"), false, "ended clears click shield immediately");
    assert.equal(pendingTimers(), 0, "ended clears shield timer");

    video.ended = false;
    video.currentTime = 0;
    overlay.dispatch("click");
    assert.equal(video.classList.contains("explainer-click-shield"), true);
    assert.equal(pendingTimers(), 1);
    video.error = { code: 4 };
    video.dispatch("error");
    assert.equal(video.classList.contains("explainer-click-shield"), false, "failed() clears click shield immediately");
    assert.equal(pendingTimers(), 0, "failed() clears shield timer");
  }

  // 6b. Rapid double-click while initial play() promise is still pending (AbortError).
  {
    let rejectFirstPlay = null;
    let playCount = 0;
    const { video, overlay, errorNote, advanceTime } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_IDLE,
      onPlay(v) {
        playCount += 1;
        v.paused = false;
        if (playCount === 1) {
          return new Promise((_, reject) => {
            rejectFirstPlay = reject;
          });
        }
        v.dispatch("play");
        return Promise.resolve();
      }
    });
    overlay.dispatch("click");
    advanceTime(30);
    // Browser rejects pending play() with AbortError and fires pause.
    rejectFirstPlay(Object.assign(new Error("Interrupted"), { name: "AbortError" }));
    await settle();
    assert.equal(overlay.hidden, true, "AbortError within guard window must not flash overlay back");
    video.paused = true;
    video.dispatch("pause");
    await settle();
    assert.equal(playCount, 2, "pause handler resumes playback cleanly");
    assert.equal(video.paused, false);
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true);
    assert.equal(errorNote.hidden, true);
  }

  // 6c. Intentional external pauses (audio sample, visibilitychange, pagehide) pause immediately even within guard window.
  {
    const { video, audio, document, window: win, advanceTime } = createHarness({
      error: null,
      networkState: HTMLMediaElement.NETWORK_IDLE
    });

    // Audio sample exclusivity at +50ms (and verify click shield also clears).
    video.paused = true;
    video.currentTime = 0;
    document.getElementById("explainer-overlay").dispatch("click");
    assert.equal(video.classList.contains("explainer-click-shield"), true);
    advanceTime(50);
    audio.paused = false;
    audio.dispatch("play");
    await settle();
    assert.equal(video.paused, true, "audio sample play immediately pauses video within guard window");
    assert.equal(video.classList.contains("explainer-click-shield"), false, "audio sample pause clears click shield");

    // visibilitychange hidden at +50ms.
    video.currentTime = 0;
    document.getElementById("explainer-overlay").dispatch("click");
    advanceTime(50);
    document.hidden = true;
    document.dispatch("visibilitychange");
    await settle();
    assert.equal(video.paused, true, "visibilitychange hidden immediately pauses video within guard window");
    assert.equal(video.classList.contains("explainer-click-shield"), false);
    document.hidden = false;

    // pagehide at +50ms.
    video.currentTime = 0;
    document.getElementById("explainer-overlay").dispatch("click");
    advanceTime(50);
    win.dispatch("pagehide");
    await settle();
    assert.equal(video.paused, true, "pagehide immediately pauses video within guard window");
    assert.equal(video.classList.contains("explainer-click-shield"), false);
  }

  // 7. Picture in picture keeps playing in a hidden tab; an ordinary hidden film does not.
  {
    const { video, overlay, document } = createHarness({ error: null, networkState: HTMLMediaElement.NETWORK_IDLE });
    overlay.dispatch("click");
    await settle();
    document.pictureInPictureElement = video;
    document.hidden = true;
    document.dispatch("visibilitychange");
    assert.equal(video.paused, false, "picture in picture keeps playing when its tab is hidden");
    document.pictureInPictureElement = null;
    document.dispatch("visibilitychange");
    assert.equal(video.paused, true, "a hidden film without picture in picture pauses");
  }

  // 8. The replay button takes over the focus from a film that has ended, and leaves any other focus alone.
  {
    const { video, overlay, document, focusCalls } = createHarness({ error: null, networkState: HTMLMediaElement.NETWORK_IDLE });
    document.activeElement = overlay;
    overlay.dispatch("click");
    await settle();
    assert.equal(document.activeElement, video);
    video.ended = true;
    video.dispatch("ended");
    assert.equal(document.activeElement, overlay, "focus moves to the replay button");

    video.dispatch("seeking");
    const elsewhere = { id: "a-link" };
    document.activeElement = elsewhere;
    const calls = focusCalls.length;
    video.dispatch("ended");
    assert.equal(overlay.hidden, false);
    assert.equal(document.activeElement, elsewhere, "focus elsewhere on the page stays put");
    assert.equal(focusCalls.length, calls);
  }

  // 9. A film that ends in full screen keeps its controls until full screen closes.
  {
    const { video, overlay, document } = createHarness({ error: null, networkState: HTMLMediaElement.NETWORK_IDLE });
    overlay.dispatch("click");
    await settle();
    document.fullscreenElement = video;
    document.dispatch("fullscreenchange");
    video.paused = true;
    video.ended = true;
    video.dispatch("ended");
    assert.equal(overlay.hidden, true);
    assert.equal(video.controls, true, "controls remain while full screen");
    document.fullscreenElement = null;
    document.dispatch("fullscreenchange");
    assert.equal(overlay.hidden, false, "replay button returns after full screen");
    assert.equal(video.controls, false);
  }

  console.log(
    "Explainer controller passed: cold Safari NETWORK_NO_SOURCE startup, native controls toggling, click-before-canplay guard, pre-init and async errors, play() rejection handling, rapid double-click guard, playback lifecycle, picture in picture, full screen, and focus."
  );
})().catch(error => {
  console.error(error);
  process.exitCode = 1;
});

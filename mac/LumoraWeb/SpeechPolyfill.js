// Injected by the Mac app before the page loads: a SpeechRecognition that the page's speech.ts uses unchanged,
// backed by Apple's on-device SpeechAnalyzer through the app. WebKit's own webkitSpeechRecognition exists in a
// web view but never works, so this replaces it.
(() => {
  const native = window.webkit?.messageHandlers?.lumoraSpeech;
  if (!native) return;

  let active = null; // the recognizer that is running, if any
  let nextId = 1;

  const list = (items) => Object.assign([...items], { item: (i) => items[i] });

  class NativeSpeechRecognition {
    constructor() {
      this.continuous = false;
      this.interimResults = false;
      this.lang = "en-US";
      this.onstart = this.onresult = this.onerror = this.onend = null;
      this.id = 0;
    }
    start() {
      if (active) throw new DOMException("recognition already started", "InvalidStateError");
      active = this;
      this.id = nextId++;
      native.postMessage({ type: "start", id: this.id, lang: this.lang });
    }
    stop() {
      if (active === this) native.postMessage({ type: "stop", id: this.id });
    }
    abort() {
      this.stop();
    }
  }

  // The app calls these with what it heard.
  window.__lumoraSpeech = {
    started(id) {
      if (active?.id === id) active.onstart?.();
    },
    result(id, transcript, isFinal) {
      if (active?.id !== id) return;
      const result = Object.assign(list([{ transcript, confidence: 1 }]), { isFinal });
      active.onresult?.({ resultIndex: 0, results: list([result]) });
    },
    error(id, error, message) {
      if (active?.id === id) active.onerror?.({ error, message });
    },
    ended(id) {
      if (active?.id !== id) return;
      const rec = active;
      active = null;
      rec.onend?.();
    },
  };

  window.SpeechRecognition = NativeSpeechRecognition;
  window.webkitSpeechRecognition = NativeSpeechRecognition;
})();

const visibilityDelay = 150;

export function watchSlideVisibility(frame, sendGoto) {
  const doc = frame.ownerDocument;
  const view = doc.defaultView;
  const Observer = view.IntersectionObserver;
  if (typeof Observer !== "function") {
    if (doc.visibilityState === "visible") sendGoto("goto");
    return;
  }

  let connected = true;
  let pending = true;
  let timer;
  let observer;

  function cancelActivation() {
    clearTimeout(timer);
    observer?.disconnect();
    observer = undefined;
  }

  function confirmIntersection(event) {
    if (!connected || !pending || doc.visibilityState !== "visible") return;

    const candidate = new Observer(entries => {
      if (observer !== candidate) return;
      if (!entries.some(entry => entry.isIntersecting && entry.intersectionRatio > 0)) return;

      cancelActivation();
      if (!connected || doc.visibilityState !== "visible") return;
      pending = false;
      sendGoto(event);
    });
    observer = candidate;
    candidate.observe(frame);
  }

  function scheduleActivation() {
    cancelActivation();
    if (!connected || !pending || doc.visibilityState !== "visible") return;
    timer = setTimeout(() => confirmIntersection("goto_visible"), visibilityDelay);
  }

  function visibilityChanged() {
    if (doc.visibilityState !== "visible") {
      left();
      return;
    }
    scheduleActivation();
  }

  // Reports a frame that was displayed and leaves the screen, once.
  function left() {
    const wasActive = !pending;
    pending = true;
    cancelActivation();
    if (wasActive && connected) sendGoto("goto_hidden");
  }

  doc.addEventListener("visibilitychange", visibilityChanged);
  view.addEventListener?.("pagehide", left);
  confirmIntersection("goto");

  return {
    disconnected() {
      connected = false;
      cancelActivation();
    },
    reconnected() {
      connected = true;
      // The server lost track of a displayed frame with the connection.
      pending = true;
      scheduleActivation();
    },
    destroy() {
      cancelActivation();
      doc.removeEventListener("visibilitychange", visibilityChanged);
      view.removeEventListener?.("pagehide", left);
    },
  };
}

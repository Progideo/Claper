// Embedded frames cannot trust CSS sizes alone: the host (PowerPoint) may
// enlarge text independently of the layout. Measure what was actually laid
// out and shrink a scale factor until the content fits its box.

const tolerance = 1;

// Largest scale in [min, 1] accepted by `fits`, found by bisection.
export function largestFit(fits, { min = 0.15, steps = 7 } = {}) {
  if (fits(1)) return 1;

  let low = min;
  let high = 1;
  for (let step = 0; step < steps; step++) {
    const middle = (low + high) / 2;
    if (fits(middle)) low = middle;
    else high = middle;
  }
  fits(low);
  return low;
}

function contentBox(element, view) {
  const rect = element.getBoundingClientRect();
  const style = view.getComputedStyle(element);
  const side = name => parseFloat(style[name]) || 0;

  return {
    top: rect.top + side("paddingTop"),
    bottom: rect.bottom - side("paddingBottom"),
    left: rect.left + side("paddingLeft"),
    right: rect.right - side("paddingRight"),
  };
}

// True when every item lies inside the padding box of `container` and none of
// them clips its own text.
export function fitsInside(container, items, view = window) {
  const box = contentBox(container, view);

  return items.every(item => {
    const rect = item.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) return true;

    return (
      rect.top >= box.top - tolerance &&
      rect.bottom <= box.bottom + tolerance &&
      rect.left >= box.left - tolerance &&
      rect.right <= box.right + tolerance &&
      item.scrollWidth <= item.clientWidth + tolerance
    );
  });
}

// Fits the direct children of `container` by adjusting the `--frame-fit`
// custom property that the embedded styles multiply their sizes by.
export function fitFrame(container, { view = window, before } = {}) {
  if (!container) return 1;

  const items = Array.from(container.children);
  return largestFit(scale => {
    container.style.setProperty("--frame-fit", scale.toFixed(3));
    before?.(scale);
    return fitsInside(container, items, view);
  });
}

// The host can enlarge the text some time after the frame was laid out, with
// no resize or visibility event. Checks made at these delays (ms) after each
// trigger catch what the observers below would miss.
const recheckDelays = [150, 500, 1200, 2500, 5000];

// A last resort for a host whose late changes reach no observer at all. A
// check of a frame that already fits is a single measurement.
const recheckInterval = 2000;

// Keeps a frame fitted while LiveView patches it, the window resizes, fonts
// load, the host shows the frame again or the size of its content changes for
// any other reason. `select` returns the container to fit, or nothing while it
// is absent.
export function watchFrame(root, select, { view = window, before } = {}) {
  const doc = root.ownerDocument;
  let queued = false;
  let active = true;
  let timers = [];
  let observed = [];

  // Sizes change while the scale is being searched: only a change that
  // remains once the search is over starts another one.
  const sizes = view.ResizeObserver ? new view.ResizeObserver(schedule) : null;

  function observeSizes(container) {
    if (!sizes) return;
    const targets = container ? [container, ...container.children] : [];
    if (targets.length === observed.length && targets.every((t, i) => t === observed[i])) return;

    sizes.disconnect();
    targets.forEach(target => sizes.observe(target));
    observed = targets;
  }

  function run() {
    queued = false;
    if (!active) return;
    const container = select();
    fitFrame(container, { view, before });
    observeSizes(container);
  }

  function schedule() {
    if (queued || !active) return;
    queued = true;
    Promise.resolve().then(run);
  }

  function recheck() {
    timers.forEach(timer => view.clearTimeout(timer));
    timers = recheckDelays.map(delay => view.setTimeout(schedule, delay));
    schedule();
  }

  const observer = new view.MutationObserver(schedule);
  observer.observe(root, { childList: true, subtree: true, characterData: true });
  view.addEventListener("resize", schedule);
  view.addEventListener("pageshow", recheck);
  view.addEventListener("focus", recheck);
  doc.addEventListener("visibilitychange", recheck);
  doc.fonts?.ready.then(schedule);
  const interval = view.setInterval(schedule, recheckInterval);
  run();
  recheck();

  return {
    refresh: schedule,
    destroy() {
      active = false;
      timers.forEach(timer => view.clearTimeout(timer));
      view.clearInterval(interval);
      observer.disconnect();
      sizes?.disconnect();
      view.removeEventListener("resize", schedule);
      view.removeEventListener("pageshow", recheck);
      view.removeEventListener("focus", recheck);
      doc.removeEventListener("visibilitychange", recheck);
    },
  };
}

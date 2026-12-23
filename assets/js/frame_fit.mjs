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

// Keeps a frame fitted while LiveView patches it, the window resizes, fonts
// load or the host shows the frame again. `select` returns the container to
// fit, or nothing while it is absent.
export function watchFrame(root, select, { view = window, before } = {}) {
  const doc = root.ownerDocument;
  let queued = false;
  let active = true;

  function run() {
    queued = false;
    if (active) fitFrame(select(), { view, before });
  }

  function schedule() {
    if (queued || !active) return;
    queued = true;
    Promise.resolve().then(run);
  }

  const observer = new view.MutationObserver(schedule);
  observer.observe(root, { childList: true, subtree: true, characterData: true });
  view.addEventListener("resize", schedule);
  doc.addEventListener("visibilitychange", schedule);
  doc.fonts?.ready.then(schedule);
  run();

  return {
    refresh: schedule,
    destroy() {
      active = false;
      observer.disconnect();
      view.removeEventListener("resize", schedule);
      doc.removeEventListener("visibilitychange", schedule);
    },
  };
}

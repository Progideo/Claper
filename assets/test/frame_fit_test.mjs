import assert from "node:assert/strict";
import test from "node:test";

import { fitFrame, fitsInside, largestFit } from "../js/frame_fit.mjs";

test("keeps the full size when the content already fits", () => {
  const tried = [];
  assert.equal(largestFit(scale => tried.push(scale) && true), 1);
  assert.deepEqual(tried, [1]);
});

test("finds the largest scale that fits and leaves it applied", () => {
  let applied;
  const scale = largestFit(candidate => {
    applied = candidate;
    return candidate <= 0.6;
  });

  assert.ok(scale <= 0.6 && scale > 0.58);
  assert.equal(applied, scale);
});

test("never goes below the minimum scale", () => {
  assert.equal(largestFit(scale => scale === 1 && false, { min: 0.25 }), 0.25);
});

function box(top, left, width, height, extra = {}) {
  return {
    scrollWidth: width,
    clientWidth: width,
    children: [],
    getBoundingClientRect: () => ({
      top,
      left,
      bottom: top + height,
      right: left + width,
      width,
      height,
    }),
    ...extra,
  };
}

const view = {
  getComputedStyle: () => ({
    paddingTop: "10px",
    paddingBottom: "10px",
    paddingLeft: "10px",
    paddingRight: "10px",
  }),
};

test("detects content outside the padding box or clipping its text", () => {
  const container = box(0, 0, 200, 100);

  assert.ok(fitsInside(container, [box(10, 10, 180, 80)], view));
  assert.ok(!fitsInside(container, [box(10, 10, 180, 95)], view));
  assert.ok(!fitsInside(container, [box(0, 10, 180, 50)], view));
  assert.ok(!fitsInside(container, [box(10, 10, 180, 80, { scrollWidth: 240 })], view));
  assert.ok(fitsInside(container, [box(0, 0, 0, 0)], view));
});

test("shrinks the frame scale until its children fit", () => {
  let scale = 1;
  const child = {
    get scrollWidth() {
      return 180;
    },
    clientWidth: 180,
    getBoundingClientRect: () => ({
      top: 10,
      left: 10,
      bottom: 10 + 160 * scale,
      right: 190,
      width: 180,
      height: 160 * scale,
    }),
  };
  const container = box(0, 0, 200, 100, {
    children: [child],
    style: { setProperty: (_name, value) => (scale = Number(value)) },
  });

  const result = fitFrame(container, { view });
  assert.ok(result <= 0.51 && result > 0.48);
  assert.equal(scale, Number(result.toFixed(3)));
});

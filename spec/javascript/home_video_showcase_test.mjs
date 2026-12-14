import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';

function setup() {
  const context = vm.createContext({ Controller: class {}, URL,
    window: { matchMedia: () => ({ matches: true }) } });
  const source = readFileSync('app/javascript/controllers/home_video_showcase_controller.js', 'utf8')
    .replace('import { Controller } from "@hotwired/stimulus"', '')
    .replace('export default class', 'this.Showcase = class');
  vm.runInContext(source, context);
  const controller = new context.Showcase();
  controller.railPreviousTarget = {};
  controller.railNextTarget = {};
  controller.railTarget = { scrollLeft: 0, clientWidth: 400, scrollWidth: 1200,
    scrollBy(options) { this.scrollLeft += options.left; this.behavior = options.behavior; },
    scrollTo(options) { this.scrollLeft = options.left; },
    setPointerCapture() {}, hasPointerCapture() { return false; } };
  return controller;
}

test('rail arrows move the viewport and disable at each boundary', () => {
  const controller = setup();
  controller.updateRail();
  assert.equal(controller.railPreviousTarget.disabled, true);
  assert.equal(controller.railNextTarget.disabled, false);
  controller.scrollRail({ params: { direction: 1 } });
  assert.equal(controller.railTarget.scrollLeft, 320);
  assert.equal(controller.railTarget.behavior, 'instant');
  controller.railTarget.scrollLeft = 800;
  controller.updateRail();
  assert.equal(controller.railPreviousTarget.disabled, false);
  assert.equal(controller.railNextTarget.disabled, true);
});

test('city filters reset the rail and restrict next/previous to visible cards', () => {
  const controller = setup();
  controller.cardTargets = ['A', 'B', 'A'].map(city => ({ dataset: { city } }));
  controller.chipTargets = [];
  controller.railTarget.scrollLeft = 800;
  controller.filter({ params: { city: 'A' } });
  assert.equal(controller.railTarget.scrollLeft, 0);
  assert.deepEqual(Array.from(controller.visibleIndexes()), [0, 2]);
  controller.currentIndex = 2;
  controller.show = index => { controller.shown = index; };
  controller.next();
  assert.equal(controller.shown, 0);
});

test('mouse dragging scrolls without opening a video, and a later tap works', () => {
  const controller = setup();
  controller.startDrag({ pointerType: 'mouse', button: 0, clientX: 250, pointerId: 1 });
  controller.dragRail({ clientX: 150, pointerId: 1, preventDefault() {} });
  controller.endDrag();
  assert.equal(controller.railTarget.scrollLeft, 100);
  controller.show = index => { controller.shown = index; };
  controller.open({ params: { index: 0 }, preventDefault() {} });
  assert.equal(controller.shown, undefined);
  controller.startDrag({ pointerType: 'touch' });
  controller.open({ params: { index: 1 } });
  assert.equal(controller.shown, 1);
});

test('property CTA uses the actual record URL and hides for unlinked manual media', () => {
  const controller = setup();
  const trigger = { dataset: { title: 'Imóvel', propertyUrl: '/imoveis/venda/casa-123' } };
  controller.cardTargets = [{ querySelector: () => trigger }];
  controller.titleTarget = {};
  controller.locationTarget = {};
  controller.priceTarget = {};
  controller.propertyLinkTarget = {};
  controller.dialogTarget = { open: true };
  controller.renderMedia = () => {};
  controller.renderProgress = () => {};
  controller.show(0);
  assert.equal(controller.propertyLinkTarget.href, '/imoveis/venda/casa-123');
  assert.equal(controller.propertyLinkTarget.hidden, false);
  trigger.dataset.propertyUrl = '';
  controller.show(0);
  assert.equal(controller.propertyLinkTarget.hidden, true);
});

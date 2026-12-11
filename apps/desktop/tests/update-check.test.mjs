import test from 'node:test';
import assert from 'node:assert/strict';
import { createUpdateCheck } from '../src/update-check.ts';

const now = 100000;
function fixture(overrides = {}) {
  const settings = new Map([['auto-check-updates','1'],['last-update-check','0']]);
  const writes = [], states = [];
  let controller;
  controller = createUpdateCheck({
    getSetting: async key => settings.get(key) ?? '',
    setSetting: async (key,value) => { writes.push([key,value]); settings.set(key,value); },
    check: async () => ({status:'up-to-date'}),
    now: () => now,
    changed: () => states.push(controller.view().state),
    ...overrides,
  });
  return { controller, settings, writes, states };
}

test('silent toggle and four-hour throttle do not block manual check', async () => {
  const { controller, settings, states, writes } = fixture();
  settings.set('auto-check-updates','0');
  assert.equal(await controller.check('silent'),'skipped');
  settings.set('auto-check-updates','1');
  settings.set('last-update-check',String(now - 14399));
  assert.equal(await controller.check('silent'),'skipped');
  assert.equal(await controller.check('manual'),'checked');
  assert.equal(controller.attempts(),1);
  assert.deepEqual(states,['checking','up-to-date']);
  assert.deepEqual(writes,[]);
});

test('exact throttle boundary allows silent check and records stamp', async () => {
  const { controller, settings, writes } = fixture();
  settings.set('last-update-check',String(now - 14400));
  assert.equal(await controller.check('silent'),'checked');
  assert.deepEqual(writes,[['last-update-check',String(now)]]);
  assert.equal(await controller.check('silent'),'skipped');
  assert.equal(controller.attempts(),1);
});

test('silent preference read reserves the same slot as manual and silent checks', async () => {
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  const { controller } = fixture({getSetting: async key =>
    key === 'auto-check-updates' ? gate : '0'});
  const first = controller.check('silent');
  assert.equal(await controller.check('manual'),'skipped');
  assert.equal(await controller.check('silent'),'skipped');
  release('1');
  assert.equal(await first,'checked');
  assert.equal(controller.attempts(),1);
});

test('a rejected silent RPC is stamped and not immediately replayed', async () => {
  const { controller, writes } = fixture({check: async () => {throw Error('offline');}});
  assert.equal(await controller.check('silent'),'checked');
  assert.equal(controller.view().error,'offline');
  assert.equal(controller.lastAttempt(),now);
  assert.deepEqual(writes,[['last-update-check',String(now)]]);
  assert.equal(await controller.check('silent'),'skipped');
  assert.equal(await controller.check('manual'),'checked');
});

test('version offer is immutable and stamp failure cannot erase it', async () => {
  const { controller } = fixture({
    check: async () => ({status:'available',availableVersion:'0.2.0',publishedAt:'2026-12-11'}),
    setSetting: async () => {throw Error('disk unavailable');},
  });
  assert.equal(await controller.check('silent'),'checked');
  assert.deepEqual(controller.view(),{state:'available',error:null,version:'0.2.0',publishedAt:'2026-12-11'});
  assert.equal(Object.isFrozen(controller.view()),true);
});

test('failed preference lookup skips silent network I/O', async () => {
  const { controller } = fixture({getSetting: async () => {throw Error('unavailable');}});
  assert.equal(await controller.check('silent'),'skipped');
  assert.equal(controller.attempts(),0);
  assert.equal(await controller.check('manual'),'checked');
});

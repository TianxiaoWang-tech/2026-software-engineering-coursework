import { test } from 'node:test';
import assert from 'node:assert/strict';
import { GatewayService } from '../gateway/services/gateways.mjs';

function fixture() {
  const devices = new Map(['a', 'b', 'c'].map(id => [id, { id, driver: 'local' }]));
  const service = new GatewayService({
    registry: { devices, hasDevice: id => devices.has(id) },
    devices: {
      removeDevice: async id => devices.delete(id),
      addDevice: async record => {
        devices.set(record.id, record);
        return record;
      },
    },
    bus: { emit() {} },
  });
  const gateway = {
    id: 'g',
    deviceIds: ['a', 'b', 'a', 'c'],
    selectedDeviceIds: ['d', 'a', 'missing'],
    driver: {
      id: 'local',
      refresh: async () => ['d', 'b', 'a', 'd'].map(id => ({ id, driver: 'local' })),
    },
  };
  service.gateways.set('g', gateway);
  return { service, gateway, devices };
}

test('refresh preserves selection order and appends new devices once', async () => {
  const { service, devices } = fixture();
  const result = await service.refresh('g');
  assert.deepEqual(result.selectedDeviceIds, ['d', 'a']);
  assert.deepEqual(result.deviceIds, ['a', 'd']);
  assert.deepEqual([...devices.keys()], ['a', 'd']);
});

test('refresh retains unfinished removals for retry after a driver failure', async () => {
  const { service, gateway, devices } = fixture();
  service.devices.removeDevice = async id => {
    if (id === 'c') throw new Error('detach failed');
    devices.delete(id);
  };
  await assert.rejects(service.refresh('g'), /detach failed/);
  assert.deepEqual(gateway.deviceIds, ['a', 'c']);
  service.devices.removeDevice = async id => devices.delete(id);
  assert.deepEqual((await service.refresh('g')).deviceIds, ['a', 'd']);
});

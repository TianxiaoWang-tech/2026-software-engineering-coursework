// Undo uses the gateway's own confirmed setpoints. A receipt never contains
// device commands supplied by the caller and is never persisted or queued.
export class SceneUndo {
  constructor(app) {
    this.app = app;
    this.epochs = new WeakMap();
    const advance = ({ data: { deviceId } }) => {
      const device = app.registry.devices.get(deviceId);
      if (device) this.epochs.set(device, this.epoch(device) + 1);
    };
    for (const event of ['availability', 'control_dispatching', 'sleep_changed']) app.bus.on(event, advance);
    app.bus.on('state_changed', event => {
      const { deviceId, capability } = event.data;
      if (app.registry.findEntity(deviceId, capability)?.descriptor.writable) advance(event);
    });
  }

  epoch(device) { return this.epochs.get(device) ?? 0; }

  capture(scene) {
    const before = new Map();
    for (const { deviceId } of scene.actions ?? []) {
      const device = this.app.registry.devices.get(deviceId);
      if (device?.online && ['light', 'ac'].includes(device.category) && !before.has(deviceId)) {
        before.set(deviceId, { device, epoch: this.epoch(device), state: this.app.registry.getState(deviceId) });
      }
    }
    return before;
  }

  plan(before, scene, record, role) {
    const groups = [];
    for (const [deviceId, original] of before) {
      const { device, state } = original;
      if (this.app.registry.devices.get(deviceId) !== device || !device.online) continue;
      const current = this.app.registry.getState(deviceId);
      const changes = [];
      let confirmed = true;
      let dispatched = 0;
      for (const [i, a] of scene.actions.entries()) {
        if (a.deviceId !== deviceId) continue;
        if (!record.results[i]?.ok || current[a.capability] !== a.value) { confirmed = false; break; }
        dispatched++;
        if (state[a.capability] !== a.value && a.capability !== 'switch') changes.push(a.capability);
      }
      if (!confirmed) continue;
      // Brightness may itself switch on a lamp. Restore power last in that case.
      if (state.switch !== current.switch) changes.push('switch');
      // Additional writes during execution make the original snapshot ambiguous.
      if (this.epoch(device) !== original.epoch + dispatched + changes.length) continue;
      if (!changes.length || !changes.every(key => state[key] != null &&
          this.app.permissions.canControl(role, deviceId, key))) continue;
      const actions = changes.map(capability => ({ deviceId, capability, value: state[capability] }));
      groups.push({ device, epoch: this.epoch(device), actions });
    }
    return groups;
  }

  async apply(groups, session, scene) {
    const { registry, permissions, control, now, bus } = this.app;
    const at = now();
    const results = [];
    for (const group of groups) {
      const { device, actions } = group;
      const id = device.id;
      let epoch = group.epoch;
      let reason;
      for (const step of actions) {
        const action = id + '.' + step.capability;
        if (!device.online) reason = 'offline';
        else if (registry.devices.get(id) !== device || this.epoch(device) !== epoch) reason = 'changed';
        else if (!permissions.canRunScene(session.role, scene.id) ||
          !actions.every(a => permissions.canControl(session.role, id, a.capability))) reason = 'forbidden';
        if (reason) {
          results.push({ action, ok: false, reason });
          continue;
        }
        const result = await control.control({ ...step, actor: session.name });
        const matched = registry.getState(id)[step.capability] === step.value;
        if (!result.ok || !matched) reason = result.reason ?? 'unconfirmed';
        // One dispatch and at most one matching control state change per step.
        if (this.epoch(device) > epoch + 2) reason = 'changed';
        epoch = this.epoch(device);
        results.push({ action, ...result, ...(reason && { ok: false, reason }) });
      }
    }
    const ok = results.every(r => r.ok);
    const receipt = { sceneId: scene.id, ok, results, elapsedMs: now() - at };
    this.app.recordAudit({ userId: session.userId, action: 'scene.undo', target: scene.id,
      result: ok ? 'success' : 'failure' });
    bus.emit('scene_executed', { ...receipt, at, sceneName: scene.name + '（撤销）' });
    return receipt;
  }
}

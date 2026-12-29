import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadTlsConfig } from '../gateway/services/ws.mjs';

test('transport: an incomplete TLS configuration fails before opening a listener', () => {
  assert.equal(loadTlsConfig({}), null);
  assert.throws(() => loadTlsConfig({ certPath: 'missing.pem' }), /--tls-key.*--tls-cert/);
  assert.throws(() => loadTlsConfig({ keyPath: 'missing.pem' }), /--tls-key.*--tls-cert/);
});

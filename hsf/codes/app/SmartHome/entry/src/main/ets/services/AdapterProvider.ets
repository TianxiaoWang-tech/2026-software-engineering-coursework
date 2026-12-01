import { GatewayAdapter } from '../adapters/GatewayAdapter';
import { LocalMockAdapter } from '../adapters/LocalMockAdapter';
import { DevicePort } from '../ports/DevicePort';

let remote = new GatewayAdapter();
let useRemote: boolean = false;

export function getDevicePort(): DevicePort {
  return useRemote ? remote : LocalMockAdapter.getInstance();
}

export function getActiveGateway(): GatewayAdapter | null {
  return useRemote ? remote : null;
}

export async function connectGateway(endpoint: string, username: string, password: string): Promise<void> {
  const candidate = new GatewayAdapter();
  await candidate.connect(endpoint, username, password);
  remote.stop();
  remote = candidate;
  LocalMockAdapter.getInstance().stop();
  useRemote = true;
}

export function selectLocalMock(): void {
  useRemote = false;
  remote.stop();
}

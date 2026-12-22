export type GatewayValue = boolean | number | string;
export type GatewayStates = Record<string, GatewayValue>;

export interface GatewayCapability {
  kind: string;
  writable: boolean;
  min?: number;
  max?: number;
  enumValues?: string[];
}

export interface GatewayArea {
  id: string;
  name: string;
}

export interface GatewayDevice {
  id: string;
  name: string;
  category: string;
  driver: string;
  areaId?: string;
  online: boolean;
  capabilities: GatewayCapability[];
}

export interface DeviceListResult {
  areas: GatewayArea[];
  devices: GatewayDevice[];
  states: Record<string, GatewayStates>;
}

export interface Envelope {
  v: number;
  id: string;
  seq: number;
  kind: string;
  nonce: string;
  payload: string;
}

export interface ApiResponse<T> {
  ok: boolean;
  code?: string;
  message?: string;
  data?: T;
}

export interface LoginParams {
  name: string;
  password: string;
}

export interface LoginResult {
  token: string;
  role: string;
}

export interface DeviceIdParams {
  deviceId: string;
}

export interface ControlParams {
  deviceId: string;
  capability: string;
  value: GatewayValue;
}

export interface AccessOpenParams {
  deviceId: string;
  confirm: string;
}

export interface SceneRunParams {
  sceneId: string;
}

export interface CommandResult {
  ok: boolean;
  message?: string;
  results?: CommandResult[];
}

export interface GatewayScene {
  id: string;
  name: string;
}

export interface SceneListResult {
  scenes: GatewayScene[];
}

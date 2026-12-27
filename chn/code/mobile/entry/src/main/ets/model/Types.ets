/**
 * mobile/entry/src/main/ets/model/Types.ets
 * 与 contracts/model.d.ts 保持一致的类型定义（ArkTS 侧）。
 * 任何字段改动都必须先改 contracts，再同步到这里。
 */

export type CapabilityKind =
  | 'switch'
  | 'brightness'
  | 'color_temp'
  | 'temperature'
  | 'humidity'
  | 'hvac_mode'
  | 'target_temp'
  | 'fan_speed'
  | 'swing'
  | 'eco_mode'
  | 'sleep_mode'
  | 'lock'
  | 'lock_state'
  | 'door_state'
  | 'motion'
  | 'illuminance';

export interface CapabilityDescriptor {
  kind: CapabilityKind;
  label?: string;
  valueType: 'boolean' | 'number' | 'enum';
  unit?: string;
  min?: number;
  max?: number;
  step?: number;
  enumValues?: string[];
  readable: boolean;
  writable: boolean;
  /** info | control | setting；由设备物模型声明，App 不预设 */
  role?: string;
  description?: string;
  /** 普通用户是否被允许写该能力；管理员视图恒为 true/缺省 */
  allowed?: boolean;
}

export type Role = 'admin' | 'member' | 'guest';

export interface UserSummary {
  id: string;
  name: string;
  displayName?: string;
  role: Role;
  enabled: boolean;
  createdAt: number;
  updatedAt?: number;
}

export interface LoginResult {
  token: string;
  role: Role;
  expiresAt: number;
  user: UserSummary;
}

export interface GatewayRecord {
  id: string;
  name: string;
  endpoint: string;
  type: string;
  driver?: string;
  protocol?: string;
  kind?: string;
  config?: Record<string, string | number | boolean>;
  online: boolean;
  deviceIds: string[];
  selectedDeviceIds?: string[];
  deviceCount: number;
  onlineCount: number;
  createdAt: number;
}

export interface GatewayDriverConfigField {
  key: string;
  label?: string;
  type: string;
  required?: boolean;
  default?: string | number | boolean;
  placeholder?: string;
  description?: string;
  secret?: boolean;
}

export interface GatewayDriverManifest {
  id: string;
  label: string;
  description: string;
  protocol: string;
  kind: string;
  source: string;
  library?: string | null;
  configSchema: GatewayDriverConfigField[];
}

export interface GatewayDeviceOption {
  id: string;
  name: string;
  category: string;
  selected: boolean;
  imported: boolean;
}

export interface GatewayDeviceList {
  devices: GatewayDeviceOption[];
  selectedDeviceIds: string[];
}

export interface GatewaySelectParams {
  gatewayId: string;
  deviceIds: string[];
}

export interface DeviceAcl {
  deviceId: string;
  visibleToMembers: boolean;
  memberControls: string[];
  updatedAt: number;
}

export interface DevicePermissions {
  canControlAll: boolean;
  canControl?: string[];
}

export interface MemberRecord {
  id: string;
  name: string;
  displayName?: string;
  role: Role;
  enabled: boolean;
  createdAt: number;
  updatedAt?: number;
}

export interface AutomationRecord {
  id: string;
  name: string;
  trigger: Object;
  conditions: Object[];
  actions: Object[];
  enabled: boolean;
  cooldownMs?: number;
  lastFiredAt?: number;
  acl?: AutomationAcl;
  allowedToRun?: boolean;
}

export interface AutomationAcl {
  automationId: string;
  visibleToMembers: boolean;
  runnableByMembers: boolean;
  updatedAt: number;
}

export interface SceneRecord {
  id: string;
  name: string;
  actions?: Object[];
  enabled: boolean;
  acl?: SceneAcl;
  allowedToRun?: boolean;
}

export interface SceneAcl {
  sceneId: string;
  visibleToMembers: boolean;
  runnableByMembers: boolean;
  updatedAt: number;
}

export interface Area {
  id: string;
  name: string;
  sort: number;
}

export interface DeviceRecord {
  sleepTimerId?: string;
  sleepDueAt?: number;
  sleepRemainingMs?: number;
  guestSeconds?: number;
  id: string;
  name: string;
  category: 'light' | 'ac' | 'sensor' | 'lock' | string;
  brand?: string;
  model?: string;
  protocol: string;
  driver: string;
  areaId?: string;
  online: boolean;
  capabilities: CapabilityDescriptor[];
  vendorRef?: Object;
  acl?: DeviceAcl;
  permissions?: DevicePermissions;
}

export type StateMap = Record<string, boolean | number | string>;

export interface DeviceRevision {
  revision: number;
  updatedAt: number;
  online: boolean;
  stale: boolean;
}

export interface DeviceListResult {
  areas: Area[];
  devices: DeviceRecord[];
  states: Record<string, StateMap>;
  revisions?: Record<string, DeviceRevision>;
  environment?: Record<string, EnvironmentReading>;
  gateways?: GatewayRecord[];
  pending?: DeviceRecord[];
}

export interface EnvironmentReading {
  temperature: number;
  humidity: number;
  at: number;
  current: boolean;
}

export interface Envelope {
  v: number;
  id: string;
  seq: number;
  kind: 'req' | 'res' | 'evt';
  nonce: string;
  payload: string;
}

export interface ApiResponse<T> {
  ok: boolean;
  code?: string;
  message?: string;
  data?: T;
}

/** 与 contracts/gateway-api.d.ts 的 AcCapabilityProfile 对应 */
export interface AcCapabilityProfile {
  brand: string;
  transport: string;
  modes: string[];
  fanSpeeds: string[];
  swing: boolean;
  minTemp: number;
  maxTemp: number;
  tempStep: number;
}

export interface AccessLog {
  id: string;
  userId: string;
  method: string;
  result: string;
  note?: string;
  at: number;
}

/** 空调品牌展示名（FR-3.4：同一界面控多品牌）
 *  ArkTS 禁止无类型对象字面量，因此用 Map。 */
export const BRAND_LABEL: Map<string, string> = new Map<string, string>([
  ['gree', '格力'],
  ['midea', '美的'],
  ['haier', '海尔'],
  ['MockAir', '演示协议'],
]);

/* ---------- 请求参数类型（ArkTS 要求显式声明，禁止裸对象字面量） ---------- */

export interface LoginParams {
  name: string;
  password: string;
}

export interface DeviceIdParams {
  deviceId: string;
}

export interface ControlParams {
  deviceId: string;
  capability: string;
  value: boolean | number | string;
}

export interface AccessLogsParams {
  limit: number;
}

export interface AccessOpenParams {
  deviceId: string;
  confirm: string;
}

export interface AccessOpenReply {
  ok: boolean;
  message?: string;
}

export interface SceneRunParams {
  sceneId: string;
}

export interface GatewayAddParams {
  endpoint?: string;
  name?: string;
  expectedKind?: string;
  type?: string;
  config?: Record<string, string | number | boolean>;
}

export interface GatewayIdParams {
  gatewayId: string;
}

export interface DeviceAclParams {
  deviceId: string;
  visibleToMembers?: boolean;
  memberControls?: string[];
}

export interface DeviceRenameParams {
  deviceId: string;
  name?: string;
  areaId?: string;
}

export interface MemberCreateParams {
  name: string;
  password: string;
  role?: Role;
  displayName?: string;
}

export interface MemberUpdateParams {
  userId: string;
  role?: Role;
  displayName?: string;
  enabled?: boolean;
}

export interface MemberIdParams {
  userId: string;
}

export interface MemberResetParams {
  userId: string;
  password: string;
}

export interface ChangePasswordParams {
  oldPassword: string;
  newPassword: string;
}

export interface AutomationIdParams {
  automationId: string;
}

export interface AutomationSaveParams {
  automation: Object;
}

export interface AutomationToggleParams {
  automationId: string;
  enabled: boolean;
}

export interface AutomationAclParams {
  automationId: string;
  visibleToMembers: boolean;
  runnableByMembers: boolean;
}

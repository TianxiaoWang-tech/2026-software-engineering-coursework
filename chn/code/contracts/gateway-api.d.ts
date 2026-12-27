/**
 * contracts/gateway-api.d.ts
 * 移动端 ↔ 控制网关 通信协议契约（WebSocket over TLS + 应用层 AEAD）。
 * 冻结版本：v1.0（2026-11-01）  所有者：A（消费方：C）
 *
 * 报文分两层：
 *   外层 Envelope：明文路由信息 + 加密载荷（FR-7.4 数据层加密）
 *   内层 Request/Response/Event：业务语义
 */

import type {
  AreaId,
  Area,
  Automation,
  AutomationAcl,
  CapabilityKind,
  CapabilityValue,
  DeviceId,
  DeviceProtocol,
  DeviceRecord,
  EntityId,
  OperationResult,
  Scene,
  StateMap,
} from './model.d.ts';

/* ------------------------------------------------------------------ */
/* 外层：加密信封                                                      */
/* ------------------------------------------------------------------ */

export interface Envelope {
  /** 协议版本，当前 1 */
  v: 1;
  /** 请求/响应关联 ID；推送帧为独立 ID */
  id: string;
  /** 单调递增序号，服务端用于拒绝重放（FR-7.4） */
  seq: number;
  /** 帧类型放明文，便于网关在不解密时做限流与路由 */
  kind: 'req' | 'res' | 'evt';
  /** AES-256-GCM 随机 nonce（base64，12 字节） */
  nonce: string;
  /** 密文（base64），全部业务字段都在里面 */
  payload: string;
}

/* ------------------------------------------------------------------ */
/* 内层：业务语义                                                      */
/* ------------------------------------------------------------------ */

export type RequestMethod =
  | 'auth.login'
  | 'auth.logout'
  | 'system.hello'
  | 'area.list'
  | 'sleep.set'
  | 'home.limits'
  | 'home.summary'
  | 'guest.list'
  | 'guest.change'
  | 'device.list'
  | 'device.add'
  | 'device.remove'
  | 'device.rename'
  | 'state.get'
  | 'climate.profile'
  | 'lighting.motion.get'
  | 'lighting.motion.set'
  | 'control.set'
  | 'scene.save'
  | 'scene.remove'
  | 'automation.conflicts'
  | 'scene.list'
  | 'scene.run'
  | 'scene.retry'
  | 'scene.undo'
  | 'automation.list'
  | 'automation.save'
  | 'automation.remove'
  | 'automation.toggle'
  | 'automation.acl.set'
  | 'automation.run'
  | 'gateway.drivers'
  | 'gateway.list'
  | 'gateway.add'
  | 'gateway.remove'
  | 'gateway.refresh'
  | 'gateway.devices'
  | 'gateway.selectDevices'
  | 'access.open'
  | 'access.lock'
  | 'access.logs'
  | 'audit.list'
  | 'audit.export'
  | 'ops.upgrade.status'
  | 'ops.upgrade.stage'
  | 'ops.upgrade.apply'
  | 'ops.selfCheck';

export interface Request<T = unknown> {
  method: RequestMethod;
  params: T;
  /** 会话令牌；auth.login 时为空 */
  token?: string;
}

export interface Response<T = unknown> {
  ok: boolean;
  /** 错误码，见 ErrorCode */
  code?: ErrorCode;
  message?: string;
  data?: T;
}

/** 推送事件（服务端主动） */
export type EventName =
  | 'state.changed'
  | 'device.availability'
  | 'alarm.push'
  | 'scene.executed';

export interface EventPayload {
  event: EventName;
  at: number;
  data: unknown;
}

export type ErrorCode =
  | 'UNAUTHORIZED'    // 未登录/令牌过期
  | 'FORBIDDEN'       // 越权（FR-4.5）
  | 'NOT_FOUND'
  | 'BAD_PARAMS'
  | 'OFFLINE'         // 设备离线
  | 'TIMEOUT'         // 指令超时
  | 'UNSUPPORTED'     // 设备不支持该能力
  | 'REPLAY'          // 重放被拒
  | 'INTERNAL';

/* ------------------------------------------------------------------ */
/* 各方法参数与返回                                                     */
/* ------------------------------------------------------------------ */

export interface LoginParams { name: string; password: string }
export interface LoginResult { token: string; role: 'admin' | 'member' | 'guest'; expiresAt: number }

export interface HelloResult {
  gatewayId: string;
  version: string;
  protocolVersion: 1;
  /** 服务端公钥指纹（三层加密中的密钥层校验用） */
  keyFingerprint: string;
}

export interface GuestPassList {
  now: number;
  passes: Array<{ userId: string; deviceId: DeviceId; until: number }>;
}

export interface HomeSummary {
  at: number;
  started: number;
  online: number;
  count: number;
  todayAlerts: number;
  /** Non-admin views omit events and return -1 for runs. */
  runs: number;
  sensors: Array<{
    id: DeviceId; name: string; heat: number; wet: number; temperature: number; humidity: number; at: number; current: boolean;
    points: Array<{ time: number; valid: boolean; temp: number; rh: number }>;
  }>;
  usage: Array<{ id: DeviceId; category: 'light' | 'ac'; name: string; seconds: number }>;
  availability: Array<{ id: DeviceId; name: string; online: boolean; onlineSeconds: number;
    observedSeconds: number; outages: number }>;
  alerts: Array<{ deviceId: DeviceId; name: string; type: string; message: string; at: number; resolved: number }>;
  events: Array<{ at: number; name: string; ok: boolean; count: number; failed: number }>;
}

export interface DeviceListResult {
  areas: Area[];
  devices: Array<DeviceRecord & { guestSeconds?: number; sleepTimerId?: string; sleepDueAt?: number; sleepRemainingMs?: number }>;
  /** 每个设备的最新状态快照，避免首屏 N 次请求 */
  states: Record<DeviceId, StateMap>;
  environment?: Record<DeviceId, { temperature: number; humidity: number; at: number; current: boolean }>;
}

export interface ControlParams {
  deviceId: DeviceId;
  capability: CapabilityKind;
  value: CapabilityValue;
}

export interface SceneRunResult {
  sceneId: string; ok: boolean; elapsedMs: number;
  results: Array<{ action: string; ok: boolean; reason?: string; elapsedMs?: number; notDispatched?: boolean }>;
  undoId?: string; undoSeconds?: number; undoCount?: number;
  retryId?: string; retryIndexes?: number[];
}

export interface AccessOpenParams { deviceId: DeviceId; /** 二次确认口令或 PIN */ confirm: string }
export interface AccessOpenResult extends OperationResult { logId?: string }

/** 毫秒时间戳，包含 from，不包含 to。 */
export interface AuditRange { from?: number; to?: number; deviceId?: DeviceId; result?: 'success' | 'failure' }
export interface AuditPageParams extends AuditRange { limit?: number; beforeId?: string }
export interface AuditPageResult { logs: unknown[]; nextBeforeId?: string }
export interface AuditExportParams extends AuditRange { kind?: 'audit' | 'access' }
export interface AuditExportResult { format: 'jsonl'; count: number; content: string }

export interface StateGetParams { entityIds?: EntityId[]; deviceId?: DeviceId }
export interface StateGetResult { states: Record<EntityId, { value: CapabilityValue; updatedAt: number; stale: boolean }> }

export interface AreaListResult { areas: Area[] }

export interface AutomationSaveParams { automation: Automation }
export interface AutomationListResult { automations: Automation[] }

export interface GatewayDriverConfigField {
  key: string;
  label?: string;
  type: 'string' | 'number' | 'boolean' | 'password';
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
  protocol: DeviceProtocol;
  kind: string;
  source: 'node' | 'python';
  library?: string | null;
  configSchema: GatewayDriverConfigField[];
}

export interface GatewayDriversResult { drivers: GatewayDriverManifest[] }

export interface GatewayAddParams {
  endpoint?: string;
  name?: string;
  expectedKind?: string;
  type?: string;
  config?: Record<string, string | number | boolean>;
}

export interface ClimateProfileParams { deviceId: DeviceId }
export interface ClimateProfileResult {
  brand: string;
  transport: string;
  modes: string[];
  fanSpeeds: string[];
  swing: boolean;
  minTemp: number;
  maxTemp: number;
  tempStep: number;
}

export interface SceneListResult { scenes: Scene[] }

export interface OpsSelfCheckResult {
  at: number;
  checks: Array<{ name: string; ok: boolean; detail?: string; suggestion?: string }>;
}

export interface UpgradeStatus {
  phase: 'idle' | 'downloading' | 'staged' | 'restarting' | 'active' | 'failed' | 'rolled-back';
  current: number;
  enabled: boolean;
  canApply: boolean;
  active: { release: number } | null;
  candidate: { release: number } | null;
  updatedAt?: number;
  message?: string;
}

/** 不同方法 → 参数/返回类型的映射，供实现处做类型约束 */
export interface ApiMap {
  'auth.login': { params: LoginParams; result: LoginResult };
  'system.hello': { params: Record<string, never>; result: HelloResult };
  'area.list': { params: Record<string, never>; result: AreaListResult };
  'sleep.set': { params: { deviceId: DeviceId; seconds: number; expectedTimerId?: string }; result: { deviceId: DeviceId; remainingMs: number; timerId?: string } };
  'home.limits': { params: { deviceId: DeviceId; heat: number; wet: number }; result: { deviceId: DeviceId; heat: number; wet: number } };
  'home.summary': { params: Record<string, never>; result: HomeSummary };
  'guest.list': { params: Record<string, never>; result: GuestPassList };
  'guest.change': { params: { userId: string; deviceId: DeviceId; seconds: 0 | 30 | 1800 | 3600 }; result: GuestPassList };
  'device.list': { params: Record<string, never>; result: DeviceListResult };
  'device.add': { params: { descriptor: DeviceRecord }; result: { id: DeviceId } };
  'device.remove': { params: { deviceId: DeviceId }; result: Record<string, never> };
  'device.rename': { params: { deviceId: DeviceId; name?: string; areaId?: AreaId }; result: Record<string, never> };
  'state.get': { params: StateGetParams; result: StateGetResult };
  'climate.profile': { params: ClimateProfileParams; result: ClimateProfileResult };
  'lighting.motion.get': { params: Record<string, never>; result: { enabled: boolean } };
  'lighting.motion.set': { params: { enabled: boolean }; result: { enabled: boolean } };
  'control.set': { params: ControlParams; result: OperationResult };
  'scene.save': {
    params: { scene: Pick<Scene, 'name' | 'actions' | 'enabled'> & { id?: string };
      visibleToMembers?: boolean; runnableByMembers?: boolean };
    result: { id: string };
  };
  'scene.remove': { params: { sceneId: string }; result: { sceneId: string; removed: boolean } };
  'automation.conflicts': {
    params: { automation: Omit<Automation, 'id'> & { id?: string } };
    result: { conflicts: Array<{ name: string; deviceName: string; capability: string; at: string }> };
  };
  'scene.list': { params: Record<string, never>; result: SceneListResult };
  'scene.undo': { params: { sceneId: string; executionId: string }; result: SceneRunResult };
  'scene.retry': { params: { sceneId: string; executionId: string }; result: SceneRunResult };
  'scene.run': { params: { sceneId: string }; result: SceneRunResult };
  'automation.list': { params: Record<string, never>; result: AutomationListResult };
  'automation.save': { params: AutomationSaveParams; result: { id: string } };
  'automation.remove': { params: { automationId: string }; result: { automationId: string; removed: boolean } };
  'automation.toggle': { params: { automationId: string; enabled: boolean }; result: { automationId: string; enabled: boolean } };
  'automation.acl.set': {
    params: { automationId: string; visibleToMembers?: boolean; runnableByMembers?: boolean };
    result: { acl: AutomationAcl };
  };
  'automation.run': { params: { automationId: string }; result: { results: unknown[]; ok: boolean; skipped?: string | null } };
  'access.open': { params: AccessOpenParams; result: AccessOpenResult };
  'access.lock': { params: { deviceId: DeviceId }; result: OperationResult };
  'access.logs': { params: AuditPageParams; result: AuditPageResult };
  'audit.list': { params: AuditPageParams; result: AuditPageResult };
  'audit.export': { params: AuditExportParams; result: AuditExportResult };
  'ops.upgrade.status': { params: Record<string, never>; result: UpgradeStatus };
  'ops.upgrade.stage': { params: Record<string, never>; result: UpgradeStatus };
  'ops.upgrade.apply': { params: Record<string, never>; result: UpgradeStatus };
  'ops.selfCheck': { params: Record<string, never>; result: OpsSelfCheckResult };
}

import { gateway } from '../net/GatewayClient';
import { AutomationIdParams, AutomationRecord, DeviceRecord } from '../model/Types';

export interface TriggerDraft {
  kind: string;
  at?: string;
  weekdays?: number[];
  once?: boolean;
  entity?: string;
  on?: string;
  value?: boolean | number | string;
}

export interface EditAction {
  deviceId: string;
  capability: string;
  value: boolean | number | string;
  delayMs?: number;
}

export const WEEK: string[] = ['一', '二', '三', '四', '五', '六', '日'];

export function scheduleText(days: number[]): string {
  if (days.length === 0 || days.length === 7) return '每天';
  if (days.join(',') === '1,2,3,4,5') return '周一至周五';
  if (days.join(',') === '6,7') return '周末';
  return '周' + days.map((n: number): string => WEEK[n - 1]).join('、');
}

export function triggerText(a: AutomationRecord, devices: DeviceRecord[]): string {
  const t: TriggerDraft = a.trigger as TriggerDraft;
  if (t.kind === 'time') return scheduleText(t.weekdays ?? []) + ' ' + (t.at ?? '');
  if (t.kind === 'manual') return '手动触发';
  const id = t.entity ?? '';
  const i = id.lastIndexOf('#');
  const d = devices.find((item: DeviceRecord) => item.id === id.substring(0, i));
  const field = id.substring(i + 1);
  const label = field === 'temperature' ? '温度' : (field === 'humidity' ? '湿度' : field);
  const unit = field === 'temperature' ? '℃' : (field === 'humidity' ? '%' : '');
  const op = t.on === 'above' ? '高于' : (t.on === 'below' ? '低于' : '等于');
  const value = t.on === 'change' ? '变化' : op + (t.value ?? '') + unit;
  return (d ? d.name + ' · ' : '') + label + value;
}

const labels: Map<string, string> = new Map<string, string>([
  ['switch', '开关'], ['brightness', '亮度'], ['color_temp', '色温'], ['hvac_mode', '空调模式'],
  ['target_temp', '目标温度'], ['fan_speed', '风速'], ['swing', '摆风'], ['cool', '制冷'],
  ['heat', '制热'], ['dry', '除湿'], ['fan', '送风'], ['auto', '自动'], ['low', '低风'],
  ['medium', '中风'], ['high', '高风'], ['true', '开启'], ['false', '关闭'],
]);

export function humanName(key: string): string {
  return labels.get(key) ?? key;
}

interface RunReport {
  skipped?: string;
  ok: boolean;
  results: Object[];
}

export async function runReport(id: string): Promise<string> {
  const params: AutomationIdParams = { automationId: id };
  try {
    const res = await gateway.request<RunReport>('automation.run', params);
    if (!res.ok || !res.data) return res.message ?? '执行失败';
    if (!res.data.results || res.data.results.length === 0) return res.data.skipped ?? '未执行，请检查冷却时间或附加条件';
    return res.data.ok ? '执行成功' : '有动作执行失败，请查看看板记录';
  } catch {
    return '网关未响应，请核对执行记录';
  }
}

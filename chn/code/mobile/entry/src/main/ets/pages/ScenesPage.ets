/**
 * mobile/.../pages/ScenesPage.ets
 * 场景页：一键执行"回家 / 离家 / 睡眠"（FR-5.1 / FR-5.4）。
 */

import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceRecord, SceneRunParams } from '../model/Types';
import { promptAction, router } from '@kit.ArkUI';

import { SceneEditor, SceneDefinition, SceneList, ACTION_NAMES, operation } from './SceneEditor';

interface SceneView {
  custom: boolean;
  id: string;
  name: string;
  actionCount: number;
  enabled: boolean;
  allowedToRun: boolean;
}

interface PreviewRow {
  target: string;
  operation: string;
  warning: string;
}

interface Plan {
  id: string;
  name: string;
  rows: PreviewRow[];
  labels: Record<string, string>;
  blocked: boolean;
  risk: boolean;
  signature: string;
}

interface ActionResult {
  action: string;
  ok: boolean;
  elapsedMs?: number;
  reason?: string;
}

interface ExecutionRequest {
  sceneId: string;
  executionId: string;
}

interface SceneResult {
  undoId?: string;
  undoSeconds?: number;
  undoCount?: number;
  retryId?: string;
  retryIndexes?: number[];
  results: ActionResult[];
  elapsedMs: number;
}

const FAILURES: Map<string, string> = new Map<string, string>([
  ['offline', '设备离线，指令未下发'], ['timeout', '设备响应超时，请核对当前状态'],
  ['unsupported', '设备不支持此动作'], ['forbidden', '权限已改变或未授权'],
  ['changed', '设备在场景执行后有调整，已跳过该设备'],
  ['unconfirmed', '设备未确认恢复，请核对当前状态']
]);

@Entry
@Component
struct ScenesPage {
  @State scenes: SceneView[] = [];
  @State editing: boolean = false;
  @State editId: string = '';
  @State running: string = '';
  @State plan: Plan | null = null;
  @State labels: Record<string, string> = {};
  @State lastScene: string = '';
  @State undoId: string = '';
  @State undoLeft: number = 0;
  @State undoCount: number = 0;
  @State confirmUndo: boolean = false;
  @State undoReport: boolean = false;
  private undoDeadline: number = 0;
  private undoTimer: number = -1;
  private receiptSceneId: string = '';
  @State retryId: string = '';
  @State pendingRows: string[] = [];
  @State confirming: boolean = false;
  @State retryMessage: string = '';
  @State results: ActionResult[] = [];
  @State elapsedMs: number = 0;
  @State failure: string = '';
  @State loadMessage: string = '正在读取场景…';
  private scroller: Scroller = new Scroller();
  private unsubscribe: (() => void) | null = null;
  private generation: number = 0;

  aboutToAppear(): void {
    this.unsubscribe = gateway.subscribe((event: string) => {
      if (event === 'state.snapshot' || event === 'gateway.reconnected') {
        this.generation++;
        this.plan = null;
        this.labels = {};
        this.lastScene = '';
        this.clearUndo();
        this.retryId = '';
        this.refresh();
      }
    });
    const params = router.getParams() as SceneRunParams | undefined;
    this.refresh(params?.sceneId);
  }

  aboutToDisappear(): void {
    this.generation++;
    this.clearUndo();
    this.unsubscribe?.();
    this.unsubscribe = null;
  }

  async refresh(previewId?: string): Promise<void> {
    const generation = this.generation;
    try {
      const res = await gateway.request<SceneList>('scene.list');
      if (generation !== this.generation) return;
      if (!res.ok || !res.data) {
        this.loadMessage = res.message ?? '场景读取失败';
        return;
      }
      const views: SceneView[] = [];
      for (const s of res.data.scenes) {
        const view: SceneView = {
          custom: s.custom === true,
          id: s.id,
          name: s.name,
          actionCount: s.actions?.length ?? 0,
          enabled: s.enabled,
          allowedToRun: gateway.role !== 'guest' && s.allowedToRun !== false,
        };
        views.push(view);
      }
      this.scenes = gateway.isAdmin ? views.filter((v: SceneView) => v.custom)
        .concat(views.filter((v: SceneView) => !v.custom)) : views;
      this.loadMessage = '暂无可见场景';
      if (previewId && views.some((v: SceneView) => v.id === previewId && v.enabled && v.allowedToRun)) {
        this.prepare(previewId, false);
      }
    } catch {
      this.loadMessage = '网关连接异常，无法读取场景';
    }
  }

  private async readPlan(id: string): Promise<Plan | null> {
    const res = await gateway.request<SceneList>('scene.list');
    const scene = res.data?.scenes.find((s: SceneDefinition): boolean => s.id === id);
    if (!res.ok || !scene || !scene.enabled || scene.allowedToRun === false || !scene.actions?.length) return null;
    const data = await gateway.loadDevices();
    if (!data) return null;
    const plan: Plan = { id: id, name: scene.name, rows: [], labels: {}, blocked: false, risk: false, signature: '' };
    for (const action of scene.actions) {
      const d = data.devices.find((item: DeviceRecord): boolean => item.id === action.deviceId);
      const row: PreviewRow = { target: '不可见或已移除的设备', operation: '', warning: '' };
      if (!d) {
        plan.blocked = true;
        row.warning = '无法核对';
      } else {
        row.target = d.name;
        const cap = d.capabilities.find((c: CapabilityDescriptor): boolean => c.kind === action.capability);
        if (!cap || cap.role === 'setting' || !cap.writable || (gateway.isAdmin ? cap.allowed === false : cap.allowed !== true)) {
          plan.blocked = true;
          row.warning = '无权限或不支持';
        } else {
          row.operation = operation(action);
          plan.labels[`${action.deviceId}.${action.capability}`] =
            d.name + ' · ' + (ACTION_NAMES.get(action.capability) ?? '设备动作');
          // 调整亮度可能同时打开灯，网关撤销时会单独恢复电源。
          if (d.category === 'light' || d.category === 'ac') {
            plan.labels[d.id + '.switch'] = d.name + ' · 开关';
          }
          if (d.category === 'lock' || action.capability === 'lock') {
            row.warning = '请到门禁页单独确认';
            plan.blocked = true;
          } else if (!d.online || data.revisions?.[d.id]?.online === false) {
            row.warning = '离线';
            plan.risk = true;
          } else if (data.revisions?.[d.id]?.stale) {
            row.warning = '状态已过期';
            plan.risk = true;
          }
        }
      }
      plan.rows.push(row);
    }
    // 比较预览和确认两次读取，避免执行用户尚未见过的动作。
    plan.signature = JSON.stringify(scene.actions) + JSON.stringify(plan);
    return plan;
  }

  private successCount(): number {
    return this.results.filter((r: ActionResult): boolean => r.ok === true).length;
  }

  private runLabel(s: SceneView): string {
    if (gateway.role === 'guest') return '访客只读';
    if (this.running === s.id) return '处理中…';
    if (!s.enabled) return '已停用';
    if (!s.allowedToRun) return '权限不足';
    return '预览';
  }

  async prepare(id: string, confirm: boolean): Promise<void> {
    if (this.running !== '') return;
    if (this.guest()) {
      promptAction.showToast({ message: '访客不能执行场景' });
      return;
    }
    const scene: SceneView | undefined = this.scenes.find((s: SceneView): boolean => s.id === id);
    if (!scene) return;
    if (!scene.enabled) {
      promptAction.showToast({ message: '该场景已被管理员停用' });
      return;
    }
    if (!scene.allowedToRun) {
      promptAction.showToast({ message: '权限不足：管理员未开放该场景' });
      return;
    }
    const generation = this.generation;
    const previous = this.plan;
    this.running = id;
    try {
      const next = await this.readPlan(id);
      if (generation !== this.generation || this.guest()) return;
      if (!next) {
        this.plan = null;
        promptAction.showToast({ message: '无法核对场景或权限，未执行' });
        this.refresh();
        return;
      }
      if (!confirm || !previous || next.blocked || previous.signature !== next.signature) {
        this.confirmUndo = false;
        this.confirming = false;
        this.plan = next;
        this.scroller.scrollEdge(Edge.Top);
        if (confirm) promptAction.showToast({ message: '场景或设备状态有变化，请重新核对' });
        return;
      }
      this.labels = next.labels;
      this.plan = null;
      await this.run(scene, generation, next.rows);
    } catch {
      this.plan = null;
      promptAction.showToast({ message: '预览读取失败，请检查连接' });
    } finally {
      this.running = '';
    }
  }

  private guest(): boolean {
    return gateway.role === 'guest';
  }

  private clearUndo(): void {
    if (this.undoTimer >= 0) clearInterval(this.undoTimer);
    this.undoTimer = -1;
    this.undoDeadline = 0;
    this.undoId = '';
    this.undoLeft = 0;
    this.undoCount = 0;
    this.confirmUndo = false;
  }

  private tickUndo(): void {
    if (!this.undoDeadline) return;
    const left = Math.ceil((this.undoDeadline - Date.now()) / 1000);
    if (left <= 0) {
      this.clearUndo();
      return;
    }
    this.undoLeft = left;
  }

  private offerUndo(data: SceneResult): void {
    if (!data.undoId || this.guest() || data.undoCount === 0) return;
    const seconds = data.undoSeconds ?? 60;
    if (!Number.isFinite(seconds) || seconds <= 0) return;
    this.undoId = data.undoId;
    this.undoCount = data.undoCount ?? 0;
    this.undoDeadline = Date.now() + seconds * 1000;
    this.undoTimer = setInterval(() => this.tickUndo(), 1000);
    this.tickUndo();
  }

  private async undo(): Promise<void> {
    if (this.running || !this.confirmUndo || !this.undoId || this.guest()) return;
    if (this.undoDeadline && Date.now() >= this.undoDeadline) {
      this.clearUndo();
      promptAction.showToast({ message: '已超过撤销时限' });
      return;
    }
    const generation = this.generation;
    const params: ExecutionRequest = { sceneId: this.receiptSceneId, executionId: this.undoId };
    this.running = this.receiptSceneId;
    this.clearUndo();
    // 撤销发出后即使回执丢失，也不能再次提交相反方向的补做。
    this.retryId = '';
    this.confirming = false;
    this.pendingRows = [];
    this.retryMessage = '正在撤销，请稍候…';
    try {
      const res = await gateway.request<SceneResult>('scene.undo', params);
      if (generation !== this.generation) return;
      if (res.ok && res.data && res.data.results?.length > 0) {
        this.retryMessage = '';
        this.results = res.data.results;
        this.elapsedMs = res.data.elapsedMs;
        this.undoReport = true;
        this.scroller.scrollEdge(Edge.Top);
      } else {
        this.retryMessage = res.message ?? '未确认撤销结果，请检查设备状态';
      }
    } catch {
      if (generation === this.generation) this.retryMessage = '未收到撤销回执，请检查设备状态';
    } finally {
      this.running = '';
    }
  }

  private async retry(): Promise<void> {
    if (this.running || !this.retryId || this.guest()) return;
    const generation = this.generation;
    this.running = this.receiptSceneId;
    this.retryMessage = '';
    try {
      const params: ExecutionRequest = { sceneId: this.receiptSceneId, executionId: this.retryId };
      const res = await gateway.request<SceneResult>('scene.retry', params);
      if (generation !== this.generation) return;
      if (res.ok && res.data && res.data.results.length > 0) {
        this.clearUndo();
        this.results = res.data.results;
        this.elapsedMs = res.data.elapsedMs;
        this.lastScene += '（补做）';
        this.retryId = '';
        this.scroller.scrollEdge(Edge.Top);
      } else {
        this.retryMessage = res.message ?? '未确认补做结果，请检查设备状态';
        if (res.code !== 'OFFLINE') {
          this.retryId = '';
          this.clearUndo();
        }
      }
    } catch {
      this.retryMessage = '未收到回执，请先核对设备状态';
      this.retryId = '';
      this.clearUndo();
    } finally {
      this.running = '';
      this.confirming = false;
    }
  }

  private async run(scene: SceneView, generation: number, rows: PreviewRow[]): Promise<void> {
    this.clearUndo();
    this.undoReport = false;
    this.receiptSceneId = scene.id;
    this.retryId = '';
    this.retryMessage = '';
    this.confirming = false;
    this.lastScene = '';
    this.failure = '';
    this.results = [];
    try {
      const runParams: SceneRunParams = { sceneId: scene.id };
      const res = await gateway.request<SceneResult>('scene.run', runParams);
      if (generation !== this.generation) return;
      if (res.ok && res.data && res.data.results?.length > 0) {
        this.results = res.data.results;
        this.elapsedMs = res.data.elapsedMs;
        this.offerUndo(res.data);
        if (res.data.retryId && res.data.retryIndexes?.length) {
          this.retryId = res.data.retryId;
          this.pendingRows = res.data.retryIndexes.map((i: number) => rows[i].target + ' · ' + rows[i].operation);
        }
      } else {
        this.failure = res.code === 'FORBIDDEN' ? '权限已变更，网关拒绝执行' : '未收到动作结果，请核对设备状态';
      }
    } catch {
      this.failure = '网关通信异常，执行结果尚未确认，请先核对设备状态。';
    } finally {
      if (generation === this.generation) {
        this.lastScene = scene.name;
        this.scroller.scrollEdge(Edge.Top);
      }
    }
  }

  @Builder
  preview(plan: Plan) {
    Column({ space: 12 }) {
      Text(`${plan.name} · 执行预览`).fontSize(17).fontWeight(FontWeight.Bold).fontColor('#182E49')
      ForEach(plan.rows, (row: PreviewRow, index: number) => {
        Row({ space: 10 }) {
          Text((index + 1).toString()).fontSize(12).fontColor('#3468DF')
            .textAlign(TextAlign.Center).width(22).height(22).borderRadius(11).backgroundColor('#EAF0FF')
          Column({ space: 3 }) {
            Text(row.target).fontSize(14).fontWeight(FontWeight.Medium).fontColor('#182E49')
            if (row.operation !== '') {
              Text(row.operation).fontSize(13).fontColor('#526B85')
            }
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          if (row.warning !== '') {
            Text(row.warning).fontSize(12).fontColor('#B42318').constraintSize({ maxWidth: '42%' })
          }
        }.width('100%')
      }, (row: PreviewRow, index: number) => index.toString() + JSON.stringify(row))
      if (plan.blocked || plan.risk) {
        Text(plan.blocked ? '有动作无法授权或需要单独确认，未执行任何操作。' :
          '部分设备离线或状态已过期，执行时可能只有部分动作成功。')
          .fontSize(12).fontColor('#B42318').padding(10).backgroundColor('#FFF2EB').borderRadius(10).width('100%')
      }
      Row({ space: 8 }) {
        Button('取消').fontSize(14).backgroundColor('#F1F3F7').fontColor('#526B85')
          .layoutWeight(1).enabled(this.running === '').onClick(() => { this.plan = null; })
        Button(plan.blocked ? '暂不可执行' : (plan.risk ? '仍要执行' : '确认执行')).fontSize(14)
          .backgroundColor(plan.blocked ? '#98A2B3' : (plan.risk ? '#B94A29' : '#3468DF'))
          .layoutWeight(2).enabled(!plan.blocked && this.running === '')
          .onClick(() => this.prepare(plan.id, true))
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(Color.White).borderRadius(16)
  }

  @Builder
  undoControls() {
    Column({ space: 8 }) {
      Row() {
        Text(this.undoCount > 0 ? `可撤销 ${this.undoCount} 项` : '可撤销本次场景')
          .fontWeight(FontWeight.Bold).fontSize(14).fontColor('#182E49').layoutWeight(1)
        if (this.undoLeft > 0) {
          Text(`剩余 ${this.undoLeft} 秒`).fontSize(13).fontColor('#3468DF')
        }
      }.width('100%')
      Text('恢复执行前的设置，跳过后来调整过的设备。')
        .fontSize(12).fontColor('#526B85')
      if (this.confirmUndo) {
        Text(this.retryId ? '撤销后将不能补做本次未下发的动作。确认撤销？' : '确认撤销本次场景？')
          .fontSize(13).fontColor('#B94A29')
        Row({ space: 8 }) {
          Button('取消').height(34).fontSize(13).backgroundColor('#FFFFFF').fontColor('#526B85')
            .enabled(!this.running).onClick(() => { this.confirmUndo = false; })
          Button('确认撤销').height(34).fontSize(13).backgroundColor('#B94A29').layoutWeight(1)
            .enabled(!this.running).onClick(() => this.undo())
        }.width('100%')
      } else {
        Button('撤销本次场景').height(34).fontSize(13).width('100%').backgroundColor('#3468DF')
          .enabled(!this.running).onClick(() => { this.confirmUndo = true; })
      }
    }.width('100%').padding(12).alignItems(HorizontalAlign.Start).backgroundColor('#EEF4FF').borderRadius(12)
  }

  @Builder
  receipt() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(`${this.lastScene} · ${this.undoReport ? '撤销结果' : '本次执行'}`)
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
        if (this.failure === '') {
          Text(`耗时 ${this.elapsedMs} ms`).fontSize(12).fontColor('#5A6476')
        }
      }.width('100%')
      if (this.failure !== '') {
        Text(this.failure).fontSize(13).fontColor('#B42318')
      } else {
        Text(`${this.successCount()} / ${this.results.length} ${this.undoReport ? '项已恢复' : '个动作成功'}`)
          .fontSize(17).fontWeight(FontWeight.Bold)
          .fontColor(this.successCount() === this.results.length ? '#14785A' : '#B42318')
        if (this.undoId && !this.confirming) {
          this.undoControls()
        }
        ForEach(this.results, (result: ActionResult) => {
          Column({ space: 4 }) {
            Row({ space: 6 }) {
              Text(this.labels[result.action] ?? '设备动作')
                .fontSize(13).fontColor('#344054').layoutWeight(1)
              if (result.elapsedMs !== undefined) {
                Text(`${result.elapsedMs} ms`).fontSize(11).fontColor('#667085')
              }
              Text(result.ok ? (this.undoReport ? '已恢复' : '成功') : (result.reason === 'changed' ? '已跳过' : '失败'))
                .fontSize(11).fontWeight(FontWeight.Medium)
                .fontColor(result.ok ? '#14785A' : '#B42318')
                .backgroundColor(result.ok ? '#EAF7F1' : '#FEE4E2')
                .padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(9)
            }.width('100%')
            if (!result.ok) {
              Text(FAILURES.get(result.reason ?? '') ?? '网关未确认成功，请检查设备状态')
                .fontSize(12).fontColor('#B42318')
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
        }, (r: ActionResult, index: number) => `${this.undoReport}:${index}:${r.action}:${r.ok}:${r.elapsedMs}:${r.reason}`)
        if (this.retryMessage.length > 0) {
          Text(this.retryMessage).fontSize(13).fontColor('#B42318')
        }
        if (this.retryId.length > 0 && !this.confirmUndo) {
          if (this.confirming) {
            Text('仅补做以下动作，已成功的操作保持不变').fontSize(13).fontColor('#526B85')
            if (this.undoId) {
              Text('补做后将不能撤销本次场景。').fontSize(12).fontColor('#B94A29')
            }
            ForEach(this.pendingRows, (line: string) => {
              Text(line).fontSize(14).fontColor('#182E49')
            })
            Row({space: 8}) {
              Button('取消').fontSize(13).height(35).backgroundColor('#F1F3F7').fontColor('#526B85')
                .enabled(!this.running).onClick(() => { this.confirming = false; })
              Button('确认补做').fontSize(13).height(35).layoutWeight(1).backgroundColor('#087C72')
                .enabled(!this.running).onClick(() => this.retry())
            }.width('100%')
          } else {
            Text('设备恢复后，可在首次执行结束后 5 分钟内补做。').fontSize(12).fontColor('#526B85')
            Button(`仅补做未下发的 ${this.pendingRows.length} 项`).fontSize(14).height(36).width('100%')
              .backgroundColor('#087C72').enabled(!this.running).onClick(() => { this.confirming = true; })
          }
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16)
    .backgroundColor(Color.White).borderRadius(16)
  }

  private openEditor(id: string): void {
    if (!gateway.isAdmin || this.running || this.editing) return;
    this.plan = null;
    this.confirming = false;
    this.confirmUndo = false;
    this.editId = id;
    this.editing = true;
  }

  private closeEditor(changed: boolean): void {
    this.editing = false;
    if (changed) {
      if (this.receiptSceneId === this.editId) {
        this.clearUndo();
        this.retryId = '';
        this.pendingRows = [];
        this.lastScene = '';
      }
      this.generation++;
      this.refresh();
    }
  }

  build() {
    Column() {
      if (this.editing && gateway.isAdmin) {
        SceneEditor({ sceneId: this.editId, onClose: (changed: boolean) => this.closeEditor(changed) })
      } else {
        this.sceneList()
      }
    }.width('100%').height('100%')
  }

  @Builder
  sceneList() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('场景').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.scenes.length} 个可见场景 · 先预览，再执行`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (gateway.isAdmin) {
          Button('+ 新建场景').fontSize(13).height(34).backgroundColor('#3468DF')
            .enabled(!this.running).onClick(() => this.openEditor(''))
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 10 })

      if (this.scenes.length === 0) {
        Text(this.loadMessage)
          .fontSize(13).fontColor('#8A94A6').width('100%').textAlign(TextAlign.Center).margin({ top: 48 })
      } else {
        List({ space: 12, scroller: this.scroller }) {
          // Rebuild the confirmation button whenever a recheck changes the plan.
          ForEach(this.plan ? [this.plan] : [], (item: Plan) => {
            ListItem() {
              this.preview(item)
            }
          }, (item: Plan) => item.signature)
          if (this.lastScene !== '' && !this.plan) {
            ListItem() {
              this.receipt()
            }
          }
          ForEach(this.scenes, (s: SceneView) => {
            ListItem() {
              Row({ space: 12 }) {
                Text('✦')
                  .fontSize(18).fontColor('#FFFFFF')
                  .width(40).height(40).textAlign(TextAlign.Center)
                  .backgroundColor('#9575CD').borderRadius(12)
                Column({ space: 4 }) {
                  Text(s.name).fontSize(16).fontWeight(FontWeight.Bold).fontColor('#1F2937')
                  Text(`${gateway.isAdmin ? (s.custom ? '自定义 · ' : '内置 · ') : ''}${s.actionCount} 个动作 · ${s.enabled ? '已启用' : '已停用'}${s.allowedToRun || gateway.role === 'guest' ? '' : ' · 权限不足'}`)
                    .fontSize(11).fontColor(s.allowedToRun ? '#7B8494' : '#B42318')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                if (gateway.isAdmin && s.custom) {
                  Button('编辑').height(34).fontSize(12).padding({ left: 10, right: 10 })
                    .fontColor('#3468DF').backgroundColor('#EAF0FF')
                    .enabled(!this.running).onClick(() => this.openEditor(s.id))
                }
                Button(this.runLabel(s))
                  .height(34).fontSize(12).padding({ left: 12, right: 12 })
                  .backgroundColor(s.allowedToRun && s.enabled ? '#4C7DF0' : '#F1F3F7')
                  .fontColor(s.allowedToRun && s.enabled ? '#FFFFFF' : '#8A94A6')
                  .enabled(this.running === '' && s.enabled && s.allowedToRun)
                  .onClick(() => this.prepare(s.id, false))
              }
              .width('100%')
              .padding(16)
              .backgroundColor(Color.White)
              .borderRadius(16)
            }
          }, (s: SceneView) => JSON.stringify(s))
        }
        .layoutWeight(1)
        .width('100%')
        .padding({ left: 16, right: 16 })
        .scrollBar(BarState.Off)
      }

      Text('执行结果来自网关，设备当前状态请在设备页查看')
        .fontSize(11).fontColor('#9AA3B2')
        .width('100%').textAlign(TextAlign.Center)
        .padding({ top: 10, bottom: 16 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F4F6FB')
  }
}

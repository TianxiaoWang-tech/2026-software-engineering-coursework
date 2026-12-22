/**
 * mobile/.../pages/ScenesPage.ets
 * 场景页：一键执行"回家 / 离家 / 睡眠"（FR-5.1 / FR-5.4）。
 */

import { gateway } from '../net/GatewayClient';
import { SceneRunParams } from '../model/Types';
import { promptAction } from '@kit.ArkUI';

interface SceneView {
  id: string;
  name: string;
  actionCount: number;
  enabled: boolean;
  allowedToRun: boolean;
}

/** 网关返回的场景原始结构（actions 只取长度） */
interface SceneRaw {
  id: string;
  name: string;
  actions?: Object[];
  enabled: boolean;
  allowedToRun?: boolean;
}

@Entry
@Component
struct ScenesPage {
  @State scenes: SceneView[] = [];
  @State running: string = '';

  aboutToAppear(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    const res = await gateway.request<Record<string, Object>>('scene.list');
    if (res.ok && res.data) {
      const raw = res.data['scenes'] as SceneRaw[];
      const views: SceneView[] = [];
      for (const s of raw) {
        const actions: Object[] | undefined = s.actions;
        const view: SceneView = {
          id: s.id,
          name: s.name,
          actionCount: actions ? actions.length : 0,
          enabled: s.enabled,
          allowedToRun: s.allowedToRun !== false,
        };
        views.push(view);
      }
      this.scenes = views;
    }
  }

  private runLabel(s: SceneView): string {
    if (gateway.role === 'guest') return '访客只读';
    if (this.running === s.id) return '执行中…';
    if (!s.enabled) return '已停用';
    if (!s.allowedToRun) return '权限不足';
    return '执行';
  }

  async run(id: string): Promise<void> {
    if (this.running !== '') return;
    if (gateway.role === 'guest') {
      promptAction.showToast({ message: '权限不足：访客为只读角色' });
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
    this.running = id;
    try {
      const runParams: SceneRunParams = { sceneId: id };
      const res = await gateway.request<Record<string, Object>>('scene.run', runParams);
      if (res.ok) {
        const results = res.data?.['results'] as Object[] | undefined;
        const failed = (results ?? []).filter((r) => (r as Record<string, boolean>)['ok'] === false).length;
        promptAction.showToast({ message: failed === 0 ? '场景执行完成' : `${failed} 个动作失败` });
      } else {
        promptAction.showToast({ message: res.message ?? '执行失败' });
      }
    } finally {
      this.running = '';
    }
  }

  build() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('场景').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.scenes.length} 个可见场景 · 一键执行组合动作`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 10 })

      if (this.scenes.length === 0) {
        Text('暂无可见场景')
          .fontSize(13).fontColor('#8A94A6').width('100%').textAlign(TextAlign.Center).margin({ top: 48 })
      } else {
        List({ space: 12 }) {
          ForEach(this.scenes, (s: SceneView) => {
            ListItem() {
              Row({ space: 12 }) {
                Text('✦')
                  .fontSize(18).fontColor('#FFFFFF')
                  .width(40).height(40).textAlign(TextAlign.Center)
                  .backgroundColor('#9575CD').borderRadius(12)
                Column({ space: 4 }) {
                  Text(s.name).fontSize(16).fontWeight(FontWeight.Bold).fontColor('#1F2937')
                  Text(`${s.actionCount} 个动作 · ${s.enabled ? '已启用' : '已停用'}${s.allowedToRun ? '' : ' · 权限不足'}`)
                    .fontSize(11).fontColor(s.allowedToRun ? '#7B8494' : '#B42318')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Button(this.runLabel(s))
                  .height(34).fontSize(12).padding({ left: 12, right: 12 })
                  .backgroundColor(s.allowedToRun && s.enabled ? '#4C7DF0' : '#F1F3F7')
                  .fontColor(s.allowedToRun && s.enabled ? '#FFFFFF' : '#8A94A6')
                  .enabled(this.running === '' && s.enabled && s.allowedToRun)
                  .onClick(() => this.run(s.id))
              }
              .width('100%')
              .padding(16)
              .backgroundColor(Color.White)
              .borderRadius(16)
            }
          }, (s: SceneView) => `${s.id}:${s.enabled ? 1 : 0}:${s.allowedToRun ? 1 : 0}`)
        }
        .layoutWeight(1)
        .width('100%')
        .padding({ left: 16, right: 16 })
        .scrollBar(BarState.Off)
      }

      Text('自动化规则（定时/状态触发）由网关执行，断网亦有效')
        .fontSize(11).fontColor('#9AA3B2')
        .width('100%').textAlign(TextAlign.Center)
        .padding({ top: 10, bottom: 16 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F4F6FB')
  }
}

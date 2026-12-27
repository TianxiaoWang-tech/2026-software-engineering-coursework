/**
 * 管理员：自动化。
 * 新建与编辑共用详情页，避免两处表单对同一触发方式产生不同解释。
 */

import { promptAction } from '@kit.ArkUI';
import { router } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { runReport, triggerText, humanName } from './AutomationRules';
import { AutomationRecord, DeviceListResult, DeviceRecord } from '../model/Types';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

interface RuleCheck { automation: AutomationRecord }
interface Collision { name: string; deviceName: string; capability: string; at: string }
interface CheckResult { conflicts: Collision[] }

@Component
export struct AdminAutomationTab {
  @Prop @Watch('onRefreshTokenChanged') refreshToken: number = 0;
  @State toggling: boolean = false;
  @State refreshSwitch: number = 0;
  @State automations: AutomationRecord[] = [];
  @State devices: DeviceRecord[] = [];
  aboutToAppear(): void {
    this.reload();
  }

  onRefreshTokenChanged(): void {
    this.reload();
  }

  async reload(): Promise<void> {
    try {
      const data: DeviceListResult | undefined = await gateway.loadDevices();
      if (data) {
        this.devices = data.devices;
      }
      this.automations = await gateway.listAutomations();
    } catch (e) {
      // ignore
    }
  }

  async toggle(a: AutomationRecord, enabled: boolean): Promise<void> {
    if (this.toggling || enabled === a.enabled) return;
    this.toggling = true;
    try {
      if (enabled) {
        const params: RuleCheck = { automation: a };
        const res = await gateway.request<CheckResult>('automation.conflicts', params);
        if (!res.ok || !res.data) {
          promptAction.showToast({ message: '无法核对规则，请刷新后重试' });
          return;
        }
        if (res.data.conflicts.length > 0) {
          const conflict = res.data.conflicts[0];
          const answer = await promptAction.showDialog({
            title: '发现可能冲突的规则',
            message: `${conflict.at}，与“${conflict.name}”对${conflict.deviceName}的${humanName(conflict.capability)}设置不同。`,
            buttons: [{ text: '保持停用', color: '#3468DF' }, { text: '仍然启用', color: '#B42318' }]
          });
          if (answer.index !== 1) return;
        }
      }
      if (!await gateway.toggleAutomation(a.id, enabled)) {
        promptAction.showToast({ message: '启用状态保存失败' });
      }
    } catch {
      promptAction.showToast({ message: '请核对规则状态' });
    } finally {
      await this.reload();
      this.refreshSwitch++;
      this.toggling = false;
    }
  }

  async remove(a: AutomationRecord): Promise<void> {
    const ok: boolean = await gateway.removeAutomation(a.id);
    if (ok) this.reload();
  }

  async runNow(a: AutomationRecord): Promise<void> {
    promptAction.showToast({ message: await runReport(a.id) });
    this.reload();
  }

  private openDetail(id: string, copy: boolean = false): void {
    AppStorage.setOrCreate<string>('selectedAutomationId', copy ? '' : id);
    AppStorage.setOrCreate<string>('automationTemplateId', copy ? id : '');
    router.pushUrl({ url: 'pages/AdminAutomationDetailPage' });
  }

  private aclVisible(a: AutomationRecord): boolean {
    return a.acl ? a.acl.visibleToMembers : true;
  }

  private aclRunnable(a: AutomationRecord): boolean {
    return a.acl ? a.acl.runnableByMembers : false;
  }

  async setAcl(a: AutomationRecord, visible: boolean, runnable: boolean): Promise<void> {
    const ok: boolean = await gateway.setAutomationAcl(a.id, visible, runnable);
    if (ok) this.reload();
    else promptAction.showToast({ message: '权限保存失败' });
  }

  @Builder
  automationCard(a: AutomationRecord) {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Text('⚡')
          .fontSize(16).width(38).height(38).textAlign(TextAlign.Center)
          .backgroundColor('#EEF3FF').borderRadius(12)
        Column({ space: 2 }) {
          Text(a.name).fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${triggerText(a, this.devices)} · ${(a.actions ?? []).length} 个动作` +
            (a.conditions?.length ? ` · ${a.conditions.length} 个条件` : ''))
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: a.enabled })
          .enabled(!this.toggling)
          .onChange((on: boolean) => this.toggle(a, on))
      }
      .width('100%')
      Column({ space: 6 }) {
        Row() {
          Text('普通用户可见').fontSize(12).fontColor('#5A6476').layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.aclVisible(a) })
            .onChange((on: boolean) => this.setAcl(a, on, this.aclRunnable(a)))
        }
        .width('100%')
        Row() {
          Text('普通用户可运行').fontSize(12).fontColor('#5A6476').layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.aclRunnable(a) })
            .onChange((on: boolean) => this.setAcl(a, this.aclVisible(a), on))
        }
        .width('100%')
      }
      .width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundColor('#F7F9FD').borderRadius(12)
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        Button('详情 / 编辑').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.openDetail(a.id))
        Button('复制').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#E1F6F0').fontColor('#087C72')
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.openDetail(a.id, true))
        Button('立即执行').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.runNow(a))
        Button('删除').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#FEE4E2').fontColor('#B42318')
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.remove(a))
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(16)
  }

  build() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('自动化').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.automations.length} 条规则 · 定时 / 温湿度 / 手动`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('场景管理').fontSize(12).height(36).padding({ left: 12, right: 12 })
          .fontColor('#087C72').backgroundColor('#DDF6EF').margin({ right: 6 })
          .onClick(() => { router.pushUrl({ url: 'pages/ScenesPage' }); })
        Button('+ 新建').fontSize(12).height(36).padding({ left: 14, right: 14 }).backgroundColor(ACCENT)
          .onClick(() => this.openDetail(''))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          ForEach(this.automations, (a: AutomationRecord) => {
            this.automationCard(a)
          }, (a: AutomationRecord) => a.id + ':' + (a.enabled ? '1' : '0') + ':' + a.name
            + ':' + (this.aclVisible(a) ? '1' : '0') + ':' + (this.aclRunnable(a) ? '1' : '0')
            + ':' + triggerText(a, this.devices) + ':' + JSON.stringify(a.actions) + ':' + JSON.stringify(a.conditions) + ':' + this.refreshSwitch)
          if (this.automations.length === 0) {
            Text('还没有自动化，点击右上角“+ 新建”').fontSize(13).fontColor('#8A94A6')
              .width('100%').textAlign(TextAlign.Center).margin({ top: 40 })
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%').height('100%').backgroundColor(BG)
  }
}

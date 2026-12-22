/**
 * 管理员：选择某个设备网关下要接入中心网关的设备。
 * 未选中的设备不会进入中心网关 Registry，也不会推送给客户端。
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { GatewayDeviceOption, GatewayDeviceList } from '../model/Types';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

@Entry
@Component
struct AdminGatewayDevicesPage {
  @State gatewayId: string = '';
  @State gatewayName: string = '';
  @State devices: GatewayDeviceOption[] = [];
  @State selected: Record<string, boolean> = {};
  @State loading: boolean = true;
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.gatewayId = AppStorage.get<string>('selectedGatewayId') ?? '';
    this.gatewayName = AppStorage.get<string>('selectedGatewayName') ?? '设备网关';
    this.reload();
  }

  async reload(): Promise<void> {
    try {
      const data: GatewayDeviceList | undefined = await gateway.getGatewayDevices(this.gatewayId);
      if (!data) return;
      this.devices = data.devices;
      const next: Record<string, boolean> = {};
      for (const device of data.devices) next[device.id] = device.selected;
      this.selected = next;
      this.loading = false;
    } catch (e) {
      promptAction.showToast({ message: '设备列表加载失败' });
    }
  }

  private toggle(id: string, on: boolean): void {
    const next: Record<string, boolean> = {};
    for (const key of Object.keys(this.selected)) next[key] = this.selected[key];
    next[id] = on;
    this.selected = next;
  }

  private selectedIds(): string[] {
    const ids: string[] = [];
    for (const device of this.devices) {
      if (this.selected[device.id] === true) ids.push(device.id);
    }
    return ids;
  }

  async save(): Promise<void> {
    if (this.busy) return;
    const ids: string[] = this.selectedIds();
    if (ids.length === 0) {
      promptAction.showToast({ message: '至少选择一台设备' });
      return;
    }
    this.busy = true;
    try {
      const updated = await gateway.selectGatewayDevices(this.gatewayId, ids);
      if (updated) {
        promptAction.showToast({ message: '设备选择已保存' });
        router.back();
      } else {
        promptAction.showToast({ message: '保存失败' });
      }
    } finally {
      this.busy = false;
    }
  }

  private categoryLabel(category: string): string {
    if (category === 'light') return '灯光';
    if (category === 'ac') return '空调';
    if (category === 'sensor') return '传感器';
    if (category === 'lock') return '门锁';
    return category;
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Button('←').fontSize(16).width(38).height(38).padding(0)
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .onClick(() => router.back())
        Column({ space: 1 }) {
          Text('设备选择').fontSize(20).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(this.gatewayName).fontSize(10).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%').padding({ left: 16, right: 16, top: 14, bottom: 10 })

      if (this.loading) {
        Text('正在读取设备清单…').fontSize(13).fontColor('#8A94A6').margin({ top: 40 })
      } else {
        Scroll() {
          Column({ space: 10 }) {
            Text('只接入选中的设备；取消选择后，该设备会从中心网关移除。')
              .fontSize(11).fontColor('#7B8494').width('100%')
            ForEach(this.devices, (device: GatewayDeviceOption) => {
              Row({ space: 10 }) {
                Column({ space: 4 }) {
                  Text(device.name).fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937')
                  Text(`${this.categoryLabel(device.category)} · ${device.id}`)
                    .fontSize(10).fontColor('#9AA3B2')
                  Text(device.imported ? '已接入中心网关' : '未接入')
                    .fontSize(10)
                    .fontColor(device.imported ? '#1D9A6C' : '#9AA3B2')
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .backgroundColor(device.imported ? '#EAF7F1' : '#F1F3F7')
                    .borderRadius(7)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.selected[device.id] === true })
                  .onChange((on: boolean) => this.toggle(device.id, on))
              }
              .width('100%')
              .padding(14)
              .backgroundColor(CARD)
              .borderRadius(16)
            }, (device: GatewayDeviceOption) => device.id + ':' + (this.selected[device.id] === true ? '1' : '0') + ':' + device.imported)
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 24 })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
      }

      Button(this.busy ? '保存中…' : '保存设备选择')
        .width('92%').height(44).backgroundColor(ACCENT)
        .enabled(!this.busy && !this.loading)
        .margin({ bottom: 20 })
        .onClick(() => this.save())
    }
    .width('100%')
    .height('100%')
    .backgroundColor(BG)
  }
}

/**
 * 管理员：我的 / 网关管理。
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { GatewayRecord } from '../model/Types';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

@Component
export struct AdminProfileTab {
  @Prop @Watch('onRefreshTokenChanged') refreshToken: number = 0;
  @State gateways: GatewayRecord[] = [];
  @State oldPassword: string = '';
  @State newPassword: string = '';
  @State showPassword: boolean = false;
  private refreshTimer: number = -1;

  aboutToAppear(): void {
    this.reload();
    // 从“添加网关”返回时 Tab 不会触发 onPageShow，这里用轻量轮询兜底。
    this.refreshTimer = setInterval(() => {
      this.reload();
    }, 1500);
  }

  aboutToDisappear(): void {
    if (this.refreshTimer >= 0) {
      clearInterval(this.refreshTimer);
      this.refreshTimer = -1;
    }
  }

  onRefreshTokenChanged(): void {
    this.reload();
  }

  async reload(): Promise<void> {
    try {
      this.gateways = await gateway.listGateways();
    } catch (e) {
      // ignore
    }
  }

  async refreshGateway(g: GatewayRecord): Promise<void> {
    const updated: GatewayRecord | undefined = await gateway.refreshGateway(g.id);
    if (updated) {
      promptAction.showToast({ message: '已刷新网关' });
      this.reload();
    } else {
      promptAction.showToast({ message: '刷新失败' });
    }
  }

  private openDeviceSelection(g: GatewayRecord): void {
    AppStorage.setOrCreate<string>('selectedGatewayId', g.id);
    AppStorage.setOrCreate<string>('selectedGatewayName', g.name);
    router.pushUrl({ url: 'pages/AdminGatewayDevicesPage' });
  }

  async removeGateway(g: GatewayRecord): Promise<void> {
    const ok: boolean = await gateway.removeGateway(g.id);
    if (ok) {
      promptAction.showToast({ message: '网关及其设备已移除' });
      this.reload();
    } else {
      promptAction.showToast({ message: '移除失败' });
    }
  }

  async changePassword(): Promise<void> {
    if (this.newPassword.length < 6) {
      promptAction.showToast({ message: '新口令至少 6 位' });
      return;
    }
    const ok: boolean = await gateway.changePassword(this.oldPassword, this.newPassword);
    if (ok) {
      promptAction.showToast({ message: '密码已修改，请重新登录' });
      await gateway.logout();
      router.replaceUrl({ url: 'pages/LoginPage' });
    } else {
      promptAction.showToast({ message: '修改失败，请检查旧口令' });
    }
  }

  async logout(): Promise<void> {
    await gateway.logout();
    router.replaceUrl({ url: 'pages/LoginPage' });
  }

  @Builder
  gatewayCard(g: GatewayRecord) {
    Column({ space: 6 }) {
      Row() {
        Column({ space: 2 }) {
          Text(g.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937')
          Text(`${g.endpoint} · ${g.deviceCount} 台设备 · ${g.online ? '在线' : '离线'}`)
            .fontSize(11).fontColor('#8A94A6')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(g.type.toUpperCase()).fontSize(10).fontColor(ACCENT)
          .backgroundColor('#E8EEFC').padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(8)
      }
      .width('100%')
      Row({ space: 8 }) {
        Button('设备选择').fontSize(11).height(30).backgroundColor('#E8EEFC').fontColor(ACCENT)
          .onClick(() => this.openDeviceSelection(g))
        Button('刷新').fontSize(11).height(30).backgroundColor('#E8EEFC').fontColor(ACCENT)
          .onClick(() => this.refreshGateway(g))
        Button('移除').fontSize(11).height(30).backgroundColor('#FEE4E2').fontColor('#B42318')
          .onClick(() => this.removeGateway(g))
      }
      .width('100%')
    }
    .width('100%').padding(14).backgroundColor(CARD).borderRadius(14)
  }

  build() {
    Column() {
      Row() {
        Text('我的').fontSize(22).fontWeight(FontWeight.Bold).layoutWeight(1)
      }
      .width('92%').margin({ top: 18, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 4 }) {
            Text(gateway.currentDisplayName.length > 0 ? gateway.currentDisplayName : gateway.currentUserName)
              .fontSize(20).fontWeight(FontWeight.Bold).fontColor('#1F2937')
            Text(`${gateway.currentUserName} · 管理员`).fontSize(12).fontColor('#8A94A6')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column() {
            Text('网关 / 协议接入').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937').width('100%')
              .margin({ bottom: 8 })
            if (this.gateways.length === 0) {
              Text('还没有接入网关或协议设备').fontSize(12).fontColor('#8A94A6').width('100%')
            } else {
              ForEach(this.gateways, (g: GatewayRecord) => {
                this.gatewayCard(g)
              }, (g: GatewayRecord) => g.id)
            }
            Button('+ 添加网关 / 协议设备').fontSize(12).height(36).backgroundColor('#E8EEFC').fontColor(ACCENT)
              .margin({ top: 8 })
              .onClick(() => router.pushUrl({ url: 'pages/AddGatewayPage' }))
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column({ space: 8 }) {
            Row() {
              Text('修改口令').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937').layoutWeight(1)
              Button(this.showPassword ? '收起' : '展开').fontSize(12).height(30)
                .backgroundColor('#E8EEFC').fontColor(ACCENT)
                .onClick(() => (this.showPassword = !this.showPassword))
            }
            .width('100%')
            if (this.showPassword) {
              TextInput({ text: this.oldPassword, placeholder: '旧口令' })
                .width('100%').type(InputType.Password).onChange((v: string) => (this.oldPassword = v))
              TextInput({ text: this.newPassword, placeholder: '新口令（至少 6 位）' })
                .width('100%').type(InputType.Password).onChange((v: string) => (this.newPassword = v))
              Button('确认修改').width('100%').height(38).backgroundColor(ACCENT)
                .onClick(() => this.changePassword())
            }
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Button('退出登录').width('100%').height(44).backgroundColor('#FEE4E2').fontColor('#B42318')
            .onClick(() => this.logout())
        }
        .width('92%').padding({ bottom: 24 })
      }
      .layoutWeight(1).scrollBar(BarState.Off)
    }
    .width('100%').height('100%').backgroundColor(BG)
  }
}

/**
 * 管理员：我的 / 网关管理。
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { GatewayRecord } from '../model/Types';
import { AdminOperations } from './AdminOperations';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

@Component
export struct AdminProfileTab {
  @State section: number = 0;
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
      if (this.section === 0) this.reload();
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
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Text(g.type === 'gree' ? '❄' : (g.type === 'lan' ? '⌂' : '◈'))
          .fontSize(17).fontColor(ACCENT)
          .width(36).height(36).textAlign(TextAlign.Center)
          .backgroundColor('#EEF3FF').borderRadius(11)
        Column({ space: 2 }) {
          Text(g.name).fontSize(14).fontWeight(FontWeight.Medium).fontColor('#1F2937')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${g.deviceCount} 台设备 · ${g.online ? '在线' : '离线'}`)
            .fontSize(11).fontColor(g.online ? '#1D9A6C' : '#9AA3B2')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(g.type.toUpperCase()).fontSize(10).fontColor(ACCENT)
          .backgroundColor('#EEF3FF').padding({ left: 8, right: 8, top: 4, bottom: 4 }).borderRadius(8)
      }
      .width('100%')
      Text(g.endpoint)
        .fontSize(10).fontColor('#9AA3B2')
        .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        Button('设备选择').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.openDeviceSelection(g))
        Button('刷新').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.refreshGateway(g))
        Button('移除').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#FEE4E2').fontColor('#B42318')
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.removeGateway(g))
      }
      .width('100%')
    }
    .width('100%').padding(14).backgroundColor('#F8FAFE').borderRadius(14)
    .margin({ bottom: 10 })
  }

  @Builder
  sectionButton(title: string, index: number) {
    Button(title).layoutWeight(1).height(36).fontSize(13)
      .backgroundColor(this.section === index ? ACCENT : CARD)
      .fontColor(this.section === index ? CARD : '#526B85')
      .onClick(() => {
        this.section = index;
        if (index === 0) this.reload();
      })
  }

  build() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('我的').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text('管理员账户与网关管理').fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%').padding({ left: 16, right: 16, top: 16, bottom: 10 })

      Row({ space: 8 }) {
        this.sectionButton('账户与接入', 0)
        this.sectionButton('操作记录', 1)
        this.sectionButton('网关自检', 2)
      }.width('100%').padding({ left: 16, right: 16, bottom: 12 })
      if (this.section === 0) {
        this.accountContent()
      } else {
        Column() {
          AdminOperations({ section: this.section })
        }.layoutWeight(1).width('100%')
      }
    }
    .width('100%').height('100%').backgroundColor(BG)
  }

  @Builder
  accountContent() {
      Scroll() {
        Column({ space: 12 }) {
          Row({ space: 12 }) {
            Text((gateway.currentDisplayName.length > 0 ? gateway.currentDisplayName : gateway.currentUserName).slice(0, 1).toUpperCase())
              .fontSize(20).fontWeight(FontWeight.Bold).fontColor(ACCENT)
              .width(48).height(48).textAlign(TextAlign.Center)
              .backgroundColor('#EEF3FF').borderRadius(16)
            Column({ space: 4 }) {
              Text(gateway.currentDisplayName.length > 0 ? gateway.currentDisplayName : gateway.currentUserName)
                .fontSize(19).fontWeight(FontWeight.Bold).fontColor('#1F2937')
              Text(`${gateway.currentUserName} · 管理员`).fontSize(12).fontColor('#7B8494')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column() {
            Row() {
              Text('网关 / 协议接入').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
              Text(`${this.gateways.length} 个`).fontSize(11).fontColor('#7B8494')
            }
            .width('100%')
            .margin({ bottom: 10 })
            if (this.gateways.length === 0) {
              Text('还没有接入网关或协议设备').fontSize(12).fontColor('#8A94A6').width('100%')
                .padding({ top: 8, bottom: 8 })
            } else {
              ForEach(this.gateways, (g: GatewayRecord) => {
                this.gatewayCard(g)
              }, (g: GatewayRecord) => g.id + ':' + g.online + ':' + g.deviceCount)
            }
            Button('+ 添加网关 / 协议设备').fontSize(12).height(40).width('100%')
              .backgroundColor('#EEF3FF').fontColor(ACCENT)
              .margin({ top: 2 })
              .onClick(() => router.pushUrl({ url: 'pages/AddGatewayPage' }))
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column({ space: 8 }) {
            Row() {
              Text('修改口令').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
              Button(this.showPassword ? '收起' : '展开').fontSize(12).height(32)
                .backgroundColor('#EEF3FF').fontColor(ACCENT)
                .onClick(() => (this.showPassword = !this.showPassword))
            }
            .width('100%')
            if (this.showPassword) {
              TextInput({ text: this.oldPassword, placeholder: '旧口令' })
                .width('100%').height(42).type(InputType.Password).onChange((v: string) => (this.oldPassword = v))
              TextInput({ text: this.newPassword, placeholder: '新口令（至少 6 位）' })
                .width('100%').height(42).type(InputType.Password).onChange((v: string) => (this.newPassword = v))
              Button('确认修改').width('100%').height(42).backgroundColor(ACCENT)
                .onClick(() => this.changePassword())
            }
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Button('退出登录').width('100%').height(44).backgroundColor('#FEE4E2').fontColor('#B42318')
            .onClick(() => this.logout())
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off)
  }
}

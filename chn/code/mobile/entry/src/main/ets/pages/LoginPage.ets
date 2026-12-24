/**
 * mobile/.../pages/LoginPage.ets
 * 登录页：输入网关地址与账户，建立加密连接（FR-6.1/FR-6.3）。
 */

import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { gateway } from '../net/GatewayClient';
import { promptAction } from '@kit.ArkUI';
import { ensureBundledCa } from '../net/pki';

@Entry
@Component
struct LoginPage {
  @State host: string = '';
  @State port: string = '8765';
  @State user: string = 'admin';
  @State password: string = '';
  @State useTls: boolean = false;
  @State busy: boolean = false;
  @State status: string = '未连接';
  @State showDemoAccounts: boolean = false;
  private caPath: string = '';

  @Builder
  accountRow(label: string, name: string, pwd: string, desc: string, color: string) {
    Row({ space: 10 }) {
      Text(label)
        .fontSize(10).fontColor('#FFFFFF')
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .backgroundColor(color).borderRadius(8)
      Column({ space: 2 }) {
        Text(`${name} / ${pwd}`).fontSize(13).fontColor('#1F2937')
        Text(desc).fontSize(10).fontColor('#8A94A6')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Button('填入')
        .fontSize(11).height(28).backgroundColor('#E8EEFC').fontColor('#4C7DF0')
        .onClick(() => {
          this.user = name;
          this.password = pwd;
          this.status = `已填入${label}账号`;
        })
    }
    .width('100%')
    .padding({ top: 5, bottom: 5 })
  }

  aboutToAppear(): void {
    PersistentStorage.persistProp('gatewayHost', '');
    PersistentStorage.persistProp('gatewayPort', '8765');
    this.host = AppStorage.get<string>('gatewayHost') ?? '';
    this.port = AppStorage.get<string>('gatewayPort') ?? '8765';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      this.caPath = ensureBundledCa(ctx);
    } catch (e) {
      this.caPath = '';
    }
  }

  private cleanHost(): string {
    return this.host.trim().replace(/^(?:wss?):\/\//i, '').replace(/\/$/, '');
  }

  private displayScheme(): string {
    if (this.useTls) return 'wss';
    const match = /^(wss?):\/\//i.exec(this.host.trim());
    return match ? match[1].toLowerCase() : 'ws';
  }

  async doLogin(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.status = '正在连接网关…';
    try {
      const address = this.host.trim();
      const match = /^(?:(wss?):\/\/)?([a-z0-9._-]+|\[[0-9a-f:.]+\])(?::([0-9]+))?\/?$/i.exec(address);
      const port = match?.[3] ?? this.port.trim();
      if (!match || !/^[0-9]+$/.test(port) || Number(port) < 1 || Number(port) > 65535) {
        throw new Error('请输入网关主机名或 ws:// / wss:// 地址和有效端口');
      }
      // TLS 开关优先：即使历史保存的网关地址里带 ws://，打开开关也必须走 wss://
      const scheme = this.useTls ? 'wss' : (match[1] ?? 'ws').toLowerCase();
      const url = `${scheme}://${match[2]}:${port}`;
      const caPath = scheme === 'wss' ? this.caPath : '';
      const ok = await gateway.signIn(url, this.user, this.password, caPath);
      if (ok) {
        AppStorage.setOrCreate<string>('gatewayHost', address);
        AppStorage.setOrCreate<string>('gatewayPort', port);
        this.password = '';
        this.status = gateway.isAdmin ? '登录成功（管理员）'
          : (gateway.role === 'guest' ? '登录成功（访客，只读）' : '登录成功（普通用户）');
        router.replaceUrl({ url: gateway.isAdmin ? 'pages/AdminHomePage' : 'pages/MemberHomePage' });
      } else {
        this.status = '登录失败';
        promptAction.showToast({ message: '用户名或口令错误' });
      }
    } catch (e) {
      this.status = `连接失败：${(e as Error).message}`;
    } finally {
      this.busy = false;
    }
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Column({ space: 8 }) {
          Text('⌂')
            .fontSize(32).fontColor('#FFFFFF')
            .width(68).height(68).textAlign(TextAlign.Center)
            .backgroundColor('#4C7DF0').borderRadius(22)
            .margin({ top: 44 })
          Text('家居设备控制').fontSize(26).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text('OpenHarmony 网关 · 局域网优先 · 加密连接')
            .fontSize(12).fontColor('#7B8494')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)

        Column({ space: 12 }) {
          Text('连接网关').fontSize(14).fontWeight(FontWeight.Bold).fontColor('#1F2937').width('100%')
          Text('网关地址 / 端口').fontSize(11).fontColor('#7B8494').width('100%')
          Row({ space: 8 }) {
            TextInput({ text: this.host, placeholder: '例如 192.168.1.10 或 wss://gateway.example' })
              .layoutWeight(2).height(44)
              .onChange((v: string) => {
                this.host = v;
                if (this.showDemoAccounts && v.trim().toLowerCase().startsWith('wss://')) {
                  this.showDemoAccounts = false;
                  this.password = '';
                }
              })
            TextInput({ text: this.port, placeholder: '端口' })
              .layoutWeight(1).height(44)
              .type(InputType.Number)
              .onChange((v: string) => (this.port = v))
          }
          .width('100%')

          Text('用户名').fontSize(11).fontColor('#7B8494').width('100%')
          TextInput({ text: this.user, placeholder: '用户名' })
            .width('100%').height(44)
            .onChange((v: string) => (this.user = v))

          Text('口令').fontSize(11).fontColor('#7B8494').width('100%')
          TextInput({ text: this.password, placeholder: '口令' })
            .width('100%').height(44)
            .type(InputType.Password)
            .onChange((v: string) => (this.password = v))

          Row({ space: 10 }) {
            Column({ space: 3 }) {
              Text('使用 TLS（wss://）').fontSize(13).fontColor('#1F2937')
              Text(`${this.displayScheme()}://${this.cleanHost().length > 0 ? this.cleanHost() : '网关地址'}:${this.port.trim().length > 0 ? this.port.trim() : '端口'}`)
                .fontSize(10).fontColor('#7B8494')
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.useTls })
              .onChange((on: boolean) => (this.useTls = on))
          }
          .width('100%')
          .padding(12)
          .backgroundColor('#F7F9FD')
          .borderRadius(12)

          Button(this.busy ? '连接中…' : '连接并登录')
            .width('100%')
            .height(46)
            .backgroundColor('#4C7DF0')
            .enabled(!this.busy)
            .onClick(() => this.doLogin())

          if (this.status.length > 0) {
            Text(this.status).fontSize(11).fontColor('#7B8494').width('100%').textAlign(TextAlign.Center)
          }
        }
        .width('100%').padding(18).backgroundColor('#FFFFFF').borderRadius(20)

        if (!this.host.trim().toLowerCase().startsWith('wss://')) {
          Column({ space: 10 }) {
            Row() {
              Text('演示账号').fontSize(13).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
              Button(this.showDemoAccounts ? '收起' : '展开')
                .fontSize(11).height(30).padding({ left: 10, right: 10 })
                .backgroundColor('#EEF3FF').fontColor('#4C7DF0')
                .onClick(() => {
                  this.showDemoAccounts = !this.showDemoAccounts;
                  if (!this.showDemoAccounts) this.password = '';
                })
            }
            .width('100%')
            if (this.showDemoAccounts) {
              this.accountRow('管理员', 'admin', 'admin12345', '全部权限：设备/网关/成员/自动化', '#4C7DF0')
              this.accountRow('普通用户', 'member', 'member12345', '可控制管理员授权的设备与自动化', '#1D9A6C')
              this.accountRow('访客只读', 'guest', 'guest12345', '只能查看，不能控制设备', '#8A94A6')
            }
          }
          .width('100%').padding(16).backgroundColor('#FFFFFF').borderRadius(18)
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 28 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .backgroundColor('#F4F6FB')
  }
}

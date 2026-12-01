/**
 * mobile/.../pages/LoginPage.ets
 * 登录页：输入网关地址与账户，建立加密连接（FR-6.1/FR-6.3）。
 */

import { router } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { promptAction } from '@kit.ArkUI';

@Entry
@Component
struct LoginPage {
  @State host: string = '';
  @State port: string = '8765';
  @State user: string = 'admin';
  @State password: string = '';
  @State busy: boolean = false;
  @State status: string = '未连接';
  @State showDemoAccounts: boolean = false;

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
      const scheme = (match[1] ?? 'ws').toLowerCase();
      const url = `${scheme}://${match[2]}:${port}`;
      const ok = await gateway.signIn(url, this.user, this.password);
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
    Column({ space: 18 }) {
      Text('家居设备控制').fontSize(28).fontWeight(FontWeight.Bold).margin({ top: 60 })
      Text('OpenHarmony 网关 · 加密连接').fontSize(14).fontColor('#666')

      Row({ space: 8 }) {
        TextInput({ text: this.host, placeholder: 'wss://gateway.example' })
          .layoutWeight(2)
          .onChange((v: string) => {
            this.host = v;
            if (this.showDemoAccounts && v.trim().toLowerCase().startsWith('wss://')) {
              this.showDemoAccounts = false;
              this.password = '';
            }
          })
        TextInput({ text: this.port, placeholder: '端口' })
          .layoutWeight(1)
          .type(InputType.Number)
          .onChange((v: string) => (this.port = v))
      }.width('86%')

      TextInput({ text: this.user, placeholder: '用户名' })
        .width('86%')
        .onChange((v: string) => (this.user = v))

      TextInput({ text: this.password, placeholder: '口令' })
        .width('86%')
        .type(InputType.Password)
        .onChange((v: string) => (this.password = v))

      Button(this.busy ? '连接中…' : '连接并登录')
        .width('86%')
        .height(46)
        .enabled(!this.busy)
        .onClick(() => this.doLogin())

      Text(this.status).fontSize(12).fontColor('#888')

      if (!this.host.trim().toLowerCase().startsWith('wss://')) {
        Button(this.showDemoAccounts ? '关闭演示账号' : '使用演示账号')
          .fontSize(12)
          .onClick(() => {
            this.showDemoAccounts = !this.showDemoAccounts;
            if (!this.showDemoAccounts) this.password = '';
          })
        if (this.showDemoAccounts) {
          Column({ space: 2 }) {
            this.accountRow('管理员', 'admin', 'admin12345', '全部权限：设备/网关/成员/自动化', '#4C7DF0')
            this.accountRow('普通用户', 'member', 'member12345', '可控制管理员授权的设备与自动化', '#1D9A6C')
            this.accountRow('访客只读', 'guest', 'guest12345', '只能查看，不能控制设备', '#B0B7C3')
          }
          .width('86%').padding(12).backgroundColor('#FFFFFF').borderRadius(12)
        }
      }

      Blank()
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F6F8')
  }
}

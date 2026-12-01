import { connectGateway, getActiveGateway, selectLocalMock } from '../services/AdapterProvider';

@Entry
@Component
struct GatewaySettings {
  @State endpoint: string = '';
  @State username: string = 'admin';
  @State password: string = '';
  @State busy: boolean = false;
  @State message: string = '';
  @State hasGateway: boolean = getActiveGateway() !== null;

  private async connect(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.message = '正在连接并读取设备…';
    try {
      await connectGateway(this.endpoint.trim(), this.username.trim(), this.password);
      this.password = '';
      this.getUIContext().getRouter().back();
    } catch (error) {
      this.message = (error as Error).message;
    } finally {
      this.busy = false;
    }
  }

  onBackPress(): boolean { return this.busy; }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Button('返回').alignSelf(ItemAlign.Start).enabled(!this.busy)
          .onClick(() => this.getUIContext().getRouter().back())
        Text('连接控制中心').fontSize(25).fontWeight(FontWeight.Bold).width('100%')
        Text('地址必须包含 ws:// 或 wss://。跨主机部署建议使用设备信任的 WSS 证书。')
          .fontSize(14).fontColor('#5A6476').width('100%')
        Text('网关地址').fontSize(14).width('100%')
        TextInput({ text: this.endpoint, placeholder: 'wss://gateway.example.net:8765' })
          .enabled(!this.busy).onChange((value: string) => { this.endpoint = value; })
        Text('用户名').fontSize(14).width('100%')
        TextInput({ text: this.username, placeholder: 'admin' })
          .enabled(!this.busy).onChange((value: string) => { this.username = value; })
        Text('口令').fontSize(14).width('100%')
        TextInput({ text: this.password, placeholder: '网关账号口令' }).type(InputType.Password)
          .enabled(!this.busy).onChange((value: string) => { this.password = value; })
        Button(this.busy ? '连接中…' : '连接并登录').width('100%').enabled(!this.busy)
          .onClick(() => { this.connect(); })
        if (this.hasGateway) {
          Button('断开并切回本地模拟').width('100%').enabled(!this.busy).onClick(() => {
            selectLocalMock();
            this.password = '';
            this.getUIContext().getRouter().back();
          })
        }
        if (this.message !== '') {
          Text(this.message).fontSize(14).fontColor('#5A6476').width('100%')
        }
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 24, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F3F5F9')
  }
}

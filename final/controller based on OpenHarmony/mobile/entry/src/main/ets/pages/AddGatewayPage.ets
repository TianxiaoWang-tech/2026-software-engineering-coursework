/**
 * 管理员：添加局域网网关/设备。
 * 输入模拟器或厂商网关的 HTTP 地址，网关会拉取 manifest 并导入设备。
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { GatewayRecord } from '../model/Types';

@Entry
@Component
struct AddGatewayPage {
  @State endpoint: string = 'http://127.0.0.1:9100';
  @State gatewayName: string = '';
  @State addMode: string = 'gateway';
  @State busy: boolean = false;
  @State status: string = '';

  async connect(): Promise<void> {
    if (this.busy) return;
    if (this.endpoint.trim().length === 0) {
      promptAction.showToast({ message: '请输入网关地址' });
      return;
    }
    this.busy = true;
    this.status = '正在读取网关设备清单…';
    try {
      const expected: string = this.addMode === 'device' ? 'device' : 'gateway';
      const g: GatewayRecord | undefined = await gateway.addGateway(this.endpoint.trim(), this.gatewayName.trim(), expected);
      if (g) {
        this.status = `已接入 ${g.name}，导入 ${g.deviceCount} 台设备`;
        promptAction.showToast({ message: this.status });
        router.back();
      } else {
        this.status = '接入失败：网关未返回设备';
      }
    } catch (e) {
      this.status = `接入失败：${(e as Error).message}`;
      promptAction.showToast({ message: this.status });
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 14 }) {
      Row() {
        Text('←').fontSize(24).width(44).onClick(() => router.back())
        Text('添加网关 / 设备').fontSize(18).fontWeight(FontWeight.Medium).layoutWeight(1)
        Text('').width(44)
      }
      .width('92%')
      .margin({ top: 14 })

      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Button('添加网关').fontSize(13).height(36).layoutWeight(1)
            .backgroundColor(this.addMode === 'gateway' ? '#4C7DF0' : '#E8EEFC')
            .fontColor(this.addMode === 'gateway' ? '#FFFFFF' : '#4C7DF0')
            .onClick(() => (this.addMode = 'gateway'))
          Button('添加设备').fontSize(13).height(36).layoutWeight(1)
            .backgroundColor(this.addMode === 'device' ? '#4C7DF0' : '#E8EEFC')
            .fontColor(this.addMode === 'device' ? '#FFFFFF' : '#4C7DF0')
            .onClick(() => (this.addMode = 'device'))
        }
        .width('100%')

        Text(this.addMode === 'gateway' ? '网关地址' : '设备地址').fontSize(13).fontColor('#5A6476').width('100%')
        TextInput({ text: this.endpoint, placeholder: 'http://127.0.0.1:9100' })
          .width('100%')
          .onChange((v: string) => (this.endpoint = v))

        Text('名称（可选）').fontSize(13).fontColor('#5A6476').width('100%')
        TextInput({ text: this.gatewayName, placeholder: '例如：客厅模拟网关' })
          .width('100%')
          .onChange((v: string) => (this.gatewayName = v))

        Button(this.busy ? '连接中…' : (this.addMode === 'gateway' ? '连接网关并导入全部设备' : '连接设备并导入'))
          .width('100%')
          .height(44)
          .backgroundColor('#4C7DF0')
          .enabled(!this.busy)
          .onClick(() => this.connect())
      }
      .width('92%')
      .padding(16)
      .backgroundColor('#FFFFFF')
      .borderRadius(16)

      Column({ space: 6 }) {
        Text('说明').fontSize(13).fontWeight(FontWeight.Medium).fontColor('#1F2937').width('100%')
        Text('• 一键启动脚本已自动接入本机模拟器，通常无需再添加').fontSize(12).fontColor('#8A94A6').width('100%')
        Text('• 网关模式：一次导入网关下所有设备').fontSize(12).fontColor('#8A94A6').width('100%')
        Text('• 设备模式：只导入该设备本身，模拟器需以 --mode device 启动').fontSize(12).fontColor('#8A94A6').width('100%')
        Text('• 本机模拟器地址：http://127.0.0.1:9100').fontSize(12).fontColor('#8A94A6').width('100%')
        Text('• 手机访问时，网关和模拟器仍需在电脑上运行').fontSize(12).fontColor('#8A94A6').width('100%')
      }
      .width('92%')
      .padding(16)
      .backgroundColor('#E8EEFC')
      .borderRadius(16)

      if (this.status.length > 0) {
        Text(this.status).fontSize(12).fontColor('#5A6476').width('92%')
      }

      Blank()
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F3F5F9')
  }
}

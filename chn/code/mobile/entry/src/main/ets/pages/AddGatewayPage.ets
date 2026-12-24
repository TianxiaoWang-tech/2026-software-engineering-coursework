/**
 * 管理员：按接入方式添加网关 / 协议设备。
 * - LAN：输入模拟器或自建网关的 HTTP 地址；
 * - 协议库：由中心网关启动 Python protocol-host 调用厂商协议库（如 greeclimate），
 *   发现到的设备统一进入 Registry / ACL / App。
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { GatewayRecord, GatewayDriverManifest, GatewayDriverConfigField } from '../model/Types';

const ACCENT: string = '#4C7DF0';

@Entry
@Component
struct AddGatewayPage {
  @State drivers: GatewayDriverManifest[] = [];
  @State selectedDriver: string = 'lan';
  @State endpoint: string = 'http://127.0.0.1:9100';
  @State gatewayName: string = '';
  @State addMode: string = 'gateway';
  @State configValues: Record<string, string> = {};
  @State busy: boolean = false;
  @State status: string = '';
  @State loadingDrivers: boolean = true;

  aboutToAppear(): void {
    this.loadDrivers();
  }

  async loadDrivers(): Promise<void> {
    try {
      const list: GatewayDriverManifest[] = await gateway.listGatewayDrivers();
      if (list.length > 0) {
        this.drivers = list;
        this.selectDriver(this.selectedDriver);
      }
    } catch (e) {
      this.status = `读取接入方式失败：${(e as Error).message}`;
    } finally {
      this.loadingDrivers = false;
    }
  }

  private currentDriver(): GatewayDriverManifest | undefined {
    return this.drivers.find((d: GatewayDriverManifest): boolean => d.id === this.selectedDriver);
  }

  private currentSchema(): GatewayDriverConfigField[] {
    const driver: GatewayDriverManifest | undefined = this.currentDriver();
    return driver ? driver.configSchema : [];
  }

  private currentDescription(): string {
    const driver: GatewayDriverManifest | undefined = this.currentDriver();
    return driver ? driver.description : '';
  }

  private selectDriver(id: string): void {
    this.selectedDriver = id;
    this.status = '';
    const driver: GatewayDriverManifest | undefined = this.drivers.find(
      (d: GatewayDriverManifest): boolean => d.id === id);
    const next: Record<string, string> = {};
    if (driver) {
      for (const field of driver.configSchema) {
        if (field.key !== 'endpoint' && field.default !== undefined) {
          next[field.key] = `${field.default}`;
        }
      }
    }
    this.configValues = next;
  }

  private fieldValue(key: string): string {
    const value: string | undefined = this.configValues[key];
    return value !== undefined ? value : '';
  }

  private setFieldValue(key: string, value: string): void {
    const next: Record<string, string> = {};
    for (const existing of Object.keys(this.configValues)) {
      next[existing] = this.configValues[existing];
    }
    next[key] = value;
    this.configValues = next;
  }

  private buildConfig(driver: GatewayDriverManifest): Record<string, string | number | boolean> {
    const config: Record<string, string | number | boolean> = {};
    if (driver.id === 'lan') {
      config['endpoint'] = this.endpoint.trim();
      return config;
    }
    for (const field of driver.configSchema) {
      const raw: string = this.fieldValue(field.key).trim();
      if (raw.length === 0) continue;
      if (field.type === 'number') {
        config[field.key] = Number(raw);
      } else if (field.type === 'boolean') {
        config[field.key] = raw === 'true';
      } else {
        config[field.key] = raw;
      }
    }
    return config;
  }

  private connectLabel(): string {
    if (this.busy) return '连接中…';
    const driver: GatewayDriverManifest | undefined = this.currentDriver();
    if (!driver) return '请选择接入方式';
    if (driver.id === 'lan') {
      return this.addMode === 'gateway' ? '连接网关并导入全部设备' : '连接设备并导入';
    }
    return `接入 ${driver.label}`;
  }

  async connect(): Promise<void> {
    if (this.busy) return;
    const driver: GatewayDriverManifest | undefined = this.currentDriver();
    if (!driver) {
      promptAction.showToast({ message: '请选择接入方式' });
      return;
    }
    if (driver.id === 'lan' && this.endpoint.trim().length === 0) {
      promptAction.showToast({ message: '请输入网关地址' });
      return;
    }
    for (const field of driver.configSchema) {
      if (field.required === true && field.key !== 'endpoint') {
        if (this.fieldValue(field.key).trim().length === 0) {
          promptAction.showToast({ message: `请填写${field.label ?? field.key}` });
          return;
        }
      }
    }
    this.busy = true;
    this.status = driver.id === 'lan'
      ? '正在读取网关设备清单…'
      : `正在启动 ${driver.label} 协议进程并发现设备…`;
    try {
      const expected: string = driver.id === 'lan'
        ? (this.addMode === 'device' ? 'device' : 'gateway')
        : '';
      const endpoint: string = driver.id === 'lan' ? this.endpoint.trim() : '';
      const config: Record<string, string | number | boolean> = this.buildConfig(driver);
      const g: GatewayRecord | undefined = await gateway.addGateway(
        endpoint,
        this.gatewayName.trim(),
        expected,
        driver.id,
        config,
      );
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

  @Builder
  driverChip(d: GatewayDriverManifest) {
    Column({ space: 2 }) {
      Text(d.label)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.selectedDriver === d.id ? '#FFFFFF' : '#4C7DF0')
      if (d.library !== undefined && d.library !== null && d.library.length > 0) {
        Text(d.library ?? '')
          .fontSize(9)
          .fontColor(this.selectedDriver === d.id ? '#E8EEFC' : '#8A94A6')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor(this.selectedDriver === d.id ? '#4C7DF0' : '#E8EEFC')
    .borderRadius(12)
    .onClick(() => this.selectDriver(d.id))
  }

  @Builder
  configField(field: GatewayDriverConfigField) {
    Column({ space: 5 }) {
      Text(field.label ?? field.key).fontSize(12).fontColor('#7B8494').width('100%')
      if (field.type === 'boolean') {
        Toggle({ type: ToggleType.Switch, isOn: this.fieldValue(field.key) === 'true' })
          .onChange((on: boolean) => this.setFieldValue(field.key, on ? 'true' : 'false'))
      } else {
        TextInput({ text: this.fieldValue(field.key), placeholder: field.placeholder ?? '' })
          .width('100%').height(44)
          .type(field.type === 'number'
            ? InputType.Number
            : (field.secret === true ? InputType.Password : InputType.Normal))
          .onChange((v: string) => this.setFieldValue(field.key, v))
      }
      if (field.description !== undefined && field.description.length > 0) {
        Text(field.description).fontSize(10).fontColor('#8A94A6').width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Button('←').fontSize(16).width(38).height(38).padding(0)
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .onClick(() => router.back())
        Column({ space: 1 }) {
          Text('添加网关 / 协议设备').fontSize(20).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text('选择接入方式并填写连接配置').fontSize(10).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 12 }) {
            Text('接入方式').fontSize(12).fontColor('#7B8494').width('100%')
            if (this.loadingDrivers) {
              Text('正在读取驱动目录…').fontSize(12).fontColor('#8A94A6').width('100%')
            } else {
              Scroll() {
                Row({ space: 8 }) {
                  ForEach(this.drivers, (d: GatewayDriverManifest) => {
                    this.driverChip(d)
                  }, (d: GatewayDriverManifest) => d.id)
                }
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
            }

            if (this.currentDescription().length > 0) {
              Text(this.currentDescription()).fontSize(11).fontColor('#7B8494').width('100%')
                .padding(10).backgroundColor('#F7F9FD').borderRadius(10)
            }

            if (this.selectedDriver === 'lan') {
              Row({ space: 8 }) {
                Button('添加网关').fontSize(12).height(36).layoutWeight(1)
                  .backgroundColor(this.addMode === 'gateway' ? ACCENT : '#EEF3FF')
                  .fontColor(this.addMode === 'gateway' ? '#FFFFFF' : ACCENT)
                  .onClick(() => (this.addMode = 'gateway'))
                Button('添加设备').fontSize(12).height(36).layoutWeight(1)
                  .backgroundColor(this.addMode === 'device' ? ACCENT : '#EEF3FF')
                  .fontColor(this.addMode === 'device' ? '#FFFFFF' : ACCENT)
                  .onClick(() => (this.addMode = 'device'))
              }
              .width('100%')

              Text(this.addMode === 'gateway' ? '网关地址' : '设备地址')
                .fontSize(12).fontColor('#7B8494').width('100%')
              TextInput({ text: this.endpoint, placeholder: 'http://127.0.0.1:9100' })
                .width('100%').height(44)
                .onChange((v: string) => (this.endpoint = v))
            } else {
              ForEach(this.currentSchema(), (field: GatewayDriverConfigField) => {
                this.configField(field)
              }, (field: GatewayDriverConfigField) => field.key)
            }

            Text('名称（可选）').fontSize(12).fontColor('#7B8494').width('100%')
            TextInput({ text: this.gatewayName, placeholder: '例如：客厅空调 / 客厅模拟网关' })
              .width('100%').height(44)
              .onChange((v: string) => (this.gatewayName = v))

            Button(this.connectLabel())
              .width('100%')
              .height(44)
              .backgroundColor(ACCENT)
              .enabled(!this.busy && !this.loadingDrivers)
              .onClick(() => this.connect())
          }
          .width('100%')
          .padding(16)
          .backgroundColor('#FFFFFF')
          .borderRadius(16)

          Column({ space: 8 }) {
            Text('说明').fontSize(13).fontWeight(FontWeight.Bold).fontColor('#1F2937').width('100%')
            Text('• 一键启动脚本已自动接入本机局域网模拟器、独立书房灯和格力协议模拟网关').fontSize(11).fontColor('#5A6476').width('100%')
            Text('• 协议库驱动由中心网关按需启动 Python 协议进程，只调用厂商协议库，不运行 HA Core').fontSize(11).fontColor('#5A6476').width('100%')
            Text('• 格力驱动依赖：python -m pip install -r gateway/drivers/python/requirements.txt').fontSize(11).fontColor('#5A6476').width('100%')
            Text('• 无真实设备时可选“演示协议”，验证协议库 → 中心网关 → App 完整链路').fontSize(11).fontColor('#5A6476').width('100%')
            Text('• 所有协议设备进入统一 Registry，仍由管理员分配 ACL、房间和自动化').fontSize(11).fontColor('#5A6476').width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor('#EEF3FF')
          .borderRadius(16)

          if (this.status.length > 0) {
            Text(this.status).fontSize(12).fontColor('#5A6476').width('100%')
              .padding(12).backgroundColor('#FFFFFF').borderRadius(12)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F4F6FB')
  }
}

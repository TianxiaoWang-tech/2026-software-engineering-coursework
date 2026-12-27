/**
 * 管理员：成员管理。
 * 支持创建成员/管理员、切换角色、禁用、重置密码、删除。
 */

import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { MemberRecord, Role } from '../model/Types';
import { GuestPassPanel } from './GuestPassPanel';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

@Component
export struct AdminMembersTab {
  @Prop @Watch('onRefreshTokenChanged') refreshToken: number = 0;
  @State members: MemberRecord[] = [];
  @State showForm: boolean = false;
  @State newName: string = '';
  @State newPassword: string = '';
  @State newDisplayName: string = '';
  @State newRole: Role = 'member';
  @State resetTargetId: string = '';
  @State resetPassword: string = '';
  @State passTargetId: string = '';
  @State passTargetName: string = '';

  aboutToAppear(): void {
    this.reload();
  }

  onRefreshTokenChanged(): void {
    this.reload();
  }

  async reload(): Promise<void> {
    try {
      this.members = await gateway.listMembers();
    } catch (e) {
      // ignore
    }
  }

  async createMember(): Promise<void> {
    if (this.newName.trim().length === 0 || this.newPassword.length < 6) {
      promptAction.showToast({ message: '用户名不能为空，口令至少 6 位' });
      return;
    }
    const member: MemberRecord | undefined = await gateway.createMember(
      this.newName.trim(), this.newPassword, this.newRole, this.newDisplayName.trim());
    if (member) {
      promptAction.showToast({ message: '成员已创建' });
      this.newName = '';
      this.newPassword = '';
      this.newDisplayName = '';
      this.showForm = false;
      this.reload();
    } else {
      promptAction.showToast({ message: '创建失败（用户名可能已存在）' });
    }
  }

  private roleLabel(role: Role): string {
    if (role === 'admin') return '管理员';
    if (role === 'guest') return '访客';
    return '普通用户';
  }

  private roleActionLabel(role: Role): string {
    if (role === 'admin') return '降为普通用户';
    if (role === 'member') return '设为访客';
    return '升为管理员';
  }

  private nextRole(role: Role): Role {
    if (role === 'admin') return 'member';
    if (role === 'member') return 'guest';
    return 'admin';
  }

  async toggleRole(m: MemberRecord): Promise<void> {
    const nextRole: Role = this.nextRole(m.role);
    const updated: MemberRecord | undefined = await gateway.updateMember(
      m.id, nextRole, m.displayName ?? m.name, m.enabled);
    if (updated) {
      this.reload();
    } else {
      promptAction.showToast({ message: '修改失败（至少保留一个管理员）' });
    }
  }

  async toggleEnabled(m: MemberRecord): Promise<void> {
    const updated: MemberRecord | undefined = await gateway.updateMember(
      m.id, m.role, m.displayName ?? m.name, !m.enabled);
    if (updated) {
      this.reload();
    } else {
      promptAction.showToast({ message: '修改失败（至少保留一个管理员）' });
    }
  }

  async remove(m: MemberRecord): Promise<void> {
    const ok: boolean = await gateway.deleteMember(m.id);
    if (ok) {
      this.reload();
    } else {
      promptAction.showToast({ message: '删除失败（不能删除自己或最后一个管理员）' });
    }
  }

  async reset(): Promise<void> {
    if (this.resetTargetId.length === 0 || this.resetPassword.length < 6) {
      promptAction.showToast({ message: '口令至少 6 位' });
      return;
    }
    const ok: boolean = await gateway.resetMemberPassword(this.resetTargetId, this.resetPassword);
    if (ok) {
      promptAction.showToast({ message: '密码已重置，该成员需重新登录' });
      this.resetTargetId = '';
      this.resetPassword = '';
    } else {
      promptAction.showToast({ message: '重置失败' });
    }
  }

  @Builder
  memberCard(m: MemberRecord) {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Text((m.displayName && m.displayName.length > 0 ? m.displayName : m.name).slice(0, 1).toUpperCase())
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor(ACCENT)
          .width(38).height(38).textAlign(TextAlign.Center)
          .backgroundColor('#EEF3FF').borderRadius(12)
        Column({ space: 3 }) {
          Text(m.displayName && m.displayName.length > 0 ? m.displayName : m.name)
            .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${m.name} · ${m.enabled ? '已启用' : '已禁用'}`)
            .fontSize(11).fontColor(m.enabled ? '#7B8494' : '#B42318')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(this.roleLabel(m.role))
          .fontSize(10)
          .fontColor(m.role === 'admin' ? '#B42318' : (m.role === 'guest' ? '#5A6476' : '#1D9A6C'))
          .backgroundColor(m.role === 'admin' ? '#FEE4E2' : (m.role === 'guest' ? '#F1F3F7' : '#EAF7F1'))
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(9)
      }
      .width('100%')
      if (m.role === 'guest' && m.enabled) {
        Button('限时授权  ·  灯光与空调开关')
          .width('100%').height(36).fontSize(13)
          .fontColor('#FFFFFF').backgroundColor(ACCENT)
          .onClick(() => {
            this.passTargetName = m.name;
            this.passTargetId = m.id;
          })
      }
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        Button(this.roleActionLabel(m.role))
          .fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 8 })
          .onClick(() => this.toggleRole(m))
        Button(m.enabled ? '禁用' : '启用')
          .fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 8 })
          .onClick(() => this.toggleEnabled(m))
        Button('重置密码')
          .fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 8 })
          .onClick(() => (this.resetTargetId = m.id))
        Button('删除')
          .fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#FEE4E2').fontColor('#B42318')
          .margin({ right: 8, bottom: 8 })
          .onClick(() => this.remove(m))
      }
      .width('100%')
      if (this.resetTargetId === m.id) {
        Row({ space: 8 }) {
          TextInput({ text: this.resetPassword, placeholder: '新口令（至少 6 位）' })
            .layoutWeight(1).height(40)
            .type(InputType.Password)
            .onChange((v: string) => (this.resetPassword = v))
          Button('确认').fontSize(12).height(40).backgroundColor(ACCENT).onClick(() => this.reset())
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(16)
  }

  @Builder
  createPanel() {
    Column({ space: 10 }) {
      Text('新建成员').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').width('100%')
      TextInput({ text: this.newName, placeholder: '登录名，例如 alice' })
        .width('100%').height(42).onChange((v: string) => (this.newName = v))
      TextInput({ text: this.newDisplayName, placeholder: '显示名（可选）' })
        .width('100%').height(42).onChange((v: string) => (this.newDisplayName = v))
      TextInput({ text: this.newPassword, placeholder: '口令（至少 6 位）' })
        .width('100%').height(42).type(InputType.Password).onChange((v: string) => (this.newPassword = v))
      Text('角色').fontSize(12).fontColor('#7B8494').width('100%')
      Row({ space: 8 }) {
        Button('普通用户').fontSize(12).height(34).layoutWeight(1)
          .backgroundColor(this.newRole === 'member' ? ACCENT : '#EEF3FF')
          .fontColor(this.newRole === 'member' ? '#FFFFFF' : ACCENT)
          .onClick(() => (this.newRole = 'member'))
        Button('管理员').fontSize(12).height(34).layoutWeight(1)
          .backgroundColor(this.newRole === 'admin' ? ACCENT : '#EEF3FF')
          .fontColor(this.newRole === 'admin' ? '#FFFFFF' : ACCENT)
          .onClick(() => (this.newRole = 'admin'))
        Button('访客').fontSize(12).height(34).layoutWeight(1)
          .backgroundColor(this.newRole === 'guest' ? ACCENT : '#EEF3FF')
          .fontColor(this.newRole === 'guest' ? '#FFFFFF' : ACCENT)
          .onClick(() => (this.newRole = 'guest'))
      }
      .width('100%')
      Row({ space: 8 }) {
        Button('创建').layoutWeight(1).height(42).backgroundColor(ACCENT).onClick(() => this.createMember())
        Button('取消').layoutWeight(1).height(42).backgroundColor('#EEF3FF').fontColor(ACCENT)
          .onClick(() => (this.showForm = false))
      }
      .width('100%')
    }
    .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)
  }

  @Builder
  memberList() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('成员管理').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.members.length} 位成员 · 角色管理与访客限时授权`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('+ 新建').fontSize(12).height(36).padding({ left: 14, right: 14 }).backgroundColor(ACCENT)
          .onClick(() => (this.showForm = !this.showForm))
      }
      .width('100%').padding({ left: 16, right: 16, top: 16, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          if (this.showForm) this.createPanel()
          ForEach(this.members, (m: MemberRecord) => {
            this.memberCard(m)
          }, (m: MemberRecord) => m.id + ':' + m.role + ':' + (m.enabled ? '1' : '0')
            + ':' + (this.resetTargetId === m.id ? '1' : '0') + ':' + (m.displayName ?? ''))
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off)
    }
    .width('100%').height('100%').backgroundColor(BG)
  }

  build() {
    Column() {
      if (this.passTargetId.length > 0) {
        GuestPassPanel({
          userId: this.passTargetId,
          userName: this.passTargetName,
          onClose: () => {
            this.passTargetId = '';
            this.reload();
          }
        })
      } else {
        this.memberList()
      }
    }
    .width('100%').height('100%')
  }
}

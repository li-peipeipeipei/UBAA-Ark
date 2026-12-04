import { Logger } from '../../common/Logger';
import { Toast } from '../../common/Toast';
import { AccountEvents } from '../../common/AccountEvents';
import { selectMenuMaterial } from '../../common/SystemMaterial';
import { GlobalContext } from '../../common/GlobalContext';
import { ThemeStore, THEME_SYSTEM } from '../../common/ThemeStore';
import { topSafeInsetVp } from '../../common/ImmersiveUtil';
import { ApiService } from '../../network/ApiService';
import { CaptchaRecognizer } from '../../network/CaptchaRecognizer';
import { TokenStore } from '../../network/TokenStore';
import { AppColor, AppFont, AppSize } from '../../components/AppTheme';
import { SectionCard } from '../../components/CommonViews';
import { ConfirmDialog } from '../../components/ConfirmDialog';

/**
 * 其他设置页。
 *
 * 从「连接设置」迁出的两类非连接项：开发者调试（示例数据开关）与缓存清理。
 * 连接设置页只保留真正影响请求链路的认证入口 / 连接诊断 / 连接方式。
 */

@Component
export struct OtherSettingsPage {
  @State private demoMode: boolean = false;
  @State private themeMode: string = THEME_SYSTEM;
  /** 沙箱里验证码模型的占用字节数（0 = 未落地）。 */
  @State private modelBytes: number = 0;
  /** 连点各项要先关上一个弹窗，两个 CustomDialog 同时打开会互相顶掉。 */
  private cacheDialogCtrl: CustomDialogController | null = null;

  aboutToAppear(): void {
    this.demoMode = TokenStore.getDemoMode();
    this.themeMode = ThemeStore.getMode();
    this.modelBytes = CaptchaRecognizer.modelSize();
  }

  private themeOptions(): SelectOption[] {
    return [{ value: '跟随系统' }, { value: '开启' }, { value: '关闭' }];
  }

  aboutToDisappear(): void {
    if (this.cacheDialogCtrl !== null) {
      this.cacheDialogCtrl.close();
      this.cacheDialogCtrl = null;
    }
  }

  /**
   * 系统默认确认弹窗：缓存清理、释放模型共用，各自定义标题 / 提示 / 回调。
   * `danger` 用于释放模型这类「占空间但删了会自动重建」的提示强调。
   */
  private showConfirm(title: string, message: string, onConfirm: () => void,
    danger: boolean = false): void {
    if (this.cacheDialogCtrl !== null) {
      this.cacheDialogCtrl.close();
    }
    this.cacheDialogCtrl = new CustomDialogController({
      builder: ConfirmDialog({
        title: title,
        message: message,
        danger: danger,
        onConfirm: onConfirm
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      customStyle: true
    });
    this.cacheDialogCtrl.open();
  }

  /**
   * 清除全部业务缓存（磁盘 + 进程内 + 最近使用 + 卡片快照），并按需退出登录。
   *
   * 统一走 `ApiService.clearAllCaches()`：覆盖所有页面首帧缓存、课表、各子系统
   * 会话态与桌面卡片快照，不再只清课表那一份。
   */
  private async clearCache(withLogout: boolean): Promise<void> {
    ApiService.clearAllCaches();

    if (withLogout) {
      try {
        await ApiService.logout();
      } catch (error) {
        Logger.warn('退出登录异常：' + (error as Error).message);
      }
      // 从二级页发起的退出：通知主容器切回登录页（MinePage 的 onLogout 够不到这里）。
      AccountEvents.requestLogout();
      Toast.show('已清除缓存并退出登录');
    } else {
      Toast.show('已清除全部缓存');
    }
  }

  /** 把模型占用字节数格式化为易读文本。 */
  private formatSize(bytes: number): string {
    if (bytes <= 0) {
      return '未占用';
    }
    return (bytes / 1024 / 1024).toFixed(1) + ' MB';
  }

  /** 释放验证码模型：删沙箱副本 + native 会话，下次识别时自动重建。 */
  private releaseModel(): void {
    const freed: number = CaptchaRecognizer.clearModel();
    this.modelBytes = CaptchaRecognizer.modelSize();
    Toast.show(freed > 0 ?
      ('已释放 ' + this.formatSize(freed) + '，下次识别验证码时自动重建') :
      '验证码模型未占用空间');
  }

  build() {
    Scroll() {
      Column({ space: AppSize.gapLarge }) {
        // 深色模式单行卡块：上下留白与其他纯文字块一致（各 cardPadding=16vp）。
        // 透明 Select 放在最上层铺满整卡，直接接管点击 —— 之前放在下层靠命中穿透，
        // 左侧「深色模式」文字区域的点击会被上层 Row 拦掉，只有右侧能弹菜单。
        Stack() {
          // 显示层（下层）：文字与当前值 + 箭头，垂直居中。
          Row() {
            Text('深色模式')
              .fontSize(AppFont.subtitle)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppColor.textPrimary)
              .layoutWeight(1)
            Row({ space: 6 }) {
              Text(ThemeStore.displayName(this.themeMode))
                .fontSize(AppFont.body)
                .fontColor(AppColor.textSecondary)
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(14)
                .fontColor([AppColor.textTertiary])
            }
          }
          .width('100%')
          .height(52)
          .padding({ left: AppSize.cardPadding, right: AppSize.cardPadding })
          .alignItems(VerticalAlign.Center)

          // 触发层（上层）：透明且铺满整卡，菜单样式（材质 / 勾选 / 分隔线）保持系统原生。
          Select(this.themeOptions())
            .value(ThemeStore.displayName(this.themeMode))
            .selected(ThemeStore.indexOf(this.themeMode))
            .menuSystemMaterial(selectMenuMaterial())
            .optionWidth(120)
            // 菜单右边缘对齐卡片右边缘（屏幕最右侧），不跟随默认值 START 靠左弹。
            .menuAlign(MenuAlignType.END)
            .font({ size: AppFont.body })
            .onSelect((index: number) => {
              const mode: string = ThemeStore.modeAt(index);
              this.themeMode = mode;
              ThemeStore.apply(mode, GlobalContext.getContext());
            })
            .width('100%')
            .height(52)
            .opacity(0)
        }
        .width('100%')
        .height(52)
        .backgroundColor(AppColor.surface)
        .borderRadius(AppSize.cardRadiusLarge)

        SectionCard({ compact: true, radius: AppSize.cardRadiusLarge, title: '存储空间', subtitle: '应用数据主要占用', showAction: false }) {
          Column() {
            Row() {
              Column({ space: 2 }) {
                Text('验证码识别模型')
                  .fontSize(AppFont.body)
                  .fontColor(AppColor.textPrimary)
                Text('用于自动识别登录验证码，删除后下次使用会自动重建')
                  .fontSize(AppFont.caption)
                  .fontColor(AppColor.textTertiary)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text(this.formatSize(this.modelBytes))
                .fontSize(AppFont.caption)
                .fontColor(AppColor.textTertiary)
            }
            .width('100%')

            if (this.modelBytes > 0) {
              Divider().color(AppColor.divider).strokeWidth(0.5)

              Row() {
                Text('释放验证码模型')
                  .fontSize(AppFont.body)
                  .fontColor(AppColor.danger)
                  .layoutWeight(1)
                SymbolGlyph($r('sys.symbol.chevron_right'))
                  .fontSize(14)
                  .fontColor([AppColor.danger])
              }
              .width('100%')
              .padding({ top: 8, bottom: 8 })
              .onClick(() => {
                this.showConfirm('释放验证码模型',
                  '将删除本地验证码识别模型，释放约 ' + this.formatSize(this.modelBytes) +
                  '。下次识别验证码时会自动重建，不影响自动识别功能。',
                  () => { this.releaseModel(); });
              })
            }
          }
          .width('100%')
        }

        SectionCard({ compact: true, radius: AppSize.cardRadiusLarge, title: '开发者调试', subtitle: '开发联调用：改用本地示例数据，不请求学校系统' }) {
          Column({ space: AppSize.gapSmall }) {
            Row() {
              Column({ space: 2 }) {
                Text('启用示例数据')
                  .fontSize(AppFont.body)
                  .fontColor(AppColor.textPrimary)
                Text('开启后所有接口调用返回本地示例，不发起任何网络请求')
                  .fontSize(AppFont.caption)
                  .fontColor(AppColor.textTertiary)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: this.demoMode })
                .selectedColor(AppColor.brand)
                .onChange((isOn: boolean) => {
                  this.demoMode = isOn;
                  TokenStore.setDemoMode(isOn);
                  // 数据源整体切换（真实 ↔ 示例）：常驻页签里已有的数据全部作废重拉。
                  ApiService.invalidateAccountData();
                  AccountEvents.notifyChanged();
                  Toast.show(isOn ? '示例数据已开启' : '示例数据已关闭');
                })
            }
            .width('100%')

            if (this.demoMode) {
              Text('当前为示例数据模式：界面上的人名、课表、成绩等均为开发者内置的假数据，' +
                '并非从学校系统获取。正式使用前请关闭本开关。')
                .fontSize(AppFont.caption)
                .fontColor(AppColor.warning)
                .width('100%')
            }
          }
          .width('100%')
        }

        SectionCard({ compact: true, radius: AppSize.cardRadiusLarge, title: '清除缓存', showAction: false }) {
          Column() {
            Row() {
              Text('清除缓存并退出登录')
                .fontSize(AppFont.body)
                .fontColor(AppColor.textPrimary)
                .layoutWeight(1)
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(14)
                .fontColor([AppColor.textTertiary])
            }
            .width('100%')
            .padding({ top: 8, bottom: 8 })
            .onClick(() => {
              this.showConfirm('清除缓存并退出登录',
                '将清除全部本地缓存和登录凭证，需重新登录并联网获取数据',
                () => { this.clearCache(true); });
            })

            Divider().color(AppColor.divider).strokeWidth(0.5)

            Row() {
              Text('清除缓存')
                .fontSize(AppFont.body)
                .fontColor(AppColor.textPrimary)
                .layoutWeight(1)
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(14)
                .fontColor([AppColor.textTertiary])
            }
            .width('100%')
            .padding({ top: 8, bottom: 8 })
            .onClick(() => {
              this.showConfirm('清除缓存',
                '将清除全部本地缓存，需联网重新获取数据',
                () => { this.clearCache(false); });
            })
          }
          .width('100%')
        }

        Blank()
          .height(AppSize.gapLarge)
      }
      .width('100%')
      .padding({
        left: AppSize.pagePadding,
        right: AppSize.pagePadding,
        top: AppSize.destTopInset(topSafeInsetVp()),
        bottom: AppSize.contentBottomInset
      })
      .constraintSize({ minHeight: '100%' })
    }
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .clip(false)
    .expandSafeArea()
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.pageBackground)
  }
}

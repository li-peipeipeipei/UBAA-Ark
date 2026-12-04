import { AppColor, AppFont, AppMaterial, AppSize } from './AppTheme';
import { MaterialCardLayer } from './MaterialCardLayer';
import { immersiveMaterialActive } from '../common/SystemMaterial';

/**
 * 系统默认样式的居中确认弹窗。
 *
 * 版式对齐参考图：约 90% 宽、cardRadiusLarge 圆角、半透明材质卡；
 * 居中粗体标题 + 居中正文 + 底部「取消 | 确定」两个文字按钮（中间竖线分隔）。
 *
 * 与旧版「标题下横线 + 胶囊按钮」的区别：按钮是纯文字、没有独立底色，
 * 这才有系统默认弹窗的观感。危险操作传 `danger: true`，标题和确认文字变红。
 *
 * `cancelText` 传空串 = 只有一个「知道了」按钮（纯提示）。
 */
@CustomDialog
export struct ConfirmDialog {
  controller?: CustomDialogController;
  title: string = '';
  message: string = '';
  confirmText: string = '确定';
  cancelText: string = '取消';
  danger: boolean = false;
  onConfirm: () => void = () => {
  };
  private readonly materialActive: boolean = immersiveMaterialActive();

  build() {
    if (this.materialActive) {
      this.immersiveCard();
    } else {
      this.glassCard();
    }
  }

  @Builder
  body() {
    Column() {
      Text(this.title)
        .fontSize(AppFont.title)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.danger ? AppColor.danger : AppColor.textPrimary)
        .textAlign(TextAlign.Center)
        .width('100%')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Scroll() {
        Text(this.message)
          .fontSize(AppFont.subtitle)
          .fontColor(AppColor.textSecondary)
          .textAlign(TextAlign.Center)
          .width('100%')
          .lineHeight(22)
      }
      .width('100%')
      .constraintSize({ maxHeight: 180 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .margin({ top: 14 })

      Row() {
        if (this.cancelText.length > 0) {
          Text(this.cancelText)
            .fontSize(AppFont.subtitle)
            .fontColor(AppColor.textSecondary)
            .height(44)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              if (this.controller !== undefined) {
                this.controller.close();
              }
            })

          // 两个文字按钮之间的竖线（系统默认弹窗的分隔形式）。
          Column()
            .width(0.5)
            .height(24)
            .backgroundColor(AppColor.divider)
        }

        Text(this.confirmText)
          .fontSize(AppFont.subtitle)
          .fontColor(this.danger ? AppColor.danger : AppColor.brand)
          .height(44)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            if (this.controller !== undefined) {
              this.controller.close();
            }
            this.onConfirm();
          })
      }
      // 实测参考图：按钮字形顶距弹窗顶 95vp，正文行底约 76vp → 间距约 4vp。
      // 旧的 24vp 把弹窗撑得过高，是「大小不一样」的主因。
      .width('100%')
      .margin({ top: 4 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }

  /**
   * 实测参考图弹窗尺寸（1316×2832 截图，密度 3.5）：
   * 宽 1204px = 344vp（左右边距各 16vp）、高 486px = 139vp、圆角约 112px = 32vp。
   * 内容带：标题顶距弹窗顶 18vp、正文顶 57vp、按钮顶 95vp、底部余 14vp。
   * 因此外壳左右 padding 16、上下 16，圆角固定 32vp，不再用 24vp 的 cardRadiusLarge。
   */
  private readonly dialogRadius: number = 32;

  /** 沉浸材质卡（API ≥ 26）。 */
  @Builder
  immersiveCard() {
    Stack() {
      MaterialCardLayer({ layerRadius: this.dialogRadius })
      Column() {
        this.body()
      }
      .width('100%')
      .padding({ top: 16, bottom: 16, left: 20, right: 20 })
    }
    .width('calc(100% - 32vp)')
    .constraintSize({ maxWidth: 480 })
    .borderRadius(this.dialogRadius)
    .backgroundColor(Color.Transparent)
  }

  /** 兜底玻璃卡（低版本设备）。 */
  @Builder
  glassCard() {
    Column() {
      this.body()
    }
    .width('calc(100% - 32vp)')
    .constraintSize({ maxWidth: 480 })
    .padding({ top: 16, bottom: 16, left: 20, right: 20 })
    .backdropBlur(AppMaterial.blurLarge)
    .backgroundColor(AppColor.glassSurface)
    .border({ width: 0.5, color: AppColor.divider })
    .borderRadius(this.dialogRadius)
  }
}

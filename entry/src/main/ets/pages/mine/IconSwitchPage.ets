import { AppColor, AppFont, AppSize } from '../../components/AppTheme';
import { topSafeInsetVp } from '../../common/ImmersiveUtil';
import { Toast } from '../../common/Toast';
import { isApi26OrAbove } from '../../common/SystemMaterial';
import { ICON_OPTIONS, IconOption, IconScheme, IconStore, KEY_APP_ICON_SCHEME } from '../../common/IconStore';

/**
 * 切换应用图标页。
 *
 * 四个方案对应 AppScope/app.json5 的 alternateIcons（API 26.0.0+）：
 * A 标识浅/深 + 原版 UBAA 浅/深。点选后调用 bundleManager.setAlternateIcon 生效，
 * 偏好由 IconStore 落盘，重启由 EntryAbility.restore 同步。
 *
 * 页面顶部两行说明文字 + 4 个图标：选中态是贴合图标圆角的蓝色外框，图标本身不放文字。
 */
@Component
export struct IconSwitchPage {
  stack: NavPathStack = new NavPathStack();

  @StorageLink(KEY_APP_ICON_SCHEME) private current: string = IconScheme.DEFAULT;
  @State private applying: boolean = false;

  private async choose(key: string): Promise<void> {
    if (this.applying || key === this.current) {
      return;
    }
    this.applying = true;
    const supported: boolean = isApi26OrAbove();
    const ok: boolean = await IconStore.apply(key);
    this.current = key;
    this.applying = false;
    if (!supported) {
      Toast.show('当前系统不支持动态图标，需 HarmonyOS API 26 及以上', 2500);
    } else if (ok) {
      Toast.show('图标已切换，请返回桌面查看', 2500);
    } else {
      Toast.show('切换失败，请重试', 2000);
    }
  }

  /** 单个图标方案：贴合圆角的蓝色外框表示已选，无文字。 */
  @Builder
  optionCard(option: IconOption) {
    Column() {
      Stack() {
        Image(option.previewIcon)
          .width(152)
          .height(152)
          .borderRadius(34)
          .draggable(false)
        if (option.key === this.current) {
          // 空 Column 只画边框：套在图标外层，圆角随图标等比放大，不遮挡图片本身。
          Column()
            .width(162)
            .height(162)
            .borderRadius(38)
            .border({ width: 3, color: AppColor.brand })
        }
      }
      .width(162)
      .height(162)
    }
    .width('100%')
    .height(182)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.choose(option.key);
    })
  }

  build() {
    Scroll() {
      Column({ space: AppSize.gap }) {
        // 顶部两行限制说明：仅桌面图标生效，启动遮罩不跟随。
        Column({ space: 2 }) {
          Text('因系统限制，仅可更改桌面图标')
            .fontSize(AppFont.caption)
            .fontColor(AppColor.textTertiary)
            .lineHeight(18)
            .width('100%')
          Text('启动遮罩显示的图标无法跟随本页面的更改')
            .fontSize(AppFont.caption)
            .fontColor(AppColor.textTertiary)
            .lineHeight(18)
            .width('100%')
        }
        .width('100%')

        // 2×2 图标网格（选中态用蓝色外框，不放文字框）
        Grid() {
          ForEach(ICON_OPTIONS, (option: IconOption) => {
            GridItem() {
              this.optionCard(option)
            }
          }, (option: IconOption) => option.key)
        }
        .columnsTemplate('1fr 1fr')
        .rowsGap(12)
        .columnsGap(12)
        .width('100%')

        Blank().height(AppSize.contentBottomInset)
      }
      .width('100%')
      .padding({
        left: AppSize.pagePadding,
        right: AppSize.pagePadding,
        // 网格整体再下移一点。
        top: AppSize.destTopInset(topSafeInsetVp()) + 12,
        bottom: 0
      })
      .constraintSize({ minHeight: '100%' })
      .translate({ y: -AppSize.contentTopLift })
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

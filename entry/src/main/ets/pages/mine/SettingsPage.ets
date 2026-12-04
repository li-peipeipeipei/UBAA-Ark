import {
  AppConfig,
  ConnectionMode,
  DEFAULT_ROUTE_POLICY,
  RoutePolicy,
  RoutePolicyMeta,
  allRoutePolicies,
  connectionModeName
} from '../../common/AppConfig';
import { DiagnosticResult, NetworkDiagnostics } from '../../network/NetworkDiagnostics';
import { RouteEngine } from '../../network/RouteEngine';
import { TokenStore } from '../../network/TokenStore';
import { AppColor, AppFont, AppSize } from '../../components/AppTheme';
import { topSafeInsetVp } from '../../common/ImmersiveUtil';
import { SectionCard, InfoRow } from '../../components/CommonViews';

/**
 * 连接设置页。
 *
 * 只暴露真正会影响请求链路的项：认证入口（只读）、连接诊断、连接方式。
 * 开发者调试与缓存清理已迁到「其他设置」页。
 *
 * 「服务地址」与「WebVPN 地址助手」已移除：服务端下线后客户端直连校内上游，
 * 没有需要用户填写的地址；WebVPN 的入口固定是网关域名（d.buaa.edu.cn），
 * 具体资源地址由客户端按统一算法现算（见 LocalWebVpn）。
 */
@Component
export struct SettingsPage {
  @State private mode: ConnectionMode = ConnectionMode.DIRECT;
  @State private policy: RoutePolicy = DEFAULT_ROUTE_POLICY;
  @State private diagnosing: boolean = false;
  @State private diagnoseHeadline: string = '';
  @State private diagnoseDetail: string = '';
  @State private diagnoseOk: boolean = false;
  @State private loggedIn: boolean = false;

  aboutToAppear(): void {
    this.policy = TokenStore.getRoutePolicy();
    this.mode = TokenStore.getConnectionMode();
    this.loggedIn = TokenStore.hasLocalSession();
  }

  private async runDiagnostics(): Promise<void> {
    if (this.diagnosing) {
      return;
    }
    this.diagnosing = true;
    this.diagnoseHeadline = '正在检测…';
    this.diagnoseDetail = '';
    try {
      const result: DiagnosticResult = await NetworkDiagnostics.probe(this.mode);
      this.diagnoseOk = result.reachable;
      this.diagnoseHeadline = result.headline;
      this.diagnoseDetail = result.detail;
    } catch (error) {
      this.diagnoseOk = false;
      this.diagnoseHeadline = '检测失败';
      this.diagnoseDetail = (error as Error).message;
    } finally {
      this.diagnosing = false;
    }
  }

  @Builder
  policyRow(item: RoutePolicyMeta, last: boolean) {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text(item.displayName)
            .fontSize(AppFont.body)
            .fontColor(AppColor.textPrimary)
          Text(item.description)
            .fontSize(AppFont.caption)
            .fontColor(AppColor.textTertiary)
          if (item.policy === RoutePolicy.AUTO && this.policy === RoutePolicy.AUTO) {
            // 自动策略下把「现在实际走哪条」亮出来 —— 只写「自动」等于没写
            Text(RouteEngine.describeCurrent())
              .fontSize(AppFont.caption)
              .fontColor(AppColor.brand)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (item.policy === this.policy) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(18)
            .fontColor([AppColor.brand])
        }
      }
      .width('100%')
      .padding({ top: 8, bottom: 8 })
      .onClick(() => {
        if (item.policy === this.policy) {
          return;
        }
        this.policy = item.policy;
        this.mode = RouteEngine.resolvePolicy(item.policy);
        // 换方式 = 可能换上游域名，上一次的诊断结论已经不适用了
        this.diagnoseHeadline = '';
        this.diagnoseDetail = '';
        this.loggedIn = TokenStore.hasLocalSession(this.mode);
      })

      if (!last) {
        Divider().color(AppColor.divider).strokeWidth(0.5)
      }
    }
    .width('100%')
  }

  build() {
    Scroll() {
      Column({ space: AppSize.gapLarge }) {
        SectionCard({
          compact: true,
          bottomPadding: AppSize.cardPadding, // 底部是纯文字说明，保留原有留白
          radius: AppSize.cardRadiusLarge,
          title: '认证入口 · ' + connectionModeName(this.mode),
          subtitle: '客户端直连学校系统，登录态保存在本机',
          showAction: false
        }) {
          Column({ space: AppSize.gapSmall }) {
            InfoRow({
              label: '统一身份认证',
              value: AppConfig.authEntryDisplay(this.mode),
              showDivider: true
            })
            InfoRow({
              label: '会话校验',
              value: AppConfig.sessionCheckDisplay(this.mode),
              showDivider: true
            })
            InfoRow({
              label: '当前会话',
              value: this.loggedIn ? '已登录' : '未登录',
              showDivider: false
            })

            Text(this.mode === ConnectionMode.WEBVPN
              ? 'WebVPN 模式下所有校内地址都会加密后经 d.buaa.edu.cn 转发，校外可用。'
              : '校内直连要求设备处在校园网内（或已连接校园 VPN）；校外建议把连接方式设为「自动」。')
              .fontSize(AppFont.caption)
              .fontColor(AppColor.textTertiary)
              .width('100%')
          }
          .width('100%')
        }

        SectionCard({ compact: true, bottomPadding: AppSize.cardPadding, radius: AppSize.cardRadiusLarge, title: '连接诊断', subtitle: '探测统一认证入口与会话状态，区分「不在校园网 / 上游故障 / 未登录」' }) {
          Column({ space: AppSize.gapSmall }) {
            Row({ space: AppSize.gapSmall }) {
              Button(this.diagnosing ? '检测中…' : '开始检测')
                .fontSize(AppFont.body)
                .height(36)
                .backgroundColor(AppColor.brand)
                .fontColor(Color.White)
                .type(ButtonType.Capsule)
                .enabled(!this.diagnosing)
                .onClick(() => {
                  this.runDiagnostics();
                })
            }
            .width('100%')

            if (this.diagnoseHeadline.length > 0) {
              Text(this.diagnoseHeadline)
                .fontSize(AppFont.body)
                .fontColor(this.diagnoseOk ? AppColor.brand : AppColor.warning)
                .width('100%')
            }

            if (this.diagnoseDetail.length > 0) {
              Text(this.diagnoseDetail)
                .fontSize(AppFont.caption)
                .fontColor(AppColor.textSecondary)
                .width('100%')
                .lineHeight(20)
            }
          }
          .width('100%')
        }

        SectionCard({
          compact: true,
          radius: AppSize.cardRadiusLarge,
          title: '连接方式',
          subtitle: '自动 = 按校园网关可达性在直连 / WebVPN 之间切换；显式锁定后切换需重新登录',
          showAction: false
        }) {
          Column() {
            ForEach(allRoutePolicies(), (item: RoutePolicyMeta, index: number) => {
              this.policyRow(item, index === allRoutePolicies().length - 1)
            }, (item: RoutePolicyMeta) => item.policy)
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
        // 顶部让开「状态栏 + 悬浮标题栏（MINI，56vp）」。留白必须写在滚动内容里、
        // 而不是 DestShell 外壳上：视口仍从屏幕顶开始，内容才能滑进标题栏 + 状态栏
        // 那一段毛玻璃底板（DestShell 用 backdropBlur 补的那层）。
        top: AppSize.destTopInset(topSafeInsetVp()),
        // 底部为悬浮底栏留白。必须留在滚动内容里，不能留给 destination ——
        // 否则底栏背后永远是一块实心底板，毛玻璃透不出内容，看着就是「黑遮罩」。
        bottom: AppSize.contentBottomInset
      })
      .constraintSize({ minHeight: '100%' })
    }
    .scrollBar(BarState.Off)
    // 顶/底拖到边界时回弹（内容不足一屏也生效）
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    // 沉浸光感「三件套」之二 / 之三（配合 titleBar 的 enableComponentSafeArea）：
    // clip(false) 允许内容画到布局矩形之外，expandSafeArea() 让绘制区延伸进
    // 标题栏声明的组件安全区 —— 缺了它们标题栏的渐变模糊就没东西可糊。
    .clip(false)
    .expandSafeArea()
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.pageBackground)
  }
}

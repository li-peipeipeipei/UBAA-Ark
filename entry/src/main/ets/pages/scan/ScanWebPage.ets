import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../../common/Logger';
import { TokenStore, StoredCookie } from '../../network/TokenStore';
import { ConnectionMode } from '../../common/AppConfig';
import { LocalWebVpn } from '../../network/LocalWebVpn';
import { KEY_SCAN_WEB_URL } from '../../common/AppRouter';
import { AppColor, AppSize } from '../../components/AppTheme';
import { PullToRefresh } from '../../components/PullToRefresh';

/**
 * 扫一扫打开的全屏网页。
 *
 * ## 自动登录
 * 学校二维码指向的是校内站点（教务、iHome、图书馆…），这些站点与 App 共用
 * 统一认证的会话 Cookie。App 自己的请求走 RCP，Cookie 存在 `TokenStore` 的
 * 按路线分槽的罐里；ArkWeb 有独立的 Cookie 存储，两者不互通。所以进页时把
 * 当前路线的 Cookie 逐条 `configCookieSync` 注入 ArkWeb —— 以 Cookie 自己的
 * domain 为归属，而不是扫码地址，这样跳转到同域的其它校内页面也能带上。
 *
 * ## 路线
 * 扫码地址是「逻辑地址」，WEBVPN 模式下必须先过 `LocalWebVpn.rewrite` 换成
 * 网关地址，否则校外直接打校内域名必然超时。Cookie 也取同一路线的罐。
 *
 * ## 布局（与 SPOC 网页提交页同一套，纯 ArkUI 侧控制）
 * 原先靠网页内 `html,body{padding-bottom}` 把正文顶上去 —— 普通网页有效，但
 * 与 SPOC 的写法不统一，且不同站点的 padding 解析不一致。现改为：
 * - Web `layoutWeight(1)`，视口高度 = 外层高度 − 底部延伸块，网页自身滚动区
 *   止于底栏上沿，内容滚到底时最后一行完整可见，不依赖任何网页 DOM / CSS 注入；
 * - 底下垫一块 `contentBottomInset − 16`（手机 88vp / 侧栏 24vp）的固定白色
 *   Column，底栏背后透出的是这块延伸，与网页白底连成一片；
 * - 外层 `expandSafeArea(BOTTOM)` 铺到屏幕最底，两层高度相加正好满屏。
 * 平板横屏的左侧导航栏避让由 MainPage 的 HdsTabs padding 统一处理，这里不重复留白。
 */
@Component
export struct ScanWebPage {
  @StorageProp(KEY_SCAN_WEB_URL) private rawUrl: string = '';
  /** 系统深浅色（EntryAbility.onConfigurationUpdate 实时写入），用于网页反色与底部延伸块同步。 */
  @StorageProp('isDark') private isDark: boolean = false;
  @State private loadUrl: string = '';
  /** 主资源加载失败说明；非空时改绘本地错误页，不露出 WebView 的灰色错误页。 */
  @State private webError: string = '';
  /** 重定向循环只自动重试一次，防止 CAS 与业务站之间反复踢皮球。 */
  private redirectRetried: boolean = false;

  /**
   * Web 控制器由外壳 `ScanWebDestination` 传入并持有：返回键要在目的地层
   * (`onBackPressed`) 读取 `accessBackward()` 决定「网页后退」还是「退出页面」，
   * 两者必须是同一个 controller 实例。默认值仅用于独立预览。
   */
  controller: webview.WebviewController = new webview.WebviewController();

  /**
   * 深色模式修复：在文档根元素创建后、网页任何内容加载前，强制覆写
   * `color-scheme: light !important`。
   *
   * 背景（官方文档「Web深色模式适配」表1）：forceDarkAccess 只转换「不支持深色
   * 配色方案」的网页；若网页通过 `<meta name="color-scheme" content="light dark">`
   * 或 CSS 声明支持深色，Web 会跳过整页的反色转换。图书馆座位预约站正是这种
   * 情况——声明了支持深色却没有写 `@media(prefers-color-scheme: dark)` 样式，
   * 于是系统深色下网页仍是白底黑字。
   *
   * 覆写为 light 后网页进入「不支持深色」状态，forceDarkAccess 的 Chromium
   * 色值转换算法接管，高亮元素（白底）被转成深色，与系统主题一致。
   * 浅色模式下 forceDarkAccess 本身不生效，这段注入无副作用。
   */
  private darkSchemeScripts: Array<ScriptItem> = [
    {
      script: '(function(){try{var d=document.documentElement;if(!d)return;' +
        'var s=document.createElement("style");' +
        's.textContent="html,:root{color-scheme:light !important}";' +
        'd.appendChild(s)}catch(e){}})()',
      scriptRules: ['*']
    }
  ];

  aboutToAppear(): void {
    this.prepare();
  }

  private async prepare(): Promise<void> {
    const target = this.rawUrl.trim();
    Logger.info('扫一扫：扫码地址 ' + target);
    if (target.length === 0) {
      Logger.warn('扫一扫：没有拿到网页地址');
      return;
    }
    const mode: ConnectionMode = TokenStore.getConnectionMode();
    // WEBVPN 模式下扫码拿到的是校内逻辑地址，必须换成网关地址；DIRECT 原样返回。
    let realUrl: string = target;
    try {
      realUrl = await LocalWebVpn.rewrite(target, mode);
    } catch (error) {
      Logger.warn('扫一扫：地址改写失败，使用原地址 ' + (error as Error).message);
    }
    this.injectCookies(mode);
    Logger.info('扫一扫：实际加载 ' + realUrl);
    // Cookie 注入必须在 Web 组件首次加载页面之前完成 —— 先算好地址再挂载 Web。
    this.loadUrl = realUrl;
  }

  /**
   * 把当前路线的会话 Cookie 注入 ArkWeb。
   *
   * 关键两点（官方文档）：
   * 1. `configCookieSync` 每次只能设一条，value 必须是 Set-Cookie 格式；
   * 2. 归属用 Cookie 自己的 domain 构造的 URL，而不是扫码地址 —— 校内站点
   *    之间会互相 302（如 CAS 中转），按 domain 注入才能让整条链路都带上。
   */
  private injectCookies(mode: ConnectionMode, ssoOnly: boolean = false): void {
    let jar: StoredCookie[] = [];
    try {
      jar = TokenStore.loadCookies(mode);
    } catch (error) {
      Logger.warn('扫一扫：读取会话 Cookie 失败 ' + (error as Error).message);
      return;
    }
    const now: number = Date.now();
    let injected: number = 0;
    for (let i = 0; i < jar.length; i++) {
      const cookie: StoredCookie = jar[i];
      if (cookie.name.length === 0) {
        continue;
      }
      // 已过期（expiresAt>0 且已过时刻）的条目不注入；会话 Cookie（0）放行。
      if (cookie.expiresAt > 0 && cookie.expiresAt <= now) {
        continue;
      }
      const domain: string = cookie.domain.replace(/^\./, '').toLowerCase();
      if (domain.length === 0) {
        continue;
      }
      // 只保留统一认证域：业务站残留的 JSESSIONID 是 CAS 重定向死循环的常见
      // 诱因（业务站不认旧会话 → 302 到 SSO → SSO 签票回跳 → 又不认），重试时
      // 必须把它们剔除，让业务站从零建立会话。
      if (ssoOnly && domain.indexOf('sso.buaa.edu.cn') < 0) {
        continue;
      }
      const path: string = cookie.path.length > 0 && cookie.path.charAt(0) === '/' ? cookie.path : '/';
      const scheme: string = cookie.secure ? 'https://' : 'http://';
      let value: string = cookie.name + '=' + cookie.value + '; Path=' + path;
      // 显式 Domain（去掉前导点）：让同一主域下的跳转也带上；不带 domain 的
      // host-only Cookie 才只认注入 URL 的主机。
      if (cookie.domain.replace(/^\./, '').indexOf('.') > 0) {
        value += '; Domain=' + domain;
      }
      if (cookie.secure) {
        value += '; Secure';
      }
      if (cookie.expiresAt > 0) {
        value += '; Max-Age=' + Math.max(0, Math.floor((cookie.expiresAt - now) / 1000));
      }
      try {
        // 第 4 个参数 true：允许覆盖 HttpOnly 的会话 Cookie（统一认证的
        // JSESSIONID / CASTGC 常带 HttpOnly，不置 true 会被静默忽略）。
        webview.WebCookieManager.configCookieSync(scheme + domain + path, value, false, true);
        injected += 1;
      } catch (error) {
        // 单条失败不影响其它 Cookie（比如 domain 含非法字符）。
        Logger.warn('扫一扫：Cookie ' + cookie.name + ' 注入失败 ' + (error as BusinessError).message);
      }
    }
    Logger.info('扫一扫：已注入 ' + injected + ' 条会话 Cookie（路线 ' + mode +
      '，仅 SSO ' + ssoOnly + '）');
  }

  /** 原页面内容。下拉刷新由外层 `build()` 的 PullToRefresh 提供。 */
  @Builder
  pageContent() {
    Column() {
      if (this.loadUrl.length > 0 && this.webError.length === 0) {
        Web({ src: this.loadUrl, controller: this.controller })
          .width('100%')
          // 视口高度 = 外层高度 − 底部延伸块；网页自己的滚动区自然止于底栏上沿。
          // 不做 expandSafeArea(BOTTOM)，否则视口又铺到底栏背后，内容仍被盖住。
          .layoutWeight(1)
          // 网页深色模式跟随系统，未适配深色的校内站点由 forceDarkAccess 反色。
          // 背景色显式跟随系统，避免加载瞬间白闪，且与底部延伸块同色。
          .darkMode(WebDarkMode.Auto)
          .forceDarkAccess(true)
          .backgroundColor(this.isDark ? Color.Black : Color.White)
          .domStorageAccess(true)
          .javaScriptAccess(true)
          // 文档创建时注入 color-scheme 覆写，让 forceDarkAccess 接管反色（见
          // darkSchemeScripts 注释）。必须在 Web 加载前挂上，reload 后也会自动重注入。
          .javaScriptOnDocumentStart(this.darkSchemeScripts)
          .mixedMode(MixedMode.All)
          .metaViewport(true)
          .zoomAccess(false)
          // Web 嵌在 Refresh 里必须声明嵌套滚动（官方「Web组件嵌套滚动」）：
          // 网页内容优先滚，滚到顶部后再把下拉交给 Refresh。
          .nestedScroll({
            scrollUp: NestedScrollMode.PARENT_FIRST,
            scrollDown: NestedScrollMode.SELF_FIRST
          })
          .onPageEnd((event) => {
            Logger.info('扫一扫：网页加载完成 ' + (event ? event.url : ''));
          })
          .onErrorReceive((event: OnErrorReceiveEvent) => {
            if (event.error === undefined) {
              return;
            }
            const info: string = event.error.getErrorInfo();
            const mainFrame: boolean = event.request !== undefined && event.request.isMainFrame();
            Logger.warn('扫一扫：资源加载失败 ' + info + '（主资源 ' + mainFrame + '）');
            if (!mainFrame || info.indexOf('TOO_MANY_REDIRECTS') < 0) {
              return;
            }
            if (this.redirectRetried) {
              this.webError = '网页重定向次数过多，请稍后重试';
              return;
            }
            this.redirectRetried = true;
            // CAS 死循环多为业务站残留 Cookie 与统一认证互相踢皮球：
            // 清掉 WebView 全部 Cookie，只注入 SSO 会话，让业务站重新换票。
            try {
              webview.WebCookieManager.clearAllCookiesSync();
            } catch (error) {
              Logger.warn('扫一扫：清理 Cookie 失败 ' + (error as BusinessError).message);
            }
            this.injectCookies(TokenStore.getConnectionMode(), true);
            try {
              this.controller.loadUrl(this.loadUrl);
            } catch (error) {
              this.webError = '网页加载失败，请重试';
              Logger.warn('扫一扫：重试加载失败 ' + (error as BusinessError).message);
            }
          })

        // 底栏背后的空白延伸：跟随系统深浅色，与反色后的网页底色一致。
        // ⚠️ 不能用 AppColor.pageBackground：它与网页反色后的底色不同源，会断带。
        // 高度：手机端比 contentBottomInset(104vp) 少 16vp → 上沿下移，可多露一行正文；
        // 侧栏形态（24vp，无悬浮底栏）保持原值，避免减完只剩 8vp。
        Column()
          .width('100%')
          .height(AppSize.contentBottomInset > 50 ? AppSize.contentBottomInset - 16 : AppSize.contentBottomInset)
          .backgroundColor(this.isDark ? Color.Black : Color.White)
      } else if (this.webError.length > 0) {
        // 本地错误页：不能露出 WebView 自带的灰色错误页（深色反色后几乎看不见字）。
        Column({ space: 12 }) {
          Text('网页加载失败')
            .fontSize(18)
            .fontColor(AppColor.textPrimary)
          Text(this.webError)
            .fontSize(14)
            .fontColor(AppColor.textSecondary)
          Button('重新加载')
            .fontSize(14)
            .onClick(() => {
              // 卸载错误页 → Web 按原地址重新挂载；Cookie 已在自动重试时清理为仅 SSO。
              this.webError = '';
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else {
        Column({ space: 12 }) {
          Text('无法打开这个二维码')
            .fontSize(18)
            .fontColor(AppColor.textPrimary)
          Text('请确认扫描的是学校网站链接')
            .fontSize(14)
            .fontColor(AppColor.textSecondary)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    // 外层铺到屏幕最底（含悬浮底栏背后），给上面的「Web + 延伸块」提供总高度。
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    .clip(false)
    .backgroundColor(AppColor.pageBackground)
  }

  build() {
    PullToRefresh({
      onRefresh: async () => {
        try {
          // 重刷当前地址：不重新走地址改写 / Cookie 注入，避免会话被二次处理。
          this.controller.refresh();
          // ⚠️ controller.refresh() 是同步 void，若直接 resolve，PullToRefresh 会在
          // 同一微任务里把 showSpinner / refreshing 置回 false；ArkUI 按帧渲染
          // （约 16ms），LoadingProgress 还没绘制就被卸载 —— 下拉有响应、页面也
          // 刷新了，唯独看不到转圈（真机已见）。等 600ms 保证动画至少可见一帧。
          await new Promise<void>((resolve: () => void) => {
            setTimeout(() => { resolve(); }, 600);
          });
        } catch (error) {
          Logger.warn('扫一扫网页：刷新失败 ' + (error as BusinessError).message);
        }
      },
      contentBuilder: () => {
        this.pageContent();
      }
    })
  }
}

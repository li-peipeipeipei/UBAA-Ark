import { AppColor } from '../components/AppTheme';
import { Logger } from '../common/Logger';
import { ConnectionMode, RoutePolicy } from '../common/AppConfig';
import { ApiError } from '../network/ApiError';
import { ApiService } from '../network/ApiService';
import { RouteEngine } from '../network/RouteEngine';
import { TokenStore } from '../network/TokenStore';
import { LoginPage } from './auth/LoginPage';
import { MainPage } from './MainPage';
import { UserData } from '../model/ApiTypes';

/**
 * 应用入口页。
 *
 * 职责只有一件：决定首帧展示「登录」还是「主页」。
 * 已登录但会话在上游失效时，静默回退到登录页，不做弹窗打扰。
 *
 * 两套登录态都要认：
 * - `StoredSession`（JWT）—— 中转模式的历史遗留；
 * - `LocalAuthSession`（上游 Cookie）—— 本地模式，登录态是 Cookie 而非令牌，
 *   因此不能用 `session.isValid()`（它只看 refreshToken）来判定登录与否。
 *
 * ⚠️ 这里**没有** loading 态：会话判定是同步的（读本地存储），首帧就能定下来。
 * 早先那版「先探测、探测完再进主页」已经被「先亮界面 + 后台自检」取代
 * （探测要往返上游，横竖屏重建时会闪一段「正在恢复登录状态…」）。
 */
/**
 * 上次成功自检的时刻（模块级）。
 *
 * 横竖屏切换会重建 `Index`，而 `aboutToAppear` 每次都会发一次 `status()` ——
 * 平板来回转几次屏就是好几次多余往返。成功过一次就 5 分钟内不再重复；
 * 失败不记录，下次重建还会重试（网络抖动时自我修复）。
 */
let lastVerifiedAt: number = 0;
/** 复检间隔。 */
const VERIFY_INTERVAL_MS: number = 5 * 60 * 1000;

@Entry
@Component
struct Index {
  @State private loggedIn: boolean = false;
  /**
   * 后台自检的代次。
   *
   * 自检是一次网络往返，期间用户可能已经在登录页登录成功（或刚从 401 退回登录页又登进来）。
   * 迟到的旧结果如果照旧落地，会把刚登录的用户直接弹回登录页。
   * 每次自检发起时叫一次号，落地前比对；登录成功 / 登出时也递增，作废在途结果。
   */
  private verifySeq: number = 0;

  aboutToAppear(): void {
    // 诊断横竖屏切换后的「重载」发生在哪一层：这条打印说明 Index 组件被重建了
    Logger.info('Index aboutToAppear');

    // 自动路线下先把「活会话所在的那条路」找回来（同步、无请求）：
    // 故障切换可能把路线钉到一条还没登录的路上，不先校正会平白弹出登录页。
    RouteEngine.ensureSessionRoute();

    const hasLocal: boolean = TokenStore.hasLocalSession();
    const session = TokenStore.getSession();
    if (!session.isValid() && !hasLocal) {
      return;
    }
    // **有会话就直接进主页**，探测放到后台。
    //
    // 原来是「先探测、探测完才进主页」，探测要往返上游（最坏重试 + 600ms 等待），
    // 于是横竖屏切换重建 Index 时会闪一段「正在恢复登录状态…」——那也是「APP 重载了」
    // 的一部分。改成先亮界面、后台自检：401 才回登录页，其余情况不打扰用户。
    this.loggedIn = true;
    // 5 分钟内成功自检过就不再重复（转屏会重建本组件）
    if (Date.now() - lastVerifiedAt < VERIFY_INTERVAL_MS) {
      return;
    }
    const seq: number = ++this.verifySeq;
    void this.verifyInBackground(seq);
  }

  /** 后台自检会话：只有上游明确说 401 才把用户请回登录页。 */
  private async verifyInBackground(seq: number): Promise<void> {
    try {
      const status = await ApiService.status();
      if (seq !== this.verifySeq) {
        return; // 已被更新的状态取代（例如用户刚刚登录成功）
      }
      ApiService.persistUser(status.user);
      // 只有成功才记时间：失败不记，下次重建还会重试
      lastVerifiedAt = Date.now();
    } catch (error) {
      if (seq !== this.verifySeq) {
        return;
      }
      const apiError = error as ApiError;
      if (apiError instanceof ApiError && apiError.status === 401) {
        // 会话失效 ≠ 必须手输密码。对齐原版「双路线各自恢复」：
        // status() 打的是当前路线，但换网后**另一条**路线的会话往往还活着
        // （校内登录只建 DIRECT 槽 → 切蜂窝后 WebVPN 槽空，反之亦然）。
        // 只补当前路就弹登录页，正是「总提示重新登录、手动退出再登录才正常」的成因。
        const current: ConnectionMode = TokenStore.getConnectionMode();
        const other: ConnectionMode = current === ConnectionMode.DIRECT
          ? ConnectionMode.WEBVPN : ConnectionMode.DIRECT;

        // ① 先把「活会话所在的那条路」找回来（同步、无请求），避免对空路补登。
        RouteEngine.ensureSessionRoute();
        // ② 补当前路（上游明确 401，force 跳过冷却）。
        let restored: boolean = await ApiService.ensureSession(current, true);
        let restoredMode: ConnectionMode = current;
        // ③ 当前路补不回来，再补另一条路 —— 等价于手动登录的 loginDual 效果。
        if (!restored) {
          restored = await ApiService.ensureSession(other, true);
          if (restored) {
            restoredMode = other;
            // 只有 AUTO 策略才钉路；显式策略下不动用户选择，只把会话补回来。
            if (TokenStore.getRoutePolicy() === RoutePolicy.AUTO) {
              RouteEngine.pinMode(other);
            }
          }
        }
        if (seq !== this.verifySeq) {
          return;
        }
        if (restored) {
          Logger.info('会话已用已保存凭据静默恢复（路线 ' + restoredMode + '）');
          lastVerifiedAt = Date.now();
          return;
        }
        // 两条路都无法恢复：清当前槽（另一条可能仍有活会话，清全量会浪费），
        // 回到登录页让用户重新认证。
        TokenStore.clear();
        TokenStore.clearLocalSession(current);
        lastVerifiedAt = 0;
        Logger.warn('两条路线均无法静默恢复，需要重新登录');
        this.loggedIn = false;
      } else {
        // 网络抖动：不打扰用户，数据页自己会重试
        Logger.warn('会话自检失败（忽略，页面会自行重试）：' + (error as Error).message);
      }
    }
  }

  build() {
    Column() {
      if (this.loggedIn) {
        MainPage({
          onLogout: () => {
            this.verifySeq++;
            // 换账号后要重新校验：清掉时间戳
            lastVerifiedAt = 0;
            this.loggedIn = false;
          }
        })
      } else {
        LoginPage({
          onLoginSuccess: (user: UserData) => {
            // 登录成功：作废可能还在飞的自检（它带的是旧会话的结论）
            this.verifySeq++;
            // 刚登录成功本身就是最强的会话证明，不必立刻再自检一次
            lastVerifiedAt = Date.now();
            this.loggedIn = true;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppColor.pageBackground)
  }
}

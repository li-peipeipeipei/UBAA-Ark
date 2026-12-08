/**
 * 全局配置。
 *
 * ## 架构现状（重要）
 *
 * UBAA 原本有三条链路，其中 SERVER_RELAY（自建 Ktor 服务端代抓 CAS 并签发 JWT）
 * **已停止部署**。因此本项目不再有「服务地址」可配 —— 登录与取数全部由客户端
 * 直接对接校内上游：
 *
 * ```
 *  DIRECT ：https://sso.buaa.edu.cn、https://uc.buaa.edu.cn …（需校园网）
 *  WEBVPN ：同样的上游，但经 https://d.buaa.edu.cn 加密转发（校外可用）
 * ```
 *
 * 两种模式访问的是同一批上游，区别只在地址是否经过网关改写（见 LocalWebVpn）。
 * 历史遗留的 `/api/v1/*` 常量与 TokenStore 里的服务地址读写保留着，供中转模式
 * 万一恢复时复用，但登录链路已不再依赖它们。
 */
export class AppConfig {
  /** WebVPN 网关域名（校外访问时的唯一入口）。 */
  static readonly WEBVPN_GATEWAY_HOST: string = 'd.buaa.edu.cn';

  /** 校内统一身份认证主机。 */
  static readonly UPSTREAM_SSO_HOST: string = 'sso.buaa.edu.cn';

  /** 校内用户中心主机（会话校验 / 个人信息）。 */
  static readonly UPSTREAM_UC_HOST: string = 'uc.buaa.edu.cn';

  /** 校内教务主机（课表 / 成绩 / 考试）。 */
  static readonly UPSTREAM_BYXT_HOST: string = 'byxt.buaa.edu.cn';

  /**
   * 历史遗留：SERVER_RELAY 的服务地址。
   *
   * 服务端目前已停止部署（该地址上的 /health/ready、/api/v1/* 均为 nginx 5xx），
   * 保留仅为兼容旧配置读写路径，登录流程不再使用。
   */
  static readonly DEFAULT_API_BASE_URL: string = 'https://ubaa.mofrp.top:2021';

  /** 统一 API 前缀（历史遗留，配合 DEFAULT_API_BASE_URL 使用）。 */
  static readonly API_PREFIX: string = '/api/v1';

  /**
   * 客户端版本号，用于 User-Agent、关于页与「检查更新」。
   *
   * ⚠️ **不要让它和 `AppScope/app.json5` 的 `versionName` 漂移**：这个常量曾经
   * 停在 `0.1.0`，而安装包已经是 `0.9.0`，关于页和 UA 都在报错误的版本号。
   * 现在启动时由 `EntryAbility` 用 `bundleManager` 读安装包里的真实 `versionName`
   * 覆盖（见 `applyVersionName`），这里的字面量只作为读取失败时的兜底。
   */
  static APP_VERSION: string = '0.9.3';

  /** 用安装包里真实的 versionName 覆盖上面的兜底值（启动时调用一次）。 */
  static applyVersionName(versionName: string): void {
    if (versionName !== undefined && versionName !== null && versionName.length > 0) {
      AppConfig.APP_VERSION = versionName;
    }
  }

  /** 应用展示名（与 AppScope 的 app_name 保持一致）。 */
  static readonly APP_DISPLAY_NAME: string = 'UBAA';

  /** 上游开源项目主页（MIT）。关于页与开源许可页展示，属许可证要求的署名。 */
  static readonly ORIGINAL_PROJECT_NAME: string = 'BUAASubnet / UBAA';
  static readonly ORIGINAL_PROJECT_URL: string = 'https://github.com/BUAASubnet/UBAA';

  /** 本鸿蒙版本的维护者与仓库（原作者要求在介绍中注明独立维护）。 */
  static readonly THIS_PROJECT_URL: string = 'https://github.com/li-peipeipeipei/UBAA-HarmonyOS';

  /**
   * 工信部 ICP 备案号。
   *
   * 《非经营性互联网信息服务备案管理办法》第十三条要求 App 在显著位置标明备案编号，
   * 并链接工信部备案管理系统供公众查询。「我的」页退出登录下方与关于页展示此号，
   * 点击跳转 BEIAN_URL。变更备案后须同步更新此常量。
   */
  static readonly ICP_FILING_NUMBER: string = '京ICP备2026084846号';
  static readonly BEIAN_URL: string = 'https://beian.miit.gov.cn';

  /**
   * 隐私政策约定的联系邮箱。
   *
   * ⚠️ 上架前必须替换为真实可收信地址：华为审核会人工核对隐私政策里的联系方式，
   * 留占位符或不可达地址会以「隐私政策不合规」驳回。替换时同步修改
   * `docs/legal/privacy-policy.md` 末尾的同一项。
   */
  static readonly CONTACT_EMAIL: string = '2064465763@qq.com';

  /** 隐私政策 / 用户协议生效日期（与 docs/legal 下的文档保持一致）。 */
  static readonly POLICY_EFFECTIVE_DATE: string = '2026 年 11 月 11 日';

  /** 连接超时（毫秒）。 */
  static readonly CONNECT_TIMEOUT: number = 10000;

  /** 读写超时（毫秒）。 */
  static readonly READ_TIMEOUT: number = 30000;

  /** 本地持久化文件名。 */
  static readonly PREF_STORE_NAME: string = 'ubaa_pref';

  /** 应用级缓存键。 */
  static readonly PREF_API_BASE_URL: string = 'api_base_url';
  static readonly PREF_CLIENT_ID: string = 'client_id';
  static readonly PREF_CONNECTION_MODE: string = 'connection_mode';
  /** 路线策略（AUTO / DIRECT / WEBVPN）。AUTO 下实际模式存 `PREF_AUTO_PINNED_MODE`。 */
  static readonly PREF_ROUTE_POLICY: string = 'route_policy';
  /** AUTO 策略下当前锁定的实际模式（由 RouteEngine 维护，重启后沿用最后一次可用路线）。 */
  static readonly PREF_AUTO_PINNED_MODE: string = 'auto_pinned_mode';
  static readonly PREF_DEMO_MODE: string = 'demo_mode';

  /** 历史遗留：按模式隔离的服务地址键。 */
  static baseUrlKey(mode: ConnectionMode): string {
    return AppConfig.PREF_API_BASE_URL + '_' + mode;
  }

  /** 历史遗留：各模式的默认服务地址（服务端已下线，两模式同值）。 */
  static defaultBaseUrl(mode: ConnectionMode): string {
    return AppConfig.DEFAULT_API_BASE_URL;
  }

  /** 历史遗留：连通性自检探针路径。 */
  static readonly HEALTH_PATH: string = '/health/ready';

  /** 取地址中的「主机:端口」部分，用于错误提示与诊断展示。 */
  static hostOf(url: string): string {
    let value = url.trim();
    const schemeIndex = value.indexOf('://');
    if (schemeIndex >= 0) {
      value = value.substring(schemeIndex + 3);
    }
    const slashIndex = value.indexOf('/');
    if (slashIndex >= 0) {
      value = value.substring(0, slashIndex);
    }
    return value.length > 0 ? value : url;
  }

  /** 当前模式下「统一认证入口」的展示文案。 */
  static authEntryDisplay(mode: ConnectionMode): string {
    return mode === ConnectionMode.WEBVPN
      ? AppConfig.UPSTREAM_SSO_HOST + '（经 ' + AppConfig.WEBVPN_GATEWAY_HOST + ' 加密转发）'
      : AppConfig.UPSTREAM_SSO_HOST + '（直连）';
  }

  /** 当前模式下「会话校验入口」的展示文案。 */
  static sessionCheckDisplay(mode: ConnectionMode): string {
    return mode === ConnectionMode.WEBVPN
      ? AppConfig.UPSTREAM_UC_HOST + '（经 ' + AppConfig.WEBVPN_GATEWAY_HOST + ' 加密转发）'
      : AppConfig.UPSTREAM_UC_HOST + '（直连）';
  }

  /** 演示模式提示语，登录页与设置页共用。 */
  static readonly DEMO_BANNER: string = '演示模式：数据全部来自本地示例，不会访问网络';
}

/**
 * 连接模式。
 *
 * - DIRECT：直连校内上游（sso / uc / byxt）。需处在校园网或已连校园 VPN。
 * - WEBVPN：同样直连校内上游，但地址经北航 WebVPN 网关（d.buaa.edu.cn）加密转发，
 *   校外可用，需先通过统一身份认证。
 *
 * 登录态（上游 Cookie）按模式各自隔离保存，切换模式不会互相污染
 * （见 TokenStore.modeScopedKey）。
 */
export enum ConnectionMode {
  DIRECT = 'DIRECT',
  WEBVPN = 'WEBVPN'
}

/** 首次启动、且用户从未选择过模式时的默认值。 */
export const DEFAULT_CONNECTION_MODE: ConnectionMode = ConnectionMode.DIRECT;

/**
 * 用户可选的路线策略（对齐上游 `RoutePolicy`，见 docs/tech/auto-route-switch.md）。
 *
 * - AUTO：按校园网关可达性**自动**在直连 / WebVPN 之间选择，无需用户判断自己在哪。
 * - DIRECT / WEBVPN：显式锁定，与旧行为一致。
 *
 * 注意区分：`RoutePolicy` 是「用户想怎么选」，`ConnectionMode` 是「本次实际走哪条」。
 * AUTO 下的 `ConnectionMode` 由 `RouteEngine` 维护（探测 + 故障切换），其余代码
 * 只读 `TokenStore.getConnectionMode()` 拿实际模式，不需要感知策略。
 */
export enum RoutePolicy {
  AUTO = 'AUTO',
  DIRECT = 'DIRECT',
  WEBVPN = 'WEBVPN'
}

/** 首次启动、且用户从未选择过策略时的默认值：自动（本功能的意义所在）。 */
export const DEFAULT_ROUTE_POLICY: RoutePolicy = RoutePolicy.AUTO;

export class RoutePolicyMeta {
  policy: RoutePolicy;
  displayName: string;
  description: string;

  constructor(policy: RoutePolicy, displayName: string, description: string) {
    this.policy = policy;
    this.displayName = displayName;
    this.description = description;
  }
}

export function allRoutePolicies(): RoutePolicyMeta[] {
  return [
    new RoutePolicyMeta(RoutePolicy.AUTO, '自动（推荐）',
      '探测校园网关自动选择：校内走直连，校外走 WebVPN；网络变化时自动切换'),
    new RoutePolicyMeta(RoutePolicy.DIRECT, '校内直连',
      '始终直接访问学校系统，需连接校园网或校园 VPN'),
    new RoutePolicyMeta(RoutePolicy.WEBVPN, 'WebVPN',
      '始终经 WebVPN 网关加密转发，校外可用，速度略慢')
  ];
}

export function routePolicyName(policy: RoutePolicy): string {
  const list = allRoutePolicies();
  for (let i = 0; i < list.length; i++) {
    if (list[i].policy === policy) {
      return list[i].displayName;
    }
  }
  return '自动（推荐）';
}

export class ConnectionModeMeta {
  mode: ConnectionMode;
  displayName: string;
  description: string;

  constructor(mode: ConnectionMode, displayName: string, description: string) {
    this.mode = mode;
    this.displayName = displayName;
    this.description = description;
  }
}

export function allConnectionModes(): ConnectionModeMeta[] {
  return [
    new ConnectionModeMeta(ConnectionMode.DIRECT, '校内直连',
      '直接访问学校统一认证与教务系统，需连接校园网或校园 VPN'),
    new ConnectionModeMeta(ConnectionMode.WEBVPN, 'WebVPN',
      '经 WebVPN 网关加密转发访问同样的校内系统，校外可用')
  ];
}

export function connectionModeName(mode: ConnectionMode): string {
  const list = allConnectionModes();
  for (let i = 0; i < list.length; i++) {
    if (list[i].mode === mode) {
      return list[i].displayName;
    }
  }
  return '未知模式';
}

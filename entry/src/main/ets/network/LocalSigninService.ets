import { AppConfig, ConnectionMode } from '../common/AppConfig';
import { DateUtil } from '../common/DateUtil';
import { Logger } from '../common/Logger';
import { ApiError } from './ApiError';
import { resolveLocation, UpstreamClient, UpstreamResponse } from './UpstreamClient';
import { SigninActionResult, SigninClass } from '../model/ApiTypes';
import { RouteScope } from './RouteScope';
import { SessionGuard } from './SessionGuard';

/**
 * 本地模式下的课堂签到（iclass「一体化课堂」，客户端直接对接校内上游）。
 *
 * ## 上游契约从哪来
 *
 * 协议主体来自原 UBAA 服务端的 `SigninClient.kt` / `SigninLoginNameSupport.kt`，
 * 写入边界与恢复语义按 2.1.0 `crates/ubaa_core/src/features/signin.rs`、
 * `internal/runtime.rs`、`facade/routing.rs` 收紧：
 *
 * | 本文件 | 上游依据 |
 * | --- | --- |
 * | `walkForLoginName` / `extractLoginName` | `SigninLoginNameSupport.kt` |
 * | `performLogin` / `fetchTodayClasses` | `SigninClient.kt` |
 * | `signIn` 写前复核 + 单次提交 + `outcome_unknown` | 2.1.0 `preflight_signin` / `request_non_idempotent` |
 * | 按路线隔离业务会话 + generation | 2.1.0 `RouteFeatureState` / `SigninCredential` |
 * | 取 loginName 失败时恢复所需路线 | 2.1.0 `recover_required_session(Signin)` |
 *
 * ## 为什么 iclass 要单独一套会话
 *
 * iclass 不属于 CAS 体系：它有自己的 `userId` + `sessionId`，登录后由服务端下发，
 * 之后所有请求靠请求头 `sessionId` 认人。SSO 会话正常也必须先「换成 iclass 会话」。
 * 该凭据按 DIRECT / WEBVPN 分槽，绝不跨路线复用。
 */

/* ============================== 上游地址 ============================== */

/** iclass 门户；跳转链会带回 `loginName`。端口 8346 与登录接口不同，不要统一。 */
const ICLASS_PORTAL_URL: string = 'https://iclass.buaa.edu.cn:8346/?type=jumpMyCenter';

/** iclass 登录入口（原 `SigninClient.login`）。 */
const ICLASS_LOGIN_URL: string = 'https://iclass.buaa.edu.cn:8347/app/user/login.action';

/** 课程排课 + 签到状态（原 `SigninClient.getClasses`）。 */
const ICLASS_COURSE_URL: string =
  'https://iclass.buaa.edu.cn:8347/app/course/get_stu_course_sched.action';

/**
 * 读接口基址。两种连接模式统一走 8347 的 https，路径不带 `eschool` 前缀；
 * 这是上游历史裁决，不因为二维码/提交用了别的端口而改。
 */
const ICLASS_API_BASE: string = 'https://iclass.buaa.edu.cn:8347/';

/**
 * 课堂签到**提交**入口（上游 2.0.3 `build_auto_signin_url` 裁决）。
 * 端口 8181、POST 无查询串、六个固定表单字段；`stu_scan_sign.action` 只用于二维码。
 */
const ICLASS_AUTO_SIGN_URL: string = 'https://iclass.buaa.edu.cn:8181/app/course/stu_auto_sign.action';

/** 二维码内容前缀；这是给扫码客户端打开的字符串，本机不请求它。 */
const ICLASS_QR_SCAN_URL: string =
  'http://iclass.buaa.edu.cn:8081/eschool/app/course/stu_scan_sign.action';

/** 二维码时间戳允许的前后偏移上限（与上游 `get_qr` 校验一致）。 */
const QR_OFFSET_LIMIT_MS: number = 60000;

/** 门户没带回 loginName 时显式换取一次。 */
const CAS_LOGIN_URL: string = 'https://' + AppConfig.UPSTREAM_SSO_HOST + '/login';

/** 跳转链最大跳数（原 `SIGNIN_LOGIN_REDIRECT_LIMIT`）。 */
const SIGNIN_LOGIN_REDIRECT_LIMIT: number = 8;

/** 提交结果不确定时的统一文案；必须先回读状态，不能自动重试。 */
const UNKNOWN_OUTCOME_MESSAGE: string =
  '签到结果未知，请刷新今日课堂确认状态后再决定是否重试';

/** 按路线缓存的会话上限与重试次数。 */
const FETCH_RETRY_LIMIT: number = 3;

/* ============================== 工具 ============================== */

function enc(value: string): string {
  return encodeURIComponent(value);
}

/** 把可能是字符串也可能是数字的上游字段统一成去空白的字符串。 */
function textOf(value: string | number | undefined): string {
  if (value === undefined || value === null) {
    return '';
  }
  if (typeof value === 'number') {
    return value.toString();
  }
  return (value as string).trim();
}

/** 百分号解码；非法转义时原样返回，不打断整条跳转链。 */
function percentDecode(text: string): string {
  if (text.indexOf('%') < 0) {
    return text;
  }
  try {
    return decodeURIComponent(text);
  } catch (error) {
    return text;
  }
}

/* ============================== 响应契约 ============================== */

/** iclass 的通用信封：`STATUS` 为 "0" / "200" / "success" 表示成功。 */
interface IclassEnvelope<T> {
  STATUS?: string | number;
  ERRCODE?: string | number;
  ERRMSG?: string;
  result?: T;
}

/** 登录返回的会话标识。 */
interface IclassLoginResult {
  id?: string | number;
  sessionId?: string;
}

/** 一堂课的排课与签到状态。 */
interface IclassCourseRaw {
  id?: string | number;
  courseName?: string;
  classBeginTime?: string;
  classEndTime?: string;
  signStatus?: string | number;
}

/** 签到返回体（只有 `result.stuSignStatus == "1"` 才算成功）。 */
interface IclassSignResult {
  stuSignStatus?: string | number;
}

/** 服务器时间戳在响应顶层，不在 `result` 里。 */
interface IclassTimestamp {
  timestamp?: string | number;
}

/** 只用来偷看 STATUS / ERRMSG 的轻量结构。 */
interface IclassStatusProbe {
  STATUS?: string | number;
  ERRMSG?: string;
}

/** 一条路线上的 iclass 业务会话；不写Preferences，退出登录/换账号时整体撤销。 */
class IclassCredential {
  readonly userId: string;
  readonly sessionId: string;

  constructor(userId: string, sessionId: string) {
    this.userId = userId;
    this.sessionId = sessionId;
  }
}

/* ============================== 服务 ============================== */

export class LocalSigninService {
  /** 按路线隔离的 iclass 凭据。 */
  private static credentials: Map<ConnectionMode, IclassCredential> = new Map();
  /** 同一路线的换取单飞，避免列表/写前复核/二维码并发跑多套 CAS。 */
  private static loginInflight: Map<ConnectionMode, Promise<IclassCredential>> = new Map();
  /**
   * 会话代次：失效、退出、账号切换时递增。旧任务即使晚返回也不得写入新会话。
   * 这里只增不减，退出时也不清空，否则在途任务会拿旧代次覆盖新状态。
   */
  private static generations: Map<ConnectionMode, number> = new Map();

  /** 登出/换账号：撤销全部业务会话；在途登录因代次变化无法回填。 */
  static reset(): void {
    LocalSigninService.credentials.clear();
    const modes: ConnectionMode[] = [ConnectionMode.DIRECT, ConnectionMode.WEBVPN];
    for (let i = 0; i < modes.length; i++) {
      LocalSigninService.bumpGeneration(modes[i]);
    }
  }

  /* ------------------------------ 对外 ------------------------------ */

  /**
   * 今日可签到的课堂（含已签 / 未签状态）。
   *
   * 写前复核与页面刷新共用这一入口。读请求允许在换网后重取一次，但每次都按
   * **当前路线**重新换取 iclass 会话，不把 A 路线的 sessionId 带去 B 路线。
   */
  static async fetchTodayClasses(): Promise<SigninClass[]> {
    let reloginTried: boolean = false;
    for (let attempt = 0; attempt < FETCH_RETRY_LIMIT; attempt++) {
      const mode: ConnectionMode = RouteScope.mode();
      const credential: IclassCredential = await LocalSigninService.ensureLogin();
      const url = ICLASS_COURSE_URL +
        '?id=' + enc(credential.userId) +
        '&dateStr=' + LocalSigninService.todayCompact();

      const headers: Record<string, string> = LocalSigninService.sessionHeaders(credential);
      const response = await UpstreamClient.get(url, true, headers);

      // 请求过程中若网络事件切了路线，这份响应属于旧路线：丢弃并重取。
      if (RouteScope.mode() !== mode) {
        Logger.warn('课堂列表请求期间路线已变化，按新路线重取');
        continue;
      }

      if (LocalSigninService.needsRelogin(response) && !reloginTried) {
        Logger.warn('课堂签到会话已失效，撤销本路线凭据后重换一次');
        LocalSigninService.invalidate(mode);
        reloginTried = true;
        continue;
      }
      if (LocalSigninService.needsRelogin(response)) {
        throw new ApiError(502, 'signin_error',
          '签到课堂加载失败：课堂系统会话仍未建立，请重新登录后重试');
      }

      const envelope =
        LocalSigninService.parse<IclassCourseRaw[]>(response, '获取签到课堂失败');
      const list = envelope.result;
      if (list === undefined || list === null) {
        return [];
      }
      const classes = LocalSigninService.toClasses(list);
      Logger.info('今日签到课堂（' + LocalSigninService.todayCompact() + '）：' +
        classes.length + ' 堂');
      return classes;
    }
    throw new ApiError(502, 'signin_error',
      '签到课堂加载失败：网络或路线反复变化，请稍后重试');
  }

  /**
   * 对指定课程提交一次签到。**不可撤销**，只应由用户点击触发。
   *
   * 2.1.0 写入边界：先在线复核唯一目标且 `signStatus=0`；请求一旦交给传输层，
   * 任何失败都只返回「结果未知」并交给页面回读，**永不重发**。
   */
  static async signIn(courseId: string): Promise<SigninActionResult> {
    if (courseId.length === 0) {
      throw new ApiError(400, 'invalid_request', '缺少课程安排标识');
    }
    const confirmedMode: ConnectionMode = RouteScope.mode();

    // 写前复核：页面传入的列表可能已过期，已签的课程绝不再发写请求。
    const classes: SigninClass[] = await LocalSigninService.fetchTodayClasses();
    if (RouteScope.mode() !== confirmedMode) {
      throw new ApiError(409, 'write_route_changed',
        '签到确认期间网络路线已变化，请重新确认后再签到');
    }

    let matched: number = 0;
    let alreadySigned: boolean = false;
    for (let i = 0; i < classes.length; i++) {
      if (classes[i].courseId !== courseId) {
        continue;
      }
      matched++;
      if (classes[i].signStatus === 1) {
        alreadySigned = true;
      }
    }
    if (matched === 0) {
      throw new ApiError(409, 'invalid_request', '今日课程中已找不到该课堂，请刷新后重试');
    }
    if (matched > 1) {
      throw new ApiError(502, 'signin_error', '今日课程存在重复的课堂标识，已停止签到');
    }
    if (alreadySigned) {
      return { success: true, message: '您今天已经签到过了' };
    }

    const credential: IclassCredential = await LocalSigninService.ensureLogin();
    const body = LocalSigninService.autoSignForm(courseId, credential.userId);
    const headers: Record<string, string> = LocalSigninService.sessionHeaders(credential);
    /**
     * 🔴 对齐 2.1.0 `submit_signin` 的请求头：Content-Type 必须是**不带 charset**
     * 的精确值 `application/x-www-form-urlencoded`。
     *
     * `UpstreamClient.postForm` 默认写死 `...; charset=UTF-8`，其它 JSON API 无所谓，
     * 但 iclass 8181 是老 Struts 表单接口：真机 2026-11-30 18:53-18:55 的日志显示
     * 带 charset 的提交全部 302 到 `/jsp/error.jsp`（页面「原因是 null」= 参数解析成
     * null 后的 NPE）；同一时刻 8347 的读请求用同样的会话头一直 200，证明会话有效，
     * 差异就在这个头。extraHeaders 在 sendOnce 里会覆盖 options.contentType，故在此改写。
     */
    headers['content-type'] = 'application/x-www-form-urlencoded';

    // 写请求不跟随重定向，也不由 UpstreamClient 自动换路重试。
    let response: UpstreamResponse;
    try {
      response = await UpstreamClient.postForm(
        ICLASS_AUTO_SIGN_URL, body, false, headers);
    } catch (error) {
      // 请求可能已经发出：不能因为传输异常就重来一遍。
      Logger.warn('签到请求传输异常，按结果未知处理：' + (error as Error).message);
      return { success: false, message: UNKNOWN_OUTCOME_MESSAGE };
    }
    if (LocalSigninService.transportDead(response)) {
      // 保留落点 / 正文摘要，便于下次真机复现时区分「会话失效」与「表单被拒」。
      Logger.warn('签到写响应无法确认：HTTP ' + response.status +
        ' → ' + response.location +
        ' courseSchedId=' + courseId +
        ' body=' + response.body.substring(0, 120));
      return { success: false, message: UNKNOWN_OUTCOME_MESSAGE };
    }

    let envelope: IclassEnvelope<IclassSignResult>;
    try {
      envelope = LocalSigninService.parse<IclassSignResult>(response, '签到失败');
    } catch (error) {
      Logger.warn('签到写响应无法解析，按结果未知处理：' + (error as Error).message);
      return { success: false, message: UNKNOWN_OUTCOME_MESSAGE };
    }
    const result = envelope.result;
    const signStatus = result === undefined ? '' : textOf(result.stuSignStatus);
    const statusOk = LocalSigninService.isStatusOk(envelope.STATUS);
    const success = statusOk && signStatus === '1';

    const raw = textOf(envelope.ERRMSG);
    const errCode = textOf(envelope.ERRCODE);
    if (!success) {
      Logger.warn('签到未成功：courseSchedId=' + courseId +
        ' STATUS=' + textOf(envelope.STATUS) +
        ' ERRCODE=' + (errCode.length > 0 ? errCode : '-') +
        ' ERRMSG=' + (raw.length > 0 ? raw : '-') +
        ' stuSignStatus=' + (signStatus.length > 0 ? signStatus : '-'));
    }
    return {
      success: success,
      message: LocalSigninService.friendlyMessage(success, raw, errCode, statusOk, signStatus)
    };
  }

  /**
   * 生成课堂签到二维码的**内容字符串**（不提交任何请求）。
   * 时间戳必须来自上游；本机时间拼出来的码对方扫不开。
   */
  static async buildScanQrContent(courseId: string, offsetMs: number): Promise<string> {
    if (courseId.length === 0) {
      throw new ApiError(400, 'invalid_request', '缺少课程安排标识');
    }
    if (offsetMs < 0 || offsetMs > QR_OFFSET_LIMIT_MS) {
      throw new ApiError(400, 'invalid_request', '二维码时间偏移超出允许范围');
    }
    let timestamp = await LocalSigninService.fetchTimestamp();
    if (timestamp.length === 0) {
      // 时间戳只需要主 CAS 会话，不需要 iclass 业务会话。
      const mode: ConnectionMode = RouteScope.mode();
      Logger.warn('取服务器时间失败，强制恢复当前路线会话后重试一次');
      await SessionGuard.ensure(mode, true);
      timestamp = await LocalSigninService.fetchTimestamp();
    }
    if (timestamp.length === 0) {
      throw new ApiError(502, 'signin_error', '获取服务器时间失败，请稍后重试');
    }
    const base: number = Number.parseInt(timestamp, 10);
    if (Number.isNaN(base) || base <= 0) {
      throw new ApiError(502, 'signin_error', '服务器返回的时间戳格式异常');
    }
    return ICLASS_QR_SCAN_URL + '?courseSchedId=' + enc(courseId) +
      '&timestamp=' + (base + offsetMs).toString();
  }

  /* ---------------------------- 会话准备 ---------------------------- */

  /** 按路线取得 iclass 凭据；并发调用共享同一次换取。 */
  private static async ensureLogin(): Promise<IclassCredential> {
    const mode: ConnectionMode = RouteScope.mode();
    const cached = LocalSigninService.credentials.get(mode);
    if (cached !== undefined) {
      return cached;
    }
    const running = LocalSigninService.loginInflight.get(mode);
    if (running !== undefined) {
      return await running;
    }
    const task: Promise<IclassCredential> = LocalSigninService.loginForRoute(mode);
    LocalSigninService.loginInflight.set(mode, task);
    try {
      return await task;
    } finally {
      if (LocalSigninService.loginInflight.get(mode) === task) {
        LocalSigninService.loginInflight.delete(mode);
      }
    }
  }

  /**
   * 换取一条路线的 iclass 会话。
   *
   * 取不到 loginName 不是「今天没课」，而是主 CAS 会话不可用的强信号：
   * 先用已授权凭据恢复这条路线（force 跳过冷却），再复核一次；恢复失败才报错。
   */
  private static async loginForRoute(mode: ConnectionMode): Promise<IclassCredential> {
    for (let attempt = 0; attempt < 2; attempt++) {
      const generation: number = LocalSigninService.generations.get(mode) ?? 0;
      try {
        return await LocalSigninService.loginOnce(mode, generation);
      } catch (error) {
        const authRequired: boolean = error instanceof ApiError &&
          (error as ApiError).code === 'signin_auth_required';
        if (!authRequired || attempt > 0) {
          throw error as Error;
        }
        Logger.warn('门户未带回 loginName，恢复当前路线会话后复核一次');
        const recovered: boolean = await SessionGuard.ensure(mode, true);
        if (!recovered) {
          throw error as Error;
        }
      }
    }
    throw new ApiError(401, 'upstream_session_expired',
      '课堂签到会话未建立，请重新登录后重试');
  }

  /**
   * 单次换取：整条 CAS → loginName → iclass 流程锁在指定路线内，
   * 期间不会被自动换路或全局兜底拉到另一条路上。
   */
  private static async loginOnce(mode: ConnectionMode, generation: number): Promise<IclassCredential> {
    RouteScope.enter(mode);
    try {
      let loginName = await LocalSigninService.walkForLoginName(ICLASS_PORTAL_URL);
      if (loginName.length === 0) {
        Logger.warn('门户跳转链未带回 loginName，显式走一次统一认证换取');
        loginName = await LocalSigninService.walkForLoginName(
          CAS_LOGIN_URL + '?service=' + enc(ICLASS_PORTAL_URL));
      }
      if (loginName.length === 0) {
        throw new ApiError(401, 'signin_auth_required',
          '课堂签到会话未建立：未能取到课堂系统登录名，请先恢复登录状态');
      }
      const credential: IclassCredential = await LocalSigninService.performLogin(loginName);
      // 首次换取时 Map 里还没有这一路线的代次，必须和捕获处一样把 undefined 当 0；
      // 直接拿 undefined 与 0 比较会让首次登录必定误判成代次变化。
      const currentGeneration: number = LocalSigninService.generations.get(mode) ?? 0;
      if (currentGeneration !== generation) {
        // 登出/换账号发生在换取期间：旧凭据一律作废，绝不回填。
        Logger.warn('课堂签到代次已变化，丢弃本次凭据（' + generation + ' → ' +
          currentGeneration + '）');
        throw new ApiError(409, 'signin_generation_changed',
          '课堂签到会话在换取期间已失效，请重试');
      }
      LocalSigninService.credentials.set(mode, credential);
      Logger.info('课堂签到会话就绪（' + mode + '，userId=' + credential.userId + '）');
      return credential;
    } finally {
      RouteScope.exit();
    }
  }

  /** 撤销某条路线的会话，并使在途换取失效。 */
  private static invalidate(mode: ConnectionMode): void {
    LocalSigninService.credentials.delete(mode);
    LocalSigninService.bumpGeneration(mode);
  }

  private static bumpGeneration(mode: ConnectionMode): void {
    const current: number = LocalSigninService.generations.get(mode) ?? 0;
    LocalSigninService.generations.set(mode, current + 1);
  }

  /** 用 loginName 换 iclass 会话（原 `SigninClient.login`，`password` 传空串）。 */
  private static async performLogin(loginName: string): Promise<IclassCredential> {
    const url = ICLASS_LOGIN_URL +
      '?password=&phone=' + enc(loginName) +
      '&userLevel=1&verificationType=2&verificationUrl=';
    const response = await UpstreamClient.get(url, true);
    const envelope =
      LocalSigninService.parse<IclassLoginResult>(response, '课堂系统登录失败');

    if (!LocalSigninService.isStatusOk(envelope.STATUS)) {
      const message = textOf(envelope.ERRMSG);
      throw new ApiError(401, 'upstream_session_expired',
        '课堂系统登录失败：' + (message.length > 0 ? message : '上游未返回会话'));
    }
    const result = envelope.result;
    const userId = result === undefined ? '' : textOf(result.id);
    const sessionId = result === undefined ? '' : textOf(result.sessionId);
    if (userId.length === 0 || sessionId.length === 0) {
      throw new ApiError(502, 'signin_error', '课堂系统登录失败：上游未返回会话标识');
    }
    return new IclassCredential(userId, sessionId);
  }

  /**
   * 逐跳跟随跳转链，从每一跳的「实际请求地址」与「Location 头」里找 loginName。
   * loginName 可能落在中间某一跳，不能只看最后一跳。
   */
  private static async walkForLoginName(startUrl: string): Promise<string> {
    let current = startUrl;
    for (let hop = 0; hop < SIGNIN_LOGIN_REDIRECT_LIMIT; hop++) {
      const fromCurrent = LocalSigninService.extractLoginName(current);
      if (fromCurrent.length > 0) {
        return fromCurrent;
      }
      const response = await UpstreamClient.get(current, false);
      const fromUrl = LocalSigninService.extractLoginName(response.url);
      if (fromUrl.length > 0) {
        return fromUrl;
      }
      if (response.location.length > 0) {
        const fromLocation = LocalSigninService.extractLoginName(response.location);
        if (fromLocation.length > 0) {
          return fromLocation;
        }
      }
      if (!response.isRedirect()) {
        return '';
      }
      current = resolveLocation(response.url, response.location);
    }
    return '';
  }

  /** 从 URL 查询串取 `loginName`（大小写不敏感，先截掉哈希）。 */
  private static extractLoginName(url: string): string {
    const queryIndex = url.indexOf('?');
    if (queryIndex < 0) {
      return '';
    }
    let query = url.substring(queryIndex + 1);
    const hashIndex = query.indexOf('#');
    if (hashIndex >= 0) {
      query = query.substring(0, hashIndex);
    }
    const parts = query.split('&');
    for (let i = 0; i < parts.length; i++) {
      const part = parts[i];
      const eq = part.indexOf('=');
      const key = eq >= 0 ? part.substring(0, eq) : part;
      if (key.toLowerCase() !== 'loginname') {
        continue;
      }
      const value = eq >= 0 ? part.substring(eq + 1) : '';
      if (value.length === 0) {
        continue;
      }
      return percentDecode(value);
    }
    return '';
  }

  /**
   * 取服务器时间戳（毫秒 epoch）。拿不到时返回空串而非抛错，
   * 让调用方决定「恢复主会话再试一次」还是「明确失败」。
   */
  private static async fetchTimestamp(): Promise<string> {
    const url = LocalSigninService.checkinUrl('app/common/get_timestamp.action');
    const response = await UpstreamClient.get(url, true);
    if (!response.isOk()) {
      return '';
    }
    const trimmed = response.body.trimStart();
    if (!trimmed.startsWith('{')) {
      return '';
    }
    try {
      const parsed = JSON.parse(trimmed) as IclassTimestamp;
      const value = parsed.timestamp;
      if (value === undefined || value === null) {
        return '';
      }
      return textOf(value);
    } catch (error) {
      return '';
    }
  }

  /* ------------------------------ 内部 ------------------------------ */

  /** `stu_auto_sign` 的表单体，恰好六个字段；时间戳不参与。 */
  private static autoSignForm(courseId: string, userId: string): string {
    return 'id=' + enc(userId) +
      '&courseSchedId=' + enc(courseId) +
      '&routerInfo=' + enc('02:00:00:00:00:00') +
      '&longitude=0' +
      '&latitude=0' +
      '&machineInfo=Android';
  }

  /** iclass 读接口基址；提交不走这里。 */
  private static checkinUrl(path: string): string {
    return ICLASS_API_BASE + path;
  }

  /** iclass 用请求头 `sessionId` 认人。 */
  private static sessionHeaders(credential: IclassCredential): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['sessionid'] = credential.sessionId;
    return headers;
  }

  /**
   * HTTP / HTML 层的会话失效或响应不可信：3xx、非 2xx、或停在门户登录页。
   * 写请求遇到这些情况一律归为「结果未知」，不据此重发。
   */
  private static transportDead(response: UpstreamResponse): boolean {
    if (response.isRedirect() || !response.isOk()) {
      return true;
    }
    return !response.body.trimStart().startsWith('{');
  }

  /**
   * 课程列表的会话判定：`STATUS=2` 是「今天没有课」的合法空结果，不能当失效。
   */
  private static needsRelogin(response: UpstreamResponse): boolean {
    if (LocalSigninService.transportDead(response)) {
      return true;
    }
    try {
      const probe = JSON.parse(response.body.trimStart()) as IclassStatusProbe;
      const status = probe.STATUS;
      if (status === undefined) {
        return false;
      }
      if (LocalSigninService.isEmptyStatus(status)) {
        return false;
      }
      return !LocalSigninService.isStatusOk(status);
    } catch (error) {
      return true;
    }
  }

  /** `STATUS` 是否表示成功。 */
  private static isStatusOk(status: string | number | undefined): boolean {
    const value = textOf(status);
    return value === '0' || value === '200' || value === 'success';
  }

  /** `STATUS` 是否表示「今天没有课」。 */
  private static isEmptyStatus(status: string | number | undefined): boolean {
    return textOf(status) === '2';
  }

  /** 剥出上游未本地化的 i18n 占位（形如 `!appMsg.qxktSign!`）。 */
  private static i18nKey(raw: string): string {
    if (raw.length < 3 || !raw.startsWith('!') || !raw.endsWith('!')) {
      return '';
    }
    return raw.substring(1, raw.length - 1);
  }

  /** 解析 iclass 信封；HTTP 层或 JSON 层出问题时抛出可读错误。 */
  private static parse<T>(response: UpstreamResponse, what: string): IclassEnvelope<T> {
    if (response.isRedirect()) {
      throw new ApiError(401, 'upstream_session_expired',
        what + '：课堂系统会话已失效，请重新登录');
    }
    if (!response.isOk()) {
      if (response.body.indexOf('<html') >= 0 || response.body.indexOf('<!DOCTYPE') >= 0) {
        throw ApiError.fromHtmlResponse(response.status, response.body,
          AppConfig.hostOf(response.url));
      }
      throw new ApiError(response.status, 'upstream_down',
        what + '：上游返回 HTTP ' + response.status);
    }
    const trimmed = response.body.trimStart();
    if (!trimmed.startsWith('{')) {
      throw new ApiError(502, 'upstream_down', what + '：上游返回的是网页而不是数据');
    }
    try {
      return JSON.parse(trimmed) as IclassEnvelope<T>;
    } catch (error) {
      throw new ApiError(502, 'upstream_down', what + '：上游返回的数据无法解析');
    }
  }

  /** 上游数组 → UI 契约。没有课程 id 的记录直接丢掉。 */
  private static toClasses(list: IclassCourseRaw[]): SigninClass[] {
    const out: SigninClass[] = [];
    for (let i = 0; i < list.length; i++) {
      const item = list[i];
      if (item === undefined || item === null) {
        continue;
      }
      const courseId = textOf(item.id);
      const courseName = textOf(item.courseName);
      if (courseId.length === 0 || courseName.length === 0) {
        continue;
      }
      const status = parseInt(textOf(item.signStatus), 10);
      out.push({
        courseId: courseId,
        courseName: courseName,
        classBeginTime: textOf(item.classBeginTime),
        classEndTime: textOf(item.classEndTime),
        signStatus: isNaN(status) ? 0 : status
      });
    }
    return out;
  }

  /** 上游要的日期格式是 `yyyyMMdd`。 */
  private static todayCompact(): string {
    return DateUtil.today().split('-').join('');
  }

  /** 把上游原始报错翻成人话；未命中的原始文案原样带出，不再吞成通用失败。 */
  private static friendlyMessage(
    success: boolean,
    rawMessage: string,
    errCode: string,
    statusOk: boolean,
    signStatus: string
  ): string {
    if (success) {
      return rawMessage.length > 0 && LocalSigninService.i18nKey(rawMessage).length === 0
        ? rawMessage : '签到成功';
    }
    if (statusOk && signStatus.length === 0) {
      return UNKNOWN_OUTCOME_MESSAGE;
    }
    if (errCode === '121' || rawMessage.indexOf('签到时间有误') >= 0) {
      return '当前不在直接签到时段（课前 5 分钟至上课后 30 分钟）；实际签到结果以页面刷新后的状态为准';
    }
    if (errCode === '101') {
      return '课堂系统拒绝了本次签到：教师可能还没开启签到窗口，或本课需要扫码签到';
    }
    if (rawMessage.indexOf('已签到') >= 0) {
      return '您今天已经签到过了';
    }
    if (rawMessage.indexOf('未开始') >= 0) {
      return '当前还未到签到时间';
    }
    if (rawMessage.indexOf('不是上课时间') >= 0) {
      return '当前不是上课时间，无法签到';
    }
    if (rawMessage.indexOf('已结束') >= 0) {
      return '本次签到已结束';
    }
    if (rawMessage.indexOf('范围') >= 0) {
      return '当前不在可签到范围内';
    }
    if (rawMessage.indexOf('用户不存在') >= 0) {
      return '签到账号不存在，请联系管理员';
    }
    if (rawMessage.indexOf('课程') >= 0 && rawMessage.indexOf('不存在') >= 0) {
      return '未找到对应课程，请刷新后重试';
    }
    if (rawMessage.indexOf('登录') >= 0) {
      return '课堂系统登录状态已失效，请返回设置页重新登录后重试';
    }
    const key = LocalSigninService.i18nKey(rawMessage);
    if (key.length > 0) {
      if (key.indexOf('qxktSign') >= 0) {
        return '课堂系统没有该课程的签到任务（教师可能未开启签到，或本课不支持一键签到）';
      }
      return '签到未成功（课堂系统错误码 ' + key + '）';
    }
    if (rawMessage.length > 0) {
      return '签到未成功：' + rawMessage;
    }
    return '签到失败，请稍后重试';
  }
}

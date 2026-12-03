# 会话恢复机制对齐上游 2.1.0

> 2026-12-03。对照上游 `UBAA-2.1.0`（Rust Core + Flutter 宿主）的全部「恢复登录」机制，
> 逐条核对鸿蒙版现状。上游源码：`C:\Users\Lipeipeipeipei\Downloads\UBAA-2.1.0`。
> 官方依据：HarmonyOS《应用网络重连》《网络连接管理》《js-apis-net-connection》。

## 1. 上游机制清单与鸿蒙对照

| # | 上游机制（源码位置） | 鸿蒙现状 | 本次 |
|---|---|---|---|
| 1 | 双路线独立会话槽 `RouteSessions{direct,webvpn}`（`session/types.rs`） | `TokenStore` 按 modeScopedKey 分槽 | 已有 |
| 2 | 会话文件 CAS + 单次提交、冲突即终态（`session/coordinator.rs`） | Preferences 覆盖写，无 CAS | 未移植（单进程无多写者） |
| 3 | Cookie 替换键 `(name,domain,path)`、未声明 Path 存 `/`（`session/cookies.rs`） | `UpstreamClient.upsertCookie` 按 `domain\|path\|name` 覆盖、Path 存 `/` | 已有 |
| 4 | 认证代次 + 撤销标记，旧代次不能撤销新登录（`runtime.rs`） | `verifySeq` 自检代次；路由 `changeGeneration` | 部分（无跨进程代次） |
| 5 | 401/跳登录页/execution/“统一身份认证”→ `AuthenticationRequired`（`features/http.rs`） | `ApiError.fromHtmlResponse` 401/403→invalid_token；`LocalAuthService.validate` | 已有 |
| 6 | 票据一次性、必须验票；302/落地页不算身份（`auth/sso_identity.rs`） | `validate()` 要求 302+ticket，双 isSso 判失效 | 已有 |
| 7 | WebVPN 网关独立激活，网关 Cookie 不回流 Direct（`auth/gateway.rs`） | `LocalAuthService.activateGateway()` | 已有 |
| 8 | **静默补登**需 `canRestore` 许可+autoLogin+账号一致+未屏蔽（`session_recovery.dart`） | `SessionGuard.canAutoLogin()` + `signed_out_flag` | 已有 |
| 9 | 验证码静默预算 3 次、挑战 2min 一次性（`auth/automatic.rs`） | `loginWithAutoCaptcha()` 3 次；识别失败即停 | 已有 |
| 10 | WebVPN 登录失败重取登录页+新 execution，重试一次（`auth/mod.rs`） | `LocalAuthService` 整链重试一次 | 已有 |
| 11 | **网关探测** `gw.buaa.edu.cn:80`，仅 `10.0.0.0/8`，500ms+3s 缓存（`connection.rs`） | `CampusProbe` 完全对齐 | 已有 |
| 12 | 换网 **revision/reads/deadline** 控制柄，旧任务不结束新任务（`connection/control.rs`） | `changeGeneration` + `reconcileTask` 单飞 | 已有 |
| 13 | 换网 30s 预算内完成 re-probe+recover（`recovery/network.dart`） | 1.5s 去抖 + 串行对账（无显式预算） | 部分 |
| 14 | 主路失败切备路，认证/权限/5xx 不回退（`routing.rs`） | `adaptToNetwork()` + `UpstreamClient.send` 回退 | 已有 |
| 15 | **哪条有会话用哪条**（`routing.rs::route_is_ready`） | `RouteEngine.ensureSessionRoute()` | 已有 |
| 16 | 域名级 24h WebVPN 偏好（`routing/domains.rs`） | 未实现 | 未移植（`docs/tech/auto-route-switch.md` 已记让步） |
| 17 | 校内 Auto 只准备 Direct；校外可并行两条（`quiet.rs`） | `loginRoutes()` 同规则 | 已有 |
| 18 | **写入绝不自动重试**，发送后归 `OutcomeUnknown`（`runtime.rs`） | `UpstreamClient.send` 只回退读；写请求不重发 | 已有 |
| 19 | 恢复单飞+去重，迟到失败不重提密码（`session_recovery.dart`） | `SessionGuard.inflight` + `verifySeq` | 已有 |
| 20 | 失败冷却：验证码/解析异常只屏蔽本次；凭据错误才撤 canRestore | `SessionGuard.FAILURE_COOLDOWN_MS` + 验证码即停 | 已有 |
| 21 | 有界退避 30s/60s/5min（`models.dart`） | 5s 单档冷却 | 部分 |
| 22 | 超时/5xx 不清会话，只有明确认证失效才清（`routing.rs`） | `SessionGuard.run` TRANSIENT 保留槽 | 已有 |
| 23 | 回前台 `resumeSession()` 重新触发换网恢复（`lifecycle/actions.dart`） | `onForeground`→`notePlatformNetworkEvent()` | 已有 |
| 24 | 后台网络变化监听用默认网络句柄身份，不用 Wi-Fi 名（`network_monitor.dart`） | **本次补齐**：`notePlatformNetworkEvent` 采样 netId+bearer | ✅ 本次 |
| 25 | 诊断分阶段输出，凭据/Cookie 不进日志（`error/auth_diagnostic.rs`） | `Logger` 输出路线/状态，不输出 Cookie | 已有 |

## 2. 本次修复的两个现象

### 现象 A：总显示「重新登录」界面

- **根因**：`Index.verifyInBackground` 遇 401 只补**当前单路**（`ApiService.ensureSession(undefined)`）。
  校内登录只建 DIRECT 槽，切蜂窝后 WebVPN 槽空；当前路补不回来就 `loggedIn=false`。
  而手动「退出→登录」走 `loginDual` 会灌满双槽，所以手动就好——差别就在双路恢复。
- **修复**：401 后按上游顺序恢复——先 `ensureSessionRoute()` 找回活路，
  再补当前路，补不回来补另一条路；两条都失败才弹登录页。
  显式策略只补会话不改用户选路。见 `pages/Index.ets`。

### 现象 B：校园网 ↔ 蜂窝互切无法自动恢复

- **根因（官方确认）**：《应用网络重连》明确「网络类型切换**同时触发** netLost 和
  netCapabilitiesChange」。旧实现把三个事件都丢进 1.5s 去抖，只看 `isOnline()` 布尔；
  Wi-Fi↔蜂窝全程 `netId` 非 0，`lastOnline` 恒 true → `justBack=false`，
  强制补登和 `networkBackTick` 广播都不执行 → 错误页不重试、会话不恢复。
- **修复**：
  1. `EntryAbility` 三个网络事件 + `onForeground` 改走 `notePlatformNetworkEvent()`；
  2. 该方法在**事件到达瞬间**同步采样 `getDefaultNetSync().netId` 与
     `getNetCapabilitiesSync().bearerTypes`，任一变化即置 sticky `changePending=true`，
     并更新 `lastNetId`/`lastBearer`/`lastOnline`；
  3. `onNetworkChanged` 用 `changePending` 判定恢复（覆盖无→有、有→无再恢复、
     承载类型切换三种），先 `ensureSessionRoute()` 再 `SessionGuard.ensure(force)`，
     恢复完成后才广播 `networkBackTick`；
  4. 去掉「显式策略直接 return」和「当前路没会话就不补目标路」两处死结。
  见 `network/RouteEngine.ets`、`entryability/EntryAbility.ets`。

## 3. 官方 API 契约（本次核实）

- `connection.getDefaultNetSync(): NetHandle`；`netId === 0` 表示无网。
- `connection.getNetCapabilitiesSync(handle): NetCapabilities`；`bearerTypes: NetBearType[]`，
  `BEARER_WIFI` / `BEARER_CELLULAR` 区分承载类型（需 `ohos.permission.GET_NETWORK_INFO`）。
- `NetConnection` 事件：`netAvailable` / `netUnavailable` / `netCapabilitiesChange` /
  `netConnectionPropertiesChange` / `netLost`（无 `netConnectionChange`，本项目先前记忆误记）。
- 有网→无网触发 `netLost`；无网→有网触发 `netCapabilitiesChange`；
  **网络类型切换触发 netLost + netCapabilitiesChange**。
- `AsyncCallback` 成功时 `err === undefined`，回调内不得读 `err.code`（会未捕获异常杀进程）。

## 4. 未移植 / 已知让步

- 会话文件 CAS（多进程/多写者冲突）：单进程 Preferences 场景无需。
- 域名级 24h WebVPN 偏好：见 `auto-route-switch.md` 让步说明。
- 有界退避 30s/60s/5min：当前 5s 单档冷却 + 验证码即停，尚未分档。
- 换网 30s 显式预算：当前 1.5s 去抖 + 串行单飞，无硬超时预算。

## 5. 真机验证清单（用户确认，AI 不自动点按）

1. 设置→路线策略=自动；校园网 Wi-Fi 登录成功 → 切蜂窝 → 不退出，直接刷新任一失败页面，
   应自动恢复（日志：`网络身份变化：netId … → …`、`网络已变化…会话已就绪`）。
2. 蜂窝登录 → 切回校园网 Wi-Fi，同上。
3. 设置→路线策略=固定 WebVPN；换网后刷新，应静默恢复而非弹登录页。
4. 断网→联网：`ErrorView` 应在会话恢复后自动重试成功。
5. 主动退出登录后换网：不得静默把用户登回来（`signed_out_flag` 仍生效）。

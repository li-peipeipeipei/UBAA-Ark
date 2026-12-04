# 缓存全景清单与过期清理方案

> 2026-12-04 建立。回答两个问题：后加的页面/元素是否都接入了缓存；缓存如何不堆积。

## 一、缓存体系清单

| 层 | 文件 | 介质 | TTL | 上限 | 账号隔离 |
|---|---|---|---|---|---|
| `MemoCache` | `common/MemoCache.ets` | 进程内存 | 调用方给定（20s~60s） | 32 条，超则清过期+丢最旧 | 否（换账号整体 reset） |
| `PageCache` | `common/PageCache.ets` | 磁盘（委托 OfflineCache） | 3h / 12h / 24h 三档 | 同 OfflineCache | 是（schoolId） |
| `OfflineCache` | `common/OfflineCache.ets` | Preferences `ubaa_offline_cache` | 页面的 TTL 只判不删 | **新增** 动态 key 60 条 + 30 天保留期 | 是 |
| `ScheduleCache` | `network/ScheduleCache.ets` | Preferences `ubaa_schedule_cache` | 无 | 按学期+周分 key | 是（clear 全清） |
| `CardCache` | `common/CardCache.ets` | Preferences `ubaa_card_cache`（跨进程） | 无 | 固定 8 个 key | 否 |
| `RecentFeatures` | `common/RecentFeatures.ets` | Preferences `ubaa_recent_features` | 3 天窗口仅用于排序 | 12 条 | 是 |
| `TokenStore` / `IconStore` / `ThemeStore` | — | Preferences | 无 | — | 用户配置，非缓存 |

## 二、页面接入情况

- **26 个 OfflineKey 全部读写配对**，不存在「只写不读」或「只读不写」。
- 所有数据页都遵守「先读缓存 → 联网刷新 → 成功后写回」：财务、成绩、考试、教室、主页、我的、SPOC、博雅（4 页）、iHome（2 页）、图书馆（2 页）、签到、阳光打卡、评教（3 页）、网络、云打印（4 分区）、用户信息。
- 主页 `HomeCache` 覆盖：考试倒计时、今日课程、明日课程、待办；「最近使用」走 `RecentFeatures`。
- **刻意不缓存的例外（非遗漏）**：
  - 主页签到槽位 `HomePage.loadSigninState()`：签到窗口、按钮态是**实时态**，缓存会显示过期的可签到状态，反而误导；每次进首页/回前台都重拉，请求成本低。
  - `LoginPage` / `Index` / 容器页 / 静态设置页 / Web 承载页：无业务数据列表。
  - 写操作（签到提交、评教提交、选课）：不适用缓存。

## 三、堆积根因与清理方案

### 根因
固定 key 数量恒定（21 个），不会堆积。真正会「成年累月增长」的是**带 id 的详情页动态 key**（`off_bykc_detail_*`、`off_ihome_*`、`off_judge_detail_*`）——每打开一个新详情就多一条，登记表 `off_pref_registry` 无限膨胀，原先没有任何淘汰机制。

### 方案（标准缓存淘汰三件套）
在 `OfflineCache` 实现，只作用于动态 key，不碰固定 key（后者是「离线可用的历史记录」，无 TTL 是刻意设计）：

1. **TTL 保留期**（`STALE_AFTER_MS = 30 天`）：超过 30 天没再写过的条目直接删除。远长于所有页面 TTL（3h/12h/24h），不影响命中率与首帧秒开。
2. **容量上限**（`MAX_PREFIXED_KEYS = 60`）：仍超限的按写入时间从旧到新淘汰（LRU 近似）。
3. **惰性 + 启动清扫**：写入新 key 且超过上限时才算一次账；冷启动 `loadContent` 后延迟 1.5s 全量扫一次，不占首帧路径。

命中已有 key 时 `touch()` 刷新写入时间，实现 LRU 语义。

### 全量清理
`ApiService.clearAllCaches()` 统一清：**所有**磁盘缓存（OfflineCache/ScheduleCache/桌面卡片快照）+ 进程内会话态（各 Local*Service/MemoCache，含补登记的 `LocalIhomeService.reset()`）+ 最近使用 + 课表偏好。不动登录凭证/图标/主题/路线策略（用户配置，非缓存）。设置页「清除缓存（并退出登录）」两项都走这里。

## 四、后续注意
- 新增数据页时，在 `OfflineKey` 加 key 并加入 `ALL_FIXED`（固定）或写入时传 `prefixed=true`（带 id 详情），即可自动纳入账号隔离与本次清理。
- 新增 `Local*Service` 时，必须在其 `reset()` 登记到 `ApiService.resetLocalServices()`（历史硬规则）。

## 五、应用数据 65MB 真相与存储管理（2026-12-04）

用户在系统设置里看到「应用数据 65MB、清除缓存清不掉」。真机实测（PLR-AL50）：

```
du -sh /data/app/el2/100/base/com.ubaa.app           → 52M
  ├── haps/entry/files/captcha-model.mnn  54,110,744 字节（≈51.6MB）← 大头
  ├── haps/entry/preferences               324K
  ├── preferences/ubaa_card_cache          6.7K
  └── cache/（ArkWeb shader）              少量
```

**根因**：`captcha-model.mnn` 是验证码识别的 MNN 模型，首次识别时由 `CaptchaRecognizer.load()` 从 `rawfile/ocr.mnn` 复制到沙箱 **filesDir**（实际路径是模块目录 `haps/entry/files`，不是根 `files/`）。它不在 `cacheDir`，所以系统「清除缓存」清不到；旧的 `clearAllCaches()` 也没覆盖它，于是常年占用。

**注意**：HAP 本体里 `rawfile/ocr.mnn` 那份是随包只读资源，删沙箱副本不影响它——下次 `ensureReady()` 会自动重新复制并加载。

**方案**：
- `CaptchaRecognizer` 新增 `modelSize()`（只读 `statSync`，展示占用）与 `clearModel()`：`fileIo.unlinkSync` 删文件 + 复位 `ready/broken/task` + 调 native `mnnRelease()` 释放推理会话（否则删了文件内存里仍挂着 52MB 图，占用不下降）。
- `ApiService.clearAllCaches()` 纳入 `clearModel()` —— 两个「清除缓存」选项现在也能清掉这 51.6MB。
- 「其他设置」页加「存储空间」块：显示模型占用，「释放验证码模型」入口走统一确认弹窗，删后下次识别验证码自动重建，不影响功能。

**交付边界**：改完只构建 + `hdc install`，不点按释放（用户在用手机会串台），效果由用户确认。

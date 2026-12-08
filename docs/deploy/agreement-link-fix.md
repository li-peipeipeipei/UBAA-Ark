# 用户协议链接打不开 —— 驳回修复方案

> 驳回原因：测试步骤「用户协议一直处于加载中」，审核指南 3.1（功能异常）。
> 根因：**AGC 版本信息里的「用户协议 URL」填的是 GitHub Pages**，国内访问不稳定，
> 审核员点开超时。应用内「关于 → 用户协议」是本地全文（`PrivacyPage.ets`），不受影响，
> 不需要改代码、不需要重新构建 HAP。

## 一、为什么 GitCode / Gitee / OBS 都不行

| 方案 | 结论 | 依据 |
|---|---|---|
| GitCode Pages | ❌ 个人不可用 | 官方帮助文档原文：「Pages App 目前仅针对**认证组织**开放使用」 |
| Gitee Pages | ❌ 已下线 | 2024 年 5 月官方回复「Pages 服务已经下线，暂无具体恢复时间」 |
| 华为云 OBS 默认域名 | ❌ 不显示网页 | 官方帮助中心原文：「基于安全合规要求，华为云 OBS 禁止通过 OBS 的默认域名使用静态网站托管功能……不会显示对象内容，而是以附件形式下载」；绑自定义域名需备案 + 接入 |
| **AGC 云托管（网站托管）** | ❌ 新开发者无法开通 | 就是用户 11-17 贴过公告的服务。官方文档页 `agc-cloudhosting-developwebpage` 顶部公告：「关于云托管服务停止新开发者接入的公告……自 2026 年 10 月 28 日起，我们将不再支持新的开发者接入服务，当前已接入使用的开发者暂不受影响」。云函数/云数据库/云托管同一政策。今年首次上架的新开发者未接入过 → 控制台「立即开通」不会放通。**唯一例外**：10-28 前已开通且有在线站点（AGC → 云开发 → 云托管 显示「已开通」），则存量不受影响，可用该文档上传 ZIP 拿 `*.dra.agchosting.link` 链接 |
| GitHub Pages（现状） | ❌ 驳回根因 | 国内访问不稳定 |
| **华为协议服务** | ✅ 推荐 | 已是隐私政策的托管方，官方域名 `agreement-drcn.hispace.dbankcloud.cn`，国内直连 |

## 二、首选方案：把用户协议也放到协议服务（华为官方托管）

你的隐私政策已经走通这条路：

```
https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2085146074820909824
```

**操作（约 3 分钟，无需改代码）：**

1. AGC → 你的应用 → 左侧「服务 → 协议服务」。
2. 在协议列表里找到现有的「用户协议」条目，点**编辑**。
3. 关键判断：
   - 如果编辑页里有**标准模板 / 在线编辑正文**入口 → 把 `docs/deploy/authorization-materials/用户协议-UBAA.md` 的七章正文贴进去，保存。系统会给出一条 `agreement-drcn.hispace.dbankcloud.cn/index.html?...&agreementId=<新数字>` 的链接。
   - 如果只有「协议链接」外部 URL 字段 → 见第三节备选方案。
4. 复制这条 `agreement-drcn` 链接，回到「版本信息」页，替换原来的
   `https://li-peipeipeipei.github.io/UBAA-HarmonyOS/`。
5. 保存 → 重新提交审核。

**注意：**
- 用户协议的 `agreementId` 与隐私政策那份**不同**，是两个独立协议，别填反。
- 隐私政策那份链接保持不变（它本来就是华为托管的，审核没提它的问题）。
- 协议服务里已与在架版本关联的协议不支持删除，只能编辑。

## 三、备选方案：国内静态托管（协议服务确实只能填外部 URL 时）

若第二步确认用户协议只接受外部 URL，改用国内可直连的静态托管。
页面文件已备好：`site/index.html`（无需改动，内容齐全、无占位符）。

### 推荐：腾讯云 EdgeOne Pages

- 免费套餐，自动 HTTPS，国内节点直连，**默认域名可公开访问、无需 ICP 备案**。
- **最快路径：直接上传 ZIP**——部署包已备好：`docs/deploy/ubaa-user-agreement-edgeone.zip`（根目录 index.html，内容齐全）。
  控制台 `console.cloud.tencent.com/edgeone/pages` → 创建项目 → 直接上传 → 拖 ZIP → 填英文名 → 部署，约 1 分钟拿到 `https://ubaa-agreement.edgeone.app/` 链接。
- 完整逐步操作、验证与更新方法见 **`docs/deploy/edgeone-pages-deploy.md`**。
- 拿到链接后填进 AGC「用户协议 URL」，替换 GitHub 地址。

### 其他可用（各有门槛）

- 腾讯云 CloudBase 静态网站托管：有免费额度，超出按量计费。
- Cloudflare Pages：默认 `*.pages.dev` 国内访问一般，需绑备案域名加速，不推荐。

## 四、提交前自检

- [ ] 用**手机流量 + WiFi 各打开一次**新链接，确认秒开、全文显示、无 `XXXX` 占位符。
- [ ] AGC 版本信息里「用户协议 URL」和「隐私政策 URL」是**两个不同**的 `agreement-drcn` 链接。
- [ ] 重新提交后，在应用详情预览页点一次「用户协议」确认能打开。

## 五、相关文件

- `docs/deploy/authorization-materials/用户协议-UBAA.md` — 七章正文原文
- `site/index.html` — 备选托管用的网页（华为参考模板样式）
- `docs/deploy/user-agreement-form-fill.md` — 旧的 GitHub Pages 操作稿（已被本方案取代，链接需更新）

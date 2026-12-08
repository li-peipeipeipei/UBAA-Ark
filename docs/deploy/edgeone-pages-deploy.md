# 用户协议页部署到 EdgeOne Pages（替代 GitHub 链接）

> 目的：拿到一个**国内可直连**的 HTTPS 链接，替换 AGC 版本信息里打不开的 GitHub 用户协议链接。
> 不用改代码、不用重新打包、不用买域名、不用备案。

## 已备好的文件

- 部署包：`docs/deploy/ubaa-user-agreement-edgeone.zip`（3551 字节）
  - 包内只有根目录 `index.html`，标题「**UBAA Ark 用户协议**」，七章齐全，无 `XXXX` 占位符
  - 应用名统一为 `UBAA Ark`；仅「基于开源项目 UBAA（MIT License）」一处保留上游项目名（MIT 署名要求）
- 页面源码：`site/index.html`

## 部署步骤（约 5 分钟）

1. **登录腾讯云**：打开 `https://cloud.tencent.com`，微信扫码登录，需完成实名认证（个人即可）。
2. **进入 EdgeOne Pages**：访问 `https://console.cloud.tencent.com/edgeone/pages`，首次进入点「立即开通」（免费）。
3. **新建项目**：点「创建项目」→ 选「**直接上传**」（不需要 Git 仓库）。
4. **上传**：把 `ubaa-user-agreement-edgeone.zip` 拖进上传框；项目名填英文，如 `ubaa-agreement`（会出现在网址里）。
5. **部署**：点「开始部署」，等 20–60 秒，状态变为「已部署 / 成功」。
6. **拿链接**：部署成功后显示默认域名，形如
   `https://ubaa-agreement.edgeone.app/`（也可能显示 `*.edgeone.site`，以控制台实际给出的为准）。
   —— 这个默认域名**大陆可直接访问、自动 HTTPS、不需要 ICP 备案**。

## 验证（务必做）

- 用**手机流量**打开一次链接，确认：秒开、显示「UBAA 用户协议」全七章、无 `XXXX` 占位符。
- 再用 WiFi 打开一次，确认同样正常。
- 页面是纯静态 HTML，无外链资源，大陆加载无障碍。

## 填回 AGC

1. AGC → 你的应用 → 版本信息 → 找到「**用户协议 URL**」。
2. 用上一步的 `https://xxx.edgeone.app/` 链接替换 `https://li-peipeipeipei.github.io/UBAA-HarmonyOS/`。
3. 确认「隐私政策 URL」仍是华为托管那条（`agreementId=2085146074820909824`），**不要动、不要填反**。
4. 保存 → 重新提交审核。

## 以后更新协议内容

改 `site/index.html` → 重新打 zip（根目录仍是 index.html）→ 在 EdgeOne Pages 同一项目里点「重新部署 / 上传新版本」→ 传新 zip。链接不变。

## 打包命令（更新时用）

```powershell
$stage = Join-Path $env:TEMP "ubaa-eo-pages"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage | Out-Null
Copy-Item "D:\0001\UBAA-HarmonyOS\site\index.html" (Join-Path $stage "index.html")
$zip = "D:\0001\UBAA-HarmonyOS\docs\deploy\ubaa-user-agreement-edgeone.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zip -CompressionLevel Optimal
```

# NIVA Windows 客户端构建材料

此项目记录基于 [Clash Verge Rev](https://github.com/clash-verge-rev/clash-verge-rev) 的第三方独立构建。原作者和贡献者保留原有版权，沿用 [GPLv3](LICENSE)。NIVA 对 WebDAV 客户端、外部面板、内核升级和命令权限所作的修改日期为 2026-12-22。开发构建产物不代表正式发布。

## 源码和补丁

首次基线为 [v2.6.0 的固定提交](https://github.com/clash-verge-rev/clash-verge-rev/tree/a5f58a7f5a95eb59cba5e6b7bbe3bb858185c8fd)。[已检查的构建输入](windows/reviewed-inputs.json) 记录源码压缩包、组件和补丁摘要。基线文件只作复核之用。构建时以该次工作流提交的 windows/job.json 为准。若无该文件则暂未授权构建。以清单中的 commit 替换下方提交可取得相应完整源码，保留上游全部版权和许可证。

```sh
git -c core.autocrlf=false clone https://github.com/clash-verge-rev/clash-verge-rev.git source
git -C source -c core.autocrlf=false checkout --detach a5f58a7f5a95eb59cba5e6b7bbe3bb858185c8fd
git -C source apply --check ../patches/webdav-tls.patch
git -C source apply ../patches/webdav-tls.patch
```

仅在清单包含 patch 且修改前摘要匹配时应用补丁。补丁从备份客户端中移除接受无效证书的设置。HTTPS WebDAV 服务必须提供可信且主机名匹配的证书。自签证书需要先正确建立信任。保存和连接均检查 WebDAV 地址。只允许 HTTPS，拒绝带凭据的 URL 和跨主机、跨端口或降级跳转。旧 HTTP 地址需手动更换。基于本版 Tauri 的来源检查，配置、订阅配置文件和备份命令限内置 main 窗口的 main 页面。每次上传前显示服务器来源并询问是否继续。打开或保存设置时不再自动连接。手动刷新和查看远程历史仍会访问已配置的服务器。WebDAV 的地址、用户名、密码只在本次运行内保留，重启后重新填写。旧版字段不再载入，重新保存配置时这三项会清空。请在切换前确认另有记录。其他设置继续保存。WebDAV 状态仅在内存中缓存，并清理旧版含凭据的状态项。远程备份在内存生成，服务器能读取配置和订阅，请只选择可信存储。外部面板打开前会询问，确认后也不会自动填入控制器密钥。旧链接中的密钥占位符会被清空。面板如需登录，请自行判断目标是否可信。首页仅在手动点击时查询出口 IP，查询服务可见出口地址及客户端版本。包名、订阅逻辑、服务和内核二进制保持原样。

手动升级 Mihomo 时，沿用用户已选的网络路径访问 GitHub 官方公开版本接口，查询指定版本的资产记录，不附带用户订阅和账户信息。下载的压缩包必须匹配版本、发行渠道、文件名、URL、大小及 SHA-256，验证通过才允许解包和运行。元数据不允许重定向。API 访问受限、摘要不可用或内容变化时会停止本次升级。GitHub 同时托管文件和摘要，不能证明上游构建可重现。

core-test.yml 在 Windows x64 上核对补丁和四个已登记的内核压缩包，用独立 Rust 校验程序检查真实数据并拒绝改动一个字节的副本，不运行内核或客户端。还会用合成窗口和授权状态检查 35 条敏感命令的 280 种组合，模拟每次上传的同意、取消及未答复行为，并用合成配置验证会话序列化规则。独立测试用的 Rust 锁文件沿用本版客户端的锁定依赖，其中 sha2 0.11.2 已被注册表撤回。

## 构建和验收

Windows x64 构建使用 Rust 1.100.1 MSVC、Visual Studio C++、Windows SDK、WebView2、Node 26.15.0 和 pnpm 12.29.0。按上游发布流程执行以下命令。

```powershell
pnpm install --frozen-lockfile
pnpm run prebuild x86_64-pc-windows-msvc
'{"bundle":{"createUpdaterArtifacts":false}}' | Set-Content -Encoding ascii ..\bundle.json
pnpm tauri build --target x86_64-pc-windows-msvc --bundles nsis --config ..\bundle.json -- --locked
```

独立构建不生成上游更新签名。构建脚本匹配清单内的 Mihomo、服务、插件和数据摘要。有些上游资源地址会滚动变化，内容不符即停止。Windows 安装和测试脚本专用于一次性 GitHub 托管虚拟机。测试使用本机合成数据，禁止使用用户配置。只有安装、架构、版本、签名状态、服务、核心、订阅和回环连接等全部核验通过才留存 CI 候选文件。有旧版时还核验覆盖升级。工作流没有群组发布功能。

## 独立 TLS 测试

在隔离的 Linux 环境中使用 Rust 1.100.1、OpenSSL 和 Git。进入 tls 目录后执行以下命令。

```sh
cargo fetch --locked --target x86_64-unknown-linux-gnu
cargo build --frozen
sh check.sh target/debug/webdav-tls-check
```

测试使用临时本机 CA，检查正常证书、未知签发方及错误主机名。还检查 HTTP、同源和跨源跳转、降级及循环跳转，并模拟命令调用参数。该项没有启动完整 Tauri 应用。Windows 应用仍须单独验收。


在无网络的一次性 Node.js 24 环境运行下列测试。参数指向已应用补丁的固定提交。测试提取实际界面事件处理函数并模拟用户选择，不访问真实面板，不使用真实密钥。

```sh
ui=source/src/components/setting/mods
node tls/panel-check.mjs "$ui/web-ui-viewer.tsx" source/src/services/webdav-status.ts "$ui/backup-config-viewer.tsx" "$ui/backup-webdav-dialog.tsx" source/src/components/home/ip-info-card.tsx
```

## Windows ARM64

本分支在 Windows 11 ARM64 上编译与测试。锁文件中的 Windows tsrs 只有 x64 版，前端工具通过 x64 Node.js 运行。上述构建步骤的目标改用 aarch64-pc-windows-msvc。核心与服务均使用相应的 ARM64 输入，安装后验证主程序为 ARM64。


## 安装验收中的网络控制

临时虚拟机先用系统 curl 的独立副本确认外网可达，再用出站阻断规则限制该副本以及客户端、服务、内核和 WebView 等指定程序。检查规则已启用且副本无法再连接外网，同时该副本必须可以访问本机的测试订阅和代理。关闭预检用的模拟进程，使用独立日志重新启动同一服务，安装后只认真实运行客户端产生的回执。此规则限制指定程序，不能证明整个虚拟机断网。


## 代理连接验证

临时虚拟机的测试订阅指向本机 HTTP 代理。通过客户端的混合端口请求保留测试地址 192.0.2.33 上的资源。测试端仅接受该地址指定端口的 CONNECT 和随后的 GET，直接控制请求无法产生代理回执。目标服务由测试进程在本机模拟，不向目标地址转发。对同版内核的独立回环测试运行号为 50879240076。

ARM64 测试在界面打开后等待 Mihomo 监听混合端口，再导入专用订阅。测试需同时观察服务端请求、订阅文件保存、内核运行和代理响应。

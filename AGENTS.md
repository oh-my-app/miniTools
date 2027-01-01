# miniTools 工程上下文

本文件适用于整个仓库，供后续 AI 编程与代码评审使用。`README.md` 面向使用者，
`DISTRIBUTION.md` 记录发行操作，[docs/engineering.md](docs/engineering.md) 保存产品约束、架构和权限；本文件保存助手操作与验证要求。

## 项目定位

- miniTools 是 macOS 26+ 的菜单栏效率工具，核心场景是键盘优先的剪贴板历史、编码转换、Safari 窗口切换、窗口管理、鼠标侧键动作和手动合盖运行。
- 技术栈是 Swift 6.2、SwiftUI、AppKit、ApplicationServices、Carbon、CoreImage 与 Vision；项目由 Swift Package Manager 构建。
- 用户可见品牌写作 `miniTools`；Swift 模块、可执行文件和 Target 使用 `MiniTools`。
- Bundle ID 是 `com.omzcj.minitools`，应用为 `LSUIElement`，不显示 Dock 图标。
- 界面文案以简体中文为主。不要重新引入“剪贴板工具”“内容处理”等旧名称；当前功能名是“编码与转换”和“Safari 窗口”。
- 所有处理默认在本机完成。严格读取剪贴板第一个元素，成功后才按结果类型覆盖剪贴板。

## 开工入口

先检查Git状态并保留用户及其他会话修改；不reset、clean、stash、强推或擅自切分支。
修改功能前读取 [docs/engineering.md](docs/engineering.md) 中对应的产品约束、架构和权限章节。
保持本机数据、既有用户配置迁移、稳定应用身份、异步取消和主线程边界，不以真实剪贴板、Safari或系统设置进行常规测试。

## 本地构建与签名

`Scripts/run-debug.sh` 仅供用户明确要求的本地功能调试使用；常规开发会话不得运行它，也不得启动本地构建验证真实功能：

```bash
./Scripts/run-debug.sh
```

该脚本使用稳定的 Apple Development 身份组装固定路径 `dist/miniTools.app`，再替换并启动应用。获得明确本地调试要求时，必须保持固定 Bundle ID、固定路径和稳定签名，才能让 TCC 权限在重复构建后继续有效。

不要使用 `swift run MiniTools` 验证权限相关功能；不要把 ad-hoc 构建覆盖到 `dist/miniTools.app`。发行包必须留在 `dist/release/miniTools.app`，否则下一次本地调试可能持续报告辅助功能状态异常。

`Scripts/build-app.sh` 不允许退回 ad-hoc。若本机存在多个 Apple Development 证书，应显式传入稳定身份：

```bash
CODE_SIGN_IDENTITY="Apple Development: Name (TEAMID)" ./Scripts/build-app.sh
```

`Scripts/package-release.sh` 只接受 Developer ID Application 身份，并生成启用 Hardened Runtime 和安全时间戳的通用发行包；`Scripts/notarize-release.sh` 负责上传 Apple 公证、staple ticket、验证 Gatekeeper 并重新生成最终 ZIP 和 SHA-256。不要把本地 Apple Development 签名用于公开发行，也不要让发行流程回退到 ad-hoc。

项目仅支持 Apple Silicon，主应用、合盖运行 helper 和独立 omcli 启动器只生成 arm64 二进制，不再构建 x86_64。先签署 helper 和启动器，再签署外层应用。正式 helper 仅由 `/Applications/miniTools.app` 管理；`dist/miniTools.app` 不得注册或查询正式后台服务。

## 自动化验证（GitHub Actions）

常规开发和发行会话不在本地执行 `swift test`、`swift build` 或 macOS 平台校验；不要求开发机安装 Swift/Xcode，也不借助其他设备绕行测试。自动化检查统一在 GitHub CI / Actions 的 macOS runner 上执行，不能因为本机缺少工具链跳过远端质量门禁。

- `.github/workflows/ci.yml` 保留每个 PR 的 `Build and test`。用基线策略核对合并提交双亲和完整差异，只有 `Scripts/ci_scope.py` 明列的可移植改动允许仅跑 Linux。策略缺失或证据不足时回退 macOS，不能根据 PR 名称、标签、分支或上传的制品跳过检查。
- `Scripts/ci-check.sh portable` 在 Linux 做 diff、plist、脚本和发行回归。`platform` 做原生工具链和 plist 检查。普通源码运行 `swift test`，诊断和依赖改动用 `probe` 一次 arm64 Release 测试构建完成全套测试、SDK 回环和三份测试符号校验。测试产物不得用于签名发行。
- `ci.yml` 的主线推送仅复用可证实同树、同仓、同基线的成功 PR macOS 测试。策略变更、检查步骤不全或证据缺失须实际测试。`codeql.yml` 日常保留 Linux Actions、Ruby 和 Python，Swift CodeQL 只在每周和手动执行，每次完整扫描。
- `.github/workflows/beta.yml` 在准确候选 SHA 上无参数运行 `Scripts/ci-check.sh`，独立执行完整测试，与签名打包并行。测试或安全检查失败不得提升正式版。
- UI、快捷键、AX、鼠标监听变更需补充可隔离单元测试；测试不得启动应用、操作真实剪贴板、Safari、系统设置或发送真实输入。窗口调整通过内存矩形和伪读写验证，不安装第三方应用、不增加 GUI 自动化、CI job 或矩阵；真实流畅度与到位情况由用户体验反馈。
- 本地仅做源码审阅、Git 状态和 `git diff --check` 等无需 macOS 的轻量检查；提交不以本地 Swift 测试为前置条件。交付须记录实际源码/候选 SHA、Actions run 和结果，不能用其他提交的成功结果代替。
- 发行 Actions 保留 ZIP SHA-256、主应用/helper 的 arm64、Developer ID 签名、Apple 公证、stapling、Gatekeeper 和 Sparkle 签名验证；不启动发行包代替固定路径的稳定签名调试包。

开发与发行会话默认不做本机功能测试。交付时明确区分远端自动化结果与运行时未验证项，不能把编译或单元测试通过描述成“功能已验证”。本地功能调试仅按用户明确要求执行，仍须遵守上文稳定路径和签名约束。

## 发行边界

- 公开入口为仓库根 `install.sh`。只使用系统工具验证本仓最新正式包。现有 Cask、未知应用或命令、冲突链接不得自动删除。保持 `/Applications/miniTools.app/Contents/Helpers/omcli` 与用户命令链接稳定。安装与 GUI 均不得引导下载 Go 程序。仅直接执行启动器时复用受控的用户缓存或下载已核验的 omcli 稳定版。测试只用临时根、合成包和替身命令。正式发行须用安装脚本只读复验公证后的实际 ZIP。

- release-ci 使用 `VERSION_SCHEME=compact` 按上海日期分配 `yyMMdd.x`，序号跨日递增。用两段版本命名公开制品、标签、应用展示和 Sentry release。Apple 短版本补 `.0`，Sparkle 内部版本为 `20${version}.${GITHUB_RUN_NUMBER}`。更新源调整展示后都要重新签名并验签。不可把源码 plist 用作编号计数器。

- 发行入口、候选身份与失败恢复统一见 [DISTRIBUTION.md](DISTRIBUTION.md)，从准确源码请求Actions独立候选。
- 默认分支 `beta.yml` 只接受 `pull_request_target` 的 `labeled` 或手动准确 SHA。固定版 release-ci 通过 `PROTECTED_RELEASE_REQUEST=1` 复核同仓、writer 和当次授权的 PR head。更新 head 必须重新加 `release` 标签。不得在准备、回写或发布作业执行 PR 代码。候选测试仅有只读权限，独立 Linux 作业回写准确 SHA 的必需状态。只对自动候选版本提交启用 `CANDIDATE_SKIP_PR_CI=1`，候选仍须实际测试和 CodeQL。
- 打包以工作流的受信主线 SHA 为 HEAD。只载入允许的普通源码、文档与保留版本的 plist，核对候选 tree。加载凭据前完成编译，签名不启动候选程序、不执行候选脚本或测试、不使用共享构建缓存。Beta 只下载打包作业返回的制品 ID。
- Beta构建与质量检查并行；必需检查通过后自动提升同一ZIP，不等人工批准、不依赖发布代理。
- 保留Developer ID、Team ID、helper身份、Apple公证、stapling、Sparkle签名与必要CI；取消额外Git标签签名门禁不改变应用签名要求。
- 过期候选不得写feed或正式版；不重建或覆盖已发布制品。产品Release不等待Tap、不升级设备、不发送飞书通知。
- 文档修改不自动发行。普通开发不启动应用；自动化通过不代表真实权限、交互和性能已验收。

## 资源与许可

- 原创代码使用 MIT License。
- Smartisan 风格锤子图标和写轮眼动画资源不自动包含在 MIT 授权中，来源与状态见 `THIRD_PARTY_NOTICES.md`。
- 在确认再分发权利或替换为原创资源前，不要把当前图稿描述为适合无条件公开发行。

## 设置分类

设置导航只保留分类选择，控制器观察和清除确认归对应功能页。`ShortcutRegistry` 统一管理面板、剪贴板与窗口注册，冲突提示和实际生效键分离。改键失败保留原键，窗口默认键整组注册成功才写偏好，失败尝试恢复并报告不可恢复的键。Caps 前缀只路由已注册的面板和窗口四修饰键。测试用模拟注册器与隔离偏好，禁止真实 Carbon 注册和按键。

- 通用集中登录启动、辅助功能/输入监控授权及当前版本号（不显示构建号）；授权只在用户点击时请求，设置出现和应用回到前台时查询状态，无后台监控。
- 「键盘映射」中的十一条规则默认关闭且分别持久化；Homerow 的四修饰键+M/逗号/句号 → Control+同键（三键一组）及 Ghostty 的四修饰键+斜杠 → Control+斜杠，目标应用自行响应。Caps Lock 前缀只路由 miniTools 当前四修饰键动作和另行启用的上述四个精确映射，不向其他应用透传任意 Hyper；独立开关可在单按 Caps Lock 时切换英文布局与上次使用的输入法，组合键不得切换。macOS 系统级 Caps Lock 切换输入法需用户在系统设置中关闭，不自动改全局配置。保留按下前的大小写锁定状态，HID 松键与 session 事件交错时不可把第二个迟到事件视为新一次按压；miniTools 已注册键优先。保留现有 `capsShortcuts` 持久化标识，升级后沿用用户开关，新 `capsInputSourceSwitch` 默认关闭。双击右 Command 目标为 Codex（实际 Bundle ID `com.openai.codex`，原规则标题写 ChatGPT）。事件 tap 必须按需开启，权限失效、方案切换或停用时取消按键状态及长按；未命中事件放行，不修改 Karabiner/Homerow 配置。CI 仅做可隔离状态机测试，真实键盘交互需用户体验。
- F10 静音、F11 音量减、F12 音量加分别默认关闭并持久化。只匹配无 Command/Option/Control/Shift 且未按住 Caps 的功能键事件，发送系统音量键的平衡按下/松开事件；音量减/加跟随物理键重复，静音每次按压一次。监听重置清空按键状态，延迟发送前核对规则和监听仍有效；不修改系统功能键设置、不重复处理原生媒体键，不以真实输入作常规测试。
- 单按输入法切换规则启用时，设置页显示单按判定、切换请求和约一秒后的输入源结果；等待 Caps 原锁定状态恢复成功后才切换，HID 松键早于 session 事件时等待晚到事件，无法确认恢复则不切换并诊断。诊断不记录按键内容，不将请求成功或输入源 ID 变化当作第三方输入法内部中文模式已生效。
- 输入源切换优先通过可选的私有 TSM 通道交给当前键盘焦点进程处理；动态符号、源序列化或端口不可用时保留公开 TIS API 回退，同进程或未知焦点直接使用 TIS。发送和回复分别最多等待 50ms；已尝试发送后失败或回复超时不重复选择。焦点变化、规则停用、新按压及事件 tap 重置使旧请求的后续操作和诊断失效；回复循环可能重入主线程，不能在事件 tap 回调里发送 TSM 请求。只核对准确目标输入源，不模拟固定系统快捷键、不抢焦点、不缓冲输入内容。隔离测试使用注入客户端，不调用真实输入源或消息端口。
- Caps 按住期间只把已识别的修饰键键码的 `flagsChanged` 计作组合；未知键码的事件不能阻止单按切换，仍被阻止时诊断显示修饰键键码。
- 「编码与工具」设置分类保存统一面板快捷键（默认四修饰键加 Space）和 JPEG 压缩质量，功能名仍为「编码与转换」，保留上次使用页签。跨屏默认键为四修饰键加分号/单引号；仅一次迁移旧默认 P/分号，保留自定义及迁移后重新选择旧键的配置。备忘录只加入未配置或明确恢复时的默认名单，既有显式名单不补回。

## 窗口管理

- 窗口管理仅保留“尺寸与位置”，移除经典布局目录、循环算法、命令、设置切换与快捷键注册；不再读取 `windowManagementModeV2`。保留尺寸与位置自定义快捷键、长按阈值、跨屏设置、兼容名单和历史统计；经典鼠标动作失效时只忽略该绑定，不丢弃其他绑定。鼠标动作菜单提供当前尺寸（短按目标）与位置动作。反斜杠/J/K 短按松键触发，长按只触发一次，默认 200ms、可配置 100–600ms；停用时取消长按及旧 AX 请求。
- “尺寸与位置”必须复用当前串行 AX 服务、兼容名单、跨屏设置和只读诊断，不恢复旧调整引擎。U/H/O/L 分别让窗口左上/左下/右上/右下角对齐屏幕可用区域同一角；保持尺寸、重复幂等，不按尺寸识别或循环。Return保持尺寸居中。定位紧接未完成尺寸命令时可完成其目标尺寸；兼容路径必须使用明确角锚点按实际尺寸定位，不能由全宽/满高目标反推。旧H/L存储标识保留给左下/右下，保留自定义键。尺寸键默认反斜杠/I/J/K，位置键默认U/H/O/L/Return；仅迁移当前上一版默认值一次，不覆盖自定义及迁移后主动改回的旧键。实际宽高已匹配尺寸目标时（沿用8pt容差），在进入动画作用域/任何AX写入前结束并记录unchangedSize，不再居中；改变尺寸时若当前宽高均与屏幕可用区域相差不超过8pt，全宽半高目标对齐可用区域上半屏，其他目标居中；其余按左上、左下、右上、右下优先匹配同角（横纵各8pt），固定窗口该角实际坐标，无匹配则居中；兼容路径继续按实际尺寸保持所选角或居中。不缓存最小尺寸。输入测试使用虚拟计时，不发送真实输入。

- 「跨屏时保持窗口布局比例」默认关闭，设置入口在窗口管理的跨屏操作；开启后按可用区域同比例映射位置和尺寸，关闭保持绝对尺寸/超出缩小。所有动作入口共用设置，不做应用特判、长期尺寸记忆或后台监听。记录来源/目标可用区域、模式与最终矩形；不改变同屏调整兼容名单。

## 窗口调整兼容边界（2026-11-07）

用户已体验统一基线：Sublime、微信、Numbers保持正常；M5日志显示Safari/Finder/Codex/QQ/飞书有异步变化及尺寸约束。默认连续“位置 → 尺寸 → 位置”不变，只在本机设置名单精确匹配的应用中使用兼容路径，默认名单由 `WindowAdjustmentPolicy.defaultBundleIdentifiers` 提供（七项，含备忘录）。设置支持选择 .app 添加、移除和明确确认后恢复默认；用户清空或移除的选择必须持久化，不能在升级/重启时自动补回。动作分派时取得不可变名单快照，后台AX队列不得读取主线程设置对象；不要扩展为全应用等待或按技术框架分流。临时AX动画状态必须尝试恢复，系统辅助技术启用时保留原状态；无支持时回退几何兼容。诊断为只读延迟取样，不能成为额外补偿或永久最小尺寸推断的依据。真实流畅度与到位由用户体验验收。

## 修改时的工作约定

- 剪贴板历史采集只读系统剪贴板；同条目已取得的文本在原始数据随后不可读时保留为 UTF-8 表示，不恢复惰性 getter 或强制解包。暂时不可读的同一变更计数在现有轮询最多尝试三次；隐私标记、自身写回及不支持类型直接忽略，内容变化或停用时丢弃旧快照。回归注入读取和计数，不访问真实剪贴板。
- 打开历史面板先呈现，再排队采集当前内容；请求遵守监听代次与停用取消。历史元数据索引只在首次加载或失败恢复时从磁盘建立，所有存储写操作同步更新缓存；每次复制不得为刷新列表全盘重读 JSON。保持既有磁盘格式、保留期限、浏览上下文和重启恢复；用目录读取计数及临时存储验证，不读取用户历史或做真实延迟测试。
- 开始前查看 `git status`，保留用户和其他会话留下的无关改动；不要通过 reset、checkout 等方式清除它们。
- 优先修正产生问题的状态模型、布局策略或服务边界，避免继续堆叠仅对单一截图生效的 UI 补丁。
- AppKit/SwiftUI 桥接处尤其注意主线程、窗口生命周期、隐式动画和异步回调越界。
- 添加新功能时同步检查设置入口、`AppCommand`、快捷键/鼠标可分配性、状态栏文案和测试，但不要为了“统一”制造没有实际复用价值的抽象。
- 用户可见行为、默认值、权限或发行方式发生变化时，同步更新 README、DISTRIBUTION 和本文件中对应部分。
- Sentry Cocoa 使用 SwiftPM 的 `SentrySPM`，默认关闭。仅主程序允许用户在指定设备明确配置 `~/Library/Application Support/com.omzcj.minitools/Monitoring/sentry.conf`，属主、权限、链接、ACL 和格式必须严格验证。应用只能写 `disabled`，正常退出不可改变持久授权。文件不存在时保留 `SENTRY_DSN` 启动注入（读取后移除）和“通用 → 诊断”仅本次安全输入。无效文件或停用标记禁止回退。`SENTRY_DISABLED=1` 优先。环境与 release 只允许进程环境覆盖。DSN 禁止写入 Info.plist、app、偏好、钥匙串、全局环境、日志、回复、CI 或仓库，不传给 helper。文件测试只用临时目录及合成值。
- 只允许固定错误码与脱敏崩溃，错误采样 100%，四项固定操作的耗时采样 5%。不得上传剪贴板、用户输入、应用标识、路径、请求、环境变量、参数或任意上下文。仅在 staging 验证 `sentry_test=true` 的合成事件。CI 用回环接收器和临时缓存，不发送真实事件。真实验证须单独核对项目、源码 SHA、Issue 和告警隔离。
- 发行须核对最终 ZIP 中主程序、PowerHelper 和 omcli 启动器与独立 dSYM 的 arm64 UUID。配置 `SENTRY_AUTH_TOKEN` 时通过固定 CLI 上传到 `assassinor/minitools`。用固定 release-ci 脚本在 Beta 成功后记录 staging、同一 ZIP 正式提升后记录 production，见 `DISTRIBUTION.md`。CI 回环、符号上传与 deploy 不能代替桌面运行时验收。

## 提交、合入和恢复

- 从最新 `main` 开短分支，提交前核对差异。通过 PR 核对准确 head 的必需检查，解决讨论后 squash 合入，再核对合入提交的主线检查。交接附提交、运行和未验证项。
- 发布需另有授权。只对准确 SHA 请求一次，新提交重新授权。失败先核对原 run、`release-state`、候选 PR、标签和制品摘要，确认可重试后再恢复原 run。不要重复分配版本或覆盖制品。

## Issue 与验收

简单修改可直接提 PR。跨次跟进、待决策或需要实际体验的任务先开 Bug、Feature 或 Task，写清验收条件，关联组织私有 Project。公开内容必须脱敏。
优先级用 `priority:P0`、`priority:P1` 或 `priority:P2`，依赖决策、受阻或待体验时分别加 `needs:decision`、`blocked` 或 `needs:verification`。
需要体验时用 `Refs #编号` 关联 PR，保留 Issue 到验收通过再关闭。自动化通过只说明已完成对应检查。
`release` 只用于已明确授权的准确提交，分流 Issue 或普通 PR 时禁用该标签。
Ruby 依赖在 `apple-ci` 统一维护，安全更新也要核对两个调用方的 Gemfile 与锁文件。

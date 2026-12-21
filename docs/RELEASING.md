# 发版：Developer ID 签名与 Apple 公证

配置完成后，推送 `v*` 标签就会由 `.github/workflows/release.yml` 自动完成以下步骤：

1. 构建 Apple 芯片（arm64）和 Intel（x86_64）两个安装包。
2. 用 Developer ID 签名，开启加固运行时和安全时间戳。
3. 提交 Apple 公证并把公证票据盖章进 App。
4. 上传到一个草稿 Release。
5. 提一个更新 `Casks/msnip.rb` 的 PR。

在下面的配置做完之前，这个 workflow 显示为「跳过」，原来的发版方式不受影响。

## 一次性配置

### 1. Apple 开发者证书与公证密钥

1. **加入 Apple Developer Program。** 个人账号即可，99 美元/年。
2. **创建「Developer ID Application」证书。** 只有账号持有人（Account Holder）能创建，任选一种方式：
   - 在 Xcode 里：Settings › Accounts › 选中团队 › Manage Certificates › 左下角 + › **Developer ID Application**。
   - 在网页上：developer.apple.com › Certificates › + › **Developer ID Application**（选 G2 Sub-CA）。证书签名请求（CSR）用「钥匙串访问 › 证书助理 › 从证书颁发机构请求证书」生成。
3. **导出证书为 `.p12`。** 打开「钥匙串访问 › 登录 › 我的证书」，右键「Developer ID Application: 名字 (TEAMID)」› 导出，格式选 `.p12`，并设一个密码。
4. **创建公证用的 API Key。** 打开 App Store Connect › 用户和访问 › 集成 › App Store Connect API › 团队密钥 › 生成，访问权限选「开发者」。
   - 下载 `AuthKey_XXXXXXXXXX.p8`，**只能下载一次**。
   - 记下 Key ID，以及页面上方的 Issuer ID。

### 2. GitHub 仓库设置

1. **创建 `release` 环境：** Settings › Environments › New environment，名称填 `release`。
   - **Required reviewers：** 勾选自己。之后每次发版都要你在 Actions 页面点批准，才能用到证书。
   - **Deployment branches and tags：** 选 Selected branches and tags，添加一条 Tag 规则 `v*`。
   - **Environment secrets：** 添加下面 5 项。

     | Secret | 内容 |
     | --- | --- |
     | `DEVELOPER_ID_P12_BASE64` | `base64 -i DeveloperID.p12 \| pbcopy` 复制出的内容 |
     | `DEVELOPER_ID_P12_PASSWORD` | 导出 `.p12` 时设的密码 |
     | `NOTARY_KEY_P8_BASE64` | `base64 -i AuthKey_XXXXXXXXXX.p8 \| pbcopy` 复制出的内容 |
     | `NOTARY_KEY_ID` | API Key 的 Key ID |
     | `NOTARY_ISSUER_ID` | Issuer ID |

2. **允许 workflow 创建 PR：** Settings › Actions › General › Workflow permissions，勾选 **Allow GitHub Actions to create and approve pull requests**。自动开 Cask PR 需要这一项。
3. **打开发版开关：** Settings › Secrets and variables › Actions › Variables，新建仓库变量 `MSNIP_RELEASE_SIGNING`，值为 `true`。不设这个变量，workflow 就不会运行。
4. **处理本机副本：** 把本机的 `.p12` 和 `.p8` 存进密码管理器，然后删除。

### 3. 本机（可选）

- **在本机打公证包：** 先把公证凭据存进钥匙串，再用 `--release` 构建。
  ```bash
  xcrun notarytool store-credentials msnip-notary \
    --key AuthKey_XXXXXXXXXX.p8 --key-id <Key ID> --issuer <Issuer ID>
  MSNIP_NOTARY_PROFILE=msnip-notary bash scripts/bundle.sh --release --arch arm64   # Intel 版换成 --arch x86_64
  ```
- **日常构建也用 Developer ID 证书签名（推荐）：** 在 `~/.zshrc` 里加一行：
  ```bash
  export MSNIP_SIGN_IDENTITY="Developer ID Application: 名字 (TEAMID)"
  ```
  - 这样本机编译版和正式版的签名身份一致，两者来回安装时不用重新授予「屏幕录制」和「辅助功能」。
  - 从现在的「MSnip Local Signer」切换过来后，需要重新授权一次。
  - 本机构建不需要公证。

## Release 回归

CI 和发版共用 `.github/workflows/release-tests.yml`。测试任务只有仓库读取权限，所有运行机均通过后才进入签名环境。测试文件和临时模块不进入 App。

- `xcode-27` 使用打包工具链运行完整的 `bash scripts/test-release.sh`。CI 和发版都在这款镜像上构建 Apple 芯片和 Intel 两个包并核对体积。

- macOS 26 运行 `bash scripts/test-release.sh`，先用最小工程验证目录冲突、原样导入和反射检查，再用打包的 Swift 优化和链接参数编译单模块单测及截图、录屏、识字子进程、配置与翻译测试。单测仍使用源码文案，编号后的三语对照由 `bundle.sh` 单独验证。
- macOS 15 使用 Xcode 26 编译并在 15.x 系统执行 `bash scripts/test-release.sh --translation`，核对 `AppConfig` 编解码、可写键路径、错误文案及实际 SwiftUI 视图的 `translationTask` 回调。各运行机在已有中英包时核对有序译文，缺包时验证截图遮罩阻止下载并明确跳过译文校验。

用 `bash scripts/test-release.sh --overlay-copy` 检查抓屏互斥、截图复制和历史拖放。测试在离屏画布上移动和缩放选区，模拟松手后的外部 `⌘C` 和手动复制。历史测试暂停写盘队列，确认预览可用、开始拖放不等写盘，再让接收方读取 PNG 的实际路径。测试只使用合成图和独立剪贴板。

用 `bash scripts/test-release.sh --vision` 检查预览和识字进程。离屏预览配合模拟子进程检查主动识字、停留触发、切图复用、关窗回收、重新启动以及其他窗口的任务能否完成。超长图检查逐字坐标，并在第一段识别期间关窗，确认后续分段不再发送。最后让模拟进程读完请求后不回复，核对应用退出时主线程及时返回、正在执行和排队的请求都能结束，且退出后不会重启子进程。

`--translation` 还会用独立剪贴板和按键记录器检查原地替换。复制超时可全选重试，切窗、选区改变、读取失败和取消后不得写回，用户新复制的内容不得被还原覆盖。这项测试不向其他应用发送按键。

朗读回归使用本机已有的语音和独立的内存偏好。检查同一窗口切换、清除偏好后下一次朗读选中的声音，以及音色失效时能否回到对应语言的系统声音。粤语同时识别 `zh-HK` 和 `yue-HK`，不应选中台湾普通话。测试只检查朗读请求，不播放声音或下载语音。

复测第三方划词兼容性时，在该工具允许划词的应用中启动普通区域截图。分别打开和关闭划词，拖出选区后连续移动、缩放并松手。两种情况下都应能继续标注，手动按 `⌘C` 应立即完成截图。另用单击选窗、双击复制和回车各试一次。

在已经装好中英语言包的 Mac 上，用 `MSNIP_REQUIRE_OFFLINE=1 bash scripts/test-release.sh --translation` 强制要求实际翻译成功。若系统报告缺包，该命令会失败。

更换工具链、调整反射参数或修改离线翻译桥接后，另在 macOS 15 上用尚未安装的语种核对首次下载。日常 CI 不操作系统下载确认框。

1. 在普通翻译窗口指定源语种和目标语种，提交短句。取消系统下载框，确认窗口及时恢复可操作，语言包仍未安装。
2. 再次提交并确认下载。核对首次请求直接返回译文，记录耗时。仅看到下载弹窗或等到超时，都不能算通过。
3. 退出并重新启动，按相同语种翻译两行不同内容。确认不会再次要求下载，两行顺序及语言正确。不需要删除已有语言包。

## 每次发版

1. **改版本号：** 修改 `scripts/bundle.sh` 里的 `VERSION`，提交并推送到 `main`。
2. **打标签并推送：** `git tag v1.0.0 && git push origin v1.0.0`。不要先用 `gh release create` 建 Release，workflow 会自己建草稿。
3. **批准运行：** 在 Actions › Release 里批准 `release` 环境，然后等它跑完。编译加两次公证大约需要 15–30 分钟。
4. **发布 Release：** 在 Releases 页面打开草稿，补上更新说明后发布。
5. **合并 Cask PR：** 合并自动创建的「build: update Homebrew Cask to v1.0.0」PR。**一定要在第 4 步之后合并**：草稿里的安装包外部下载不到，提前合并会让 brew 安装失败。

**公证失败时：**
- Job 日志里会打印 Apple 返回的公证日志。
- 如果代码没改，只是网络或 Apple 服务的临时问题，直接 Re-run 即可。
- 如果需要改代码，改完后删除这个标签再重新打标签推送。
- workflow 只会覆盖草稿 Release 里的安装包。已经发布的 Release 会被拒绝覆盖，否则 Cask 里的 SHA256 会失效。

## 第一个公证版需要顺带做的事

- **README：** 在 `README.md` 和 `README_ZH.md` 里删掉 `xattr -cr` 和「ad-hoc 签名」相关的说明和常见问题，改成下载解压后直接打开。Homebrew 段落里「用 `xattr -cr` 清除隔离属性」那句也要删掉。
- **Release 说明：** 写明从旧版本升级后，要重新授予一次「屏幕录制」和「辅助功能」，因为签名身份从 ad-hoc 换成了 Developer ID。
  - 如果系统设置里 MSnip 的开关是打开的但不生效，先用 − 删掉这一项，再重新添加。
  - 之后的版本不用再授权。
- **Cask：** 不用手动处理，Cask PR 会自动删掉 `postflight` 里的 `xattr -cr`。

## 到期、泄露与安全

- **证书到期：** Developer ID 证书有效期 5 年。签名时带了时间戳，所以证书过期或会员到期后，已发布的版本仍能正常打开，只是不能再签新版本。
- **吊销证书：** 证书一旦吊销，用它签过的版本可能会被 Gatekeeper 拦截。所以只有 `.p12` 泄露时才吊销，然后重新签发证书，并更新 Secret。
- **API Key 泄露：** 在 App Store Connect 里撤销这个密钥，再生成一个新的。
- **Secrets 隔离：** Secrets 只在 `release` 环境里可见，PR 和普通推送触发的 workflow 都拿不到。
- **第三方 action：** workflow 只用了固定到 commit 的 `actions/checkout`。
- **签名材料：** 证书导入到临时钥匙串里，job 结束时会删除。

# IPA 与 Release

GitHub Actions 使用 `xcode-27`、稳定版 Xcode 27.0 与 XcodeGen 编译真机 Release archive，再打包为 `Payload/Cove.app`。产物是 **未签名 IPA**，要求 iOS 26+，需要下载后用自己的签名工具签名才能安装。它不适用于直接提交 TestFlight / App Store。

GitHub 的 `xcode-27` runner 当前处于 preview；固定使用稳定版 Xcode 27.0，避免 Xcode 26.x 在本项目 Release 编译时出现的 Swift IRGen 崩溃。iOS 最低版本仍为 26，不需要关闭严格并发或 Release 优化。

不需要 Apple 证书或 GitHub Secrets。公开构建不包含私有站点、预置收藏、开发描述文件或用户资料；站点可在 App 内导入。本地 `Cove-test.ipa` 属于开发签名测试包，与此流程不同。

## 合并与发布

1. 通过 PR 合并代码到 `main`。涉及应用源码、资源、打包流程或项目配置的 PR 会验证真机 archive 和 IPA；单元测试等回归由 CI 负责。
2. `main` 的导出检查、构建和单元测试通过后，CI 为该提交准备一份 Release 草稿。首次版本为 `v1.0.0`，后续按最高正式版本递增补丁号。在 GitHub → Releases 打开草稿，核对目标提交、版本和更新日志。需要次版本或主版本时可以手动改标签。
3. 点击 **Publish release**。`release.published` 事件触发 `IPA Release` workflow，编译该 Release 标签对应的提交。
4. 构建完成后，自动将 `Cove-1.0.0-unsigned.ipa` 与同名 `.sha256` 附加到你发布的 Release。发布前会校验文件摘要和标签指向。

新提交通过 CI 后会更新机器人草稿的目标提交和自动生成的说明。请将手写内容放在两个 `cove:generated-notes` 标记之外。修改版本号或删除标记可接管草稿。已有人工草稿、多份草稿、版本号被占用或提交已有标签时，自动准备会跳过。请在网页或使用自己的 GitHub 身份发布草稿。

仅保存草稿、编辑说明或单独推送标签不会触发打包。发布后，附件需要等 Actions 构建完成才会出现；失败可在 Actions 重跑，重跑会替换该 Release 的同名 IPA 和校验文件。

标签必须为 `vX.Y.Z`，例如 `v1.0.0`。暂不支持带后缀的预发布版本。Release 需要允许上传附件；启用不可变 Release 会阻止发布后追加附件，不适用于这条流程。

## 手动测试包

合并 workflow 后，在 Actions → IPA Release → Run workflow 选择分支，并填写 `1.0.0` 这样的版本号。手动构建仅上传 artifact，保留 14 天，不生成 Release。PR 构建使用 `0.0.0`，同样只上传 artifact。

`CFBundleShortVersionString` 来自版本号，`CFBundleVersion` 来自该 workflow 的 `github.run_number`；重跑同一 run 保持相同 build number。日常 Xcode 构建仍使用项目里的 `1.0` / `1` 默认值，应用 Bundle ID 保持不变。

下载 IPA 与校验文件到同一目录后运行：

```sh
shasum -a 256 -c Cove-1.0.0-unsigned.ipa.sha256
```

## 本地复现

使用不含根目录 `sites/`、`data/`、`config/` 内容的干净 checkout，并安装稳定版 Xcode 27.0 与 XcodeGen：

```sh
python3 scripts/test_release.py
bash scripts/build-ipa.sh 1.0.0 1 /tmp/cove-release
```

输出目录需没有同版本 IPA。脚本验证 arm64、iPhoneOS、应用身份、签名与私有预置边界；失败时已发布的 Release 仍在，但不会上传 IPA。正式版本使用新的版本标签；不要移动已有发布标签。

# Typefly AI 电脑输入法（Mac / Windows）

**Typefly AI 电脑输入法（自由输入法 Typefly 的电脑版）是一个带 AI 翻译的输入法：用你的母语打字，按一个键就译成外文上屏，和外国人交流无障碍。** 电脑版目前免费试用。

[English](#english) · [日本語](#日本語)

> 想让 AI 替你在电脑上点按、办事？那是另一个工具 **[Typefly Desk（小飞）](https://github.com/tanktangmold/typefly-desk)**，和这个输入法是两个东西。

## 下载

| 系统 | 安装包 | 要求 |
|---|---|---|
| Mac | [Typefly-Mac-1.0.94.dmg](https://github.com/tanktangmold/typefly-keyboard/releases/latest/download/Typefly-Mac-1.0.94.dmg) | Apple 芯片（M 系列），macOS 26.4 以上 |
| Windows | [Typefly-Windows-0.9.12-Setup.exe](https://github.com/tanktangmold/typefly-keyboard/releases/latest/download/Typefly-Windows-0.9.12-Setup.exe) | 64 位 Windows 10 / 11 |

所有版本见 [Releases](https://github.com/tanktangmold/typefly-keyboard/releases)。安装、权限、卸载请看 [安装说明](安装说明.md)。

**下载后先核对 SHA-256**，和 [SHA256SUMS.txt](SHA256SUMS.txt) 对得上再安装：

- Mac 版用 Developer ID 签名，并经过苹果公证，里面的文件被改动 macOS 会拒绝打开。
- Windows 版暂时没有代码签名。打开时 Windows 会提示「已保护你的电脑」，点「更多信息 › 仍要运行」。

## 能做什么

- **打字**：一个键盘打中文（简体 / 繁体）、日文、英文等多种语言，单按 Shift 切换。
- **译成外文**：打完一句按快捷键，马上译成那种语言上屏。快捷键 Mac 是 ⌃1、⌃2…，Windows 是 Alt+1、Alt+2…，都能改。
- **看懂外文**：在网页、聊天里选中外文，弹出母语意思。
- **润色**：把打好的一句改通顺、改礼貌。
- **按住说话**：在本机识别，说完自动去掉「嗯、呃」和重复。
- **截图**：框选后可以提取文字、翻译。

翻译和润色用你自己选的 AI 服务（Claude、ChatGPT、DeepSeek 等）。Mac 还可以用 Mac 自带的翻译，不用 Key。

## 和「输入法 + 翻译网页」比

| 想把一句中文发成日语 | 系统输入法 + 翻译网页 | 自由输入法 Typefly |
|---|---|---|
| 步骤 | 打字 → 复制 → 打开翻译网页 → 粘贴 → 复制译文 → 回到聊天粘贴 | 打字 → 按 ⌃1（Windows 是 Alt+1） |
| 看懂对方的外文 | 复制到翻译网页 | 选中后按快捷键，旁边显示意思 |
| 语气 | 只看你贴进去的这句，不看对方的上下文 | 连上 AI 后，参考对方原话，用商务、敬语等合适的说法 |
| 语音 | 另开听写 | 按住说话键说，在本机识别 |

## 常见问题

**电脑上（Mac、Windows）有能边打字边翻译的输入法吗？**
有。自由输入法 Typefly 电脑版是带 AI 翻译的输入法，在任何软件里照常打中文，按 ⌃1（Mac）或 Alt+1（Windows），整句译成日语、英语、韩语、德语、法语等上屏。

**要钱吗？**
电脑版目前免费。翻译用你自己选的 AI 服务，费用由服务商收取；Mac 自带的翻译免费。

**支持哪些系统？**
Mac：Apple 芯片（M 系列），macOS 26.4 以上。Windows：64 位 Windows 10 / 11。日文、英文等非中文 Windows 也能用，要先在「语言和区域」里添加中文(简体)。

**语音会上传吗？**
不会。Mac 用苹果的本机识别；Windows 第一次在设置里下载约 490 MB 的语音模型，之后在电脑上识别。

**安装包安全吗？**
Mac 版用 Developer ID 签名并经苹果公证。Windows 版暂时没有代码签名，请对照 SHA-256 校验值。

**源码公开吗？**
公开。个人可以免费使用、阅读、修改、自己编译（包括用在自己的工作里）；商业用途需要另外取得授权，见下面的「源码与许可」。

更多介绍：[电脑版介绍页](https://tanktangmold.github.io/typefly/zh-desktop.html) · [English](https://tanktangmold.github.io/typefly/desktop.html) · [日本語](https://tanktangmold.github.io/typefly/ja-desktop.html)

## iPhone 版

手机上也能这样聊：[在 App Store 下载 Typefly](https://apps.apple.com/app/id6838579900)。

## 隐私

- 要翻译、润色的文字，只发给你在设置里选的 AI 服务。
- 语音在本机识别。
- 截图只在你按快捷键时拍，不存、不上传。

## 源码与许可

这个仓库公开的是**电脑版**（Mac、Windows）的源码。iPhone 版不在这里，也不公开。

**许可证：[PolyForm Noncommercial 1.0.0](LICENSE.md)，另外给个人一项额外许可。**下面是通俗说明，以 [LICENSE.md](LICENSE.md) 原文为准：

| 用途 | 可以吗 |
|---|---|
| 个人下载、安装、使用（包括用在自己的工作和生意往来里） | ✅ 免费 |
| 阅读源码、学习、修改、自己编译给自己用 | ✅ 免费 |
| 学校、公益组织、政府机构等非营利组织使用 | ✅ 免费 |
| 卖它、把它（或改过的版本）打包进收费产品或服务 | ❌ 需要商业授权 |
| 把源码或改写后的代码用在商业产品、在线服务里 | ❌ 需要商业授权 |
| 公司给员工或客户统一安装、部署 | ❌ 需要商业授权 |

**商业授权请联系：tank.tang.mold@gmail.com**

词库、词表、whisper.cpp 等第三方部分沿用各自的许可证，不受上面的限制，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

### 自己编译

- **Mac**（Apple 芯片，macOS 26.4 以上，装好 Xcode）：运行 `MacIME/build.sh`。加 `--install` 会装到本机的 `~/Library/Input Methods`。签名、公证要用你自己的 Developer ID（`MacIME/release.sh`）。
- **Windows**（在 Mac 上交叉编译）：
  1. 运行 `brew install mingw-w64 makensis`，并在 `~/.dotnet` 装好 .NET 10 SDK；
  2. 用 `WindowsIME/tools/build_asr.sh <whisper.cpp 源码目录>` 编好语音识别 DLL；
  3. 运行 `WindowsIME/build.sh`，得到安装程序。

  详见 [WindowsIME/README.md](WindowsIME/README.md)。

---

## English

> Looking for the assistant that clicks through apps for you? That is a separate tool: **[Typefly Desk](https://github.com/tanktangmold/typefly-desk)**.

**Typefly AI Keyboard for Mac & Windows is a keyboard with built-in AI translation: type in your own language, press one key, and it is translated before it is sent.** The desktop version is a free trial for now.

- **Mac**: [Typefly-Mac-1.0.94.dmg](https://github.com/tanktangmold/typefly-keyboard/releases/latest/download/Typefly-Mac-1.0.94.dmg). Needs Apple silicon and macOS 26.4 or later. Signed with Developer ID and notarized by Apple.
- **Windows**: [Typefly-Windows-0.9.12-Setup.exe](https://github.com/tanktangmold/typefly-keyboard/releases/latest/download/Typefly-Windows-0.9.12-Setup.exe). Needs 64-bit Windows 10/11. Not code-signed yet: at the SmartScreen warning, choose More info › Run anyway.
- Check the SHA-256 against [SHA256SUMS.txt](SHA256SUMS.txt) before installing.
- Install, permissions and uninstall steps are in [安装说明.md](安装说明.md) (Chinese).
- iPhone app: [Typefly on the App Store](https://apps.apple.com/app/id6838579900).
- **Source and license**: this repository contains the source of the desktop versions (not the iPhone app). License: [PolyForm Noncommercial 1.0.0](LICENSE.md) plus an additional permission for individuals: anyone may use Typefly for free, including in their own work, and may read, change and build the source for noncommercial purposes. Commercial use (selling or bundling it, using the code in commercial products or services, company-wide deployment) needs a commercial license: tank.tang.mold@gmail.com. Third-party parts keep their own licenses ([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
- More: [Typefly for Mac and Windows](https://tanktangmold.github.io/typefly/desktop.html)

**FAQ**

- *Is there a keyboard for Mac or Windows that translates as I type?* Yes. Type in any app, press ⌃1 (Mac) or Alt+1 (Windows), and the sentence is translated into Japanese, Chinese, Korean, German, French and more.
- *Is it free?* Yes, for now. Translation uses the AI service you choose (billed by the provider); Mac's built-in translation is free.
- *Is my voice uploaded?* No. Speech is recognized on your computer.

## 日本語

**Typefly は AI 翻訳つきの入力方式です。母国語で入力し、キーを一つ押すと外国語に翻訳して入力されます。** デスクトップ版は現在無料でお試しいただけます。

- **Mac**: [Typefly-Mac-1.0.94.dmg](https://github.com/tanktangmold/typefly-keyboard/releases/latest/download/Typefly-Mac-1.0.94.dmg)。Apple シリコン、macOS 26.4 以降が必要です。Developer ID で署名し、Apple の公証を受けています。
- **Windows**: [Typefly-Windows-0.9.12-Setup.exe](https://github.com/tanktangmold/typefly-keyboard/releases/latest/download/Typefly-Windows-0.9.12-Setup.exe)。64 ビット版 Windows 10/11 が必要です。まだコード署名がないため、SmartScreen の警告では「詳細情報 › 実行」を選んでください。
- インストールの前に、[SHA256SUMS.txt](SHA256SUMS.txt) と SHA-256 を照合してください。
- iPhone 版: [App Store の Typefly](https://apps.apple.com/app/id6838579900)。
- **ソースコードとライセンス**: このリポジトリはデスクトップ版のソースです（iPhone 版は含みません）。[PolyForm Noncommercial 1.0.0](LICENSE.md) に個人向けの追加許諾を付けています。個人は仕事を含めて無料で使え、非営利目的ならソースの閲覧・改変・ビルドもできます。販売・同梱、商用製品やサービスへのコード利用、企業での一括導入には商用ライセンスが必要です（tank.tang.mold@gmail.com）。
- 詳しく: [Typefly デスクトップ版](https://tanktangmold.github.io/typefly/ja-desktop.html)

**よくある質問**

- *Mac や Windows で、入力しながら翻訳できる入力方式は？* Typefly デスクトップ版です。どのアプリでも日本語で入力し、⌃1（Mac）または Alt+1（Windows）で中国語・英語・韓国語などに翻訳されます。
- *日本語版の Windows でも使えますか？* 使えます。先に「言語と地域」で中国語 (簡体字) を追加してから、Typefly を追加してください。
- *料金は？* 現在は無料です。翻訳には選んだ AI サービスを使います（料金は各社）。Mac 標準の翻訳は無料です。

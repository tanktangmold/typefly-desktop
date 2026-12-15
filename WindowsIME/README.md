# 自由输入法 Typefly · Windows 版

方案：C++ 的 TSF 输入法 DLL（按键、拼音、候选条）+ 以后加的 C# 后台和设置程序（AI、润色、表情包、剪贴板、用量）。
在 Mac 上用 mingw-w64 交叉编译（`brew install mingw-w64`），不需要 Windows 上装编译工具。

## 目录
- `engine/`：拼音引擎，从 `KeyboardUI/PinyinEngine.swift` 移植的标准 C++17，不依赖 Windows。
- `core/ImeCore`：按键逻辑（照 `MacIME/Sources/InputController.swift`），不依赖 Windows。
- `tsf/`：Windows 输入法本体（TSF 文本服务）：注册、按键、下划线、候选条、任务栏「中 / 英」。
  `TsfCompat.h` 补上 mingw 头文件里缺的几个接口（编号对照微软 SDK 头文件）。
- `installer/`：安装包里的「安装.cmd / 卸载.cmd / 使用说明.txt」和 PowerShell 脚本。
- `tests/`：在 Mac 上跑的测试。

## 编译和打包
```
WindowsIME/build.sh
```
得到 `build/Typefly-Windows-<版本>.zip`。在 Windows 上解压，双击「安装.cmd」（会要管理员权限），
再到「设置 › 时间和语言 › 语言和区域 › 中文 › 语言选项 › 键盘」添加「自由输入法 Typefly」。

## 测试（Mac 上）
```
WindowsIME/tests/compare_engine.sh
```
C++ 拼音引擎和 Swift 版跑同一份输入（`tests/inputs.txt`），候选、编码、纠错、学习结果要一模一样。
改了 Swift 版的拼音引擎后要同步改 C++ 版，再跑一次。

`tests/core_test.cpp` 模拟按键检查上屏结果：
```
clang++ -std=c++17 -O2 -o /tmp/core_test WindowsIME/tests/core_test.cpp WindowsIME/core/ImeCore.cpp WindowsIME/engine/PinyinEngine.cpp
/tmp/core_test KeyboardUI/Resources/pinyin_dict.txt KeyboardUI/Resources/pinyin_bigram.txt
```

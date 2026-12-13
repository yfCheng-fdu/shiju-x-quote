# 拾句 · X 引用助手

粘贴 X 原帖，或订阅公开账号，就能生成一份「@ 作者、简短赞语、内容摘要」的引用草稿。审阅后可复制文案并打开原帖，在 X 里选择「引用」发布。

## 选择版本

- **网页版 · Windows / macOS / Linux**。需要 Python 3.10 或更新版本。Windows 双击 [start.bat](./shiju-web/start.bat)，macOS / Linux 运行 `cd shiju-web && ./start.command`。[网页版完整说明](./shiju-web/README.md)
- **macOS 原生版**。使用 SwiftUI，从仓库根目录执行以下构建步骤。

## 构建 macOS 原生版

需要 macOS 14 或更新版本，以及 Xcode 或 Command Line Tools。应用已在 Apple 芯片 Mac 上验证。从源码构建后，双击生成的 `拾句.app`，或运行以下命令打开。

```bash
git clone https://github.com/yfCheng-fdu/shiju-x-quote.git
cd shiju-x-quote
./build.command
open ./拾句.app
```

## 试写一条引用

1. 打开内置示例，或点「粘贴原帖」，填入原帖链接和正文。只填 `@用户名` 和正文也能生成草稿。
2. 在「我的引用」里核对赞语和摘要。可以直接编辑或点「换一版」。
3. 点「复制并打开原帖」，在 X 原帖下选择「转帖 → 引用」，粘贴并发布。发布后可把本机草稿移入归档。

手动粘贴和试写无需 X API 凭据。默认写法会在本机提炼原文重点，外语摘录保留原文。需要中文改写时，可运行 [Ollama](https://ollama.com/download/mac)，下载支持结构化输出的本机对话模型，再在拾句设置中点「查找本机模型」。

## 自动收取新帖

1. 从 X 开发者控制台取得 **App-only Bearer Token**。公开时间线的读取按量计费。[获取凭据](https://docs.x.com/fundamentals/authentication/oauth-2-0/bearer-tokens) · [X API 定价](https://docs.x.com/x-api/getting-started/pricing)
2. 在拾句的「设置 → X API 读取凭据」保存令牌。令牌存于 macOS 钥匙串。
3. 在「订阅账号」添加用户名或主页链接，开启「自动检查」，并保持应用运行。默认每 5 分钟检查一次。

首次开启从当前时间开始收取，覆盖原创帖和引用帖，过滤回复和纯转发。应用按帖子编号去重。自动收取的原文和草稿在本机保留 24 小时，手动粘贴的草稿可随时删除。

## 原生版开发与测试

`Sources/` 存放 SwiftUI 界面、X 时间线读取和文案生成代码，`Tests/` 包含草稿生成、时间线、模型和本地存储的测试。

```bash
./build.command test
```

测试使用模拟响应，无需真实的 X 凭据或 Ollama 实例。完整的配置和排查步骤见[使用说明](./使用说明.md)。

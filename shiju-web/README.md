# 拾句网页版

Windows、macOS 和 Linux 可用的本地 X 引用助手。后端使用 Python 和 FastAPI，界面是单页 HTML，打开浏览器就能审阅草稿。

## 启动

需要 **Python 3.10 或更新版本**。首次启动会从 PyPI 安装依赖。

- **Windows** 双击 `start.bat`。安装 Python 时可启用 Python Launcher 或把 Python 加入 PATH。
- **macOS** 双击 `start.command`，也可以在此目录运行 `./start.command`。脚本使用 PATH 中的 `python3`，可用 `SHIJU_PYTHON` 指定 Python 路径。
- **Linux** 在此目录运行 `./start.command`。若发行版把虚拟环境模块单独打包，请先安装对应的 `venv` 包。

启动后打开 [http://127.0.0.1:8765](http://127.0.0.1:8765)。关闭浏览器标签页后，后台检查会继续运行。在启动窗口按 **Ctrl+C** 可完全退出。端口被占用时，可运行 `python run.py --port 8766`。命令行的 `--no-browser` 可只启动本机服务。

也可以在此目录手动安装并启动。

```bash
python -m venv .venv
# macOS / Linux
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python run.py
```

在 Windows PowerShell 中，将后两条命令里的 `.venv/bin/python` 换成 `.\.venv\Scripts\python.exe`。若 Python 命令是 `python3` 或 `py -3`，用对应命令创建虚拟环境。

## 试用和接入

1. 打开示例，或点「粘贴原帖」，输入 X 原帖链接和正文。
2. 编辑、换一版或撤回改写。审阅后点「复制并打开原帖」，在 X 选择「转帖 → 引用」，粘贴并发布。
3. 要自动收取新帖，在「设置」中填写 **App-only Bearer Token**，在「订阅账号」添加账号，再开启「自动检查」。默认每 5 分钟检查一次。X API 读取按量计费。[X API 定价](https://docs.x.com/x-api/getting-started/pricing)
4. 要使用本机模型，请启动 Ollama 并下载对话模型。然后点「设置 → 查找本机模型」并选择模型。模型不可用时，程序保留本地提炼结果。

阅览、粘贴和内置写作无需 X 凭据或模型。后台收取公开的原创帖和引用帖，过滤回复和纯转发。第一次开启从当前时间开始收取。自动收取的草稿和原文在本机保留 24 小时。

## 数据与凭据

草稿和订阅位置存于 `workspace.json`。默认目录在 Windows 上为 `%APPDATA%\ShijuQuote`，macOS 上为 `~/Library/Application Support/ShijuQuote`，Linux 上通常为 `~/.local/share/ShijuQuote`。

- macOS 上会读取 Swift 版原有的工作区。两个版本使用同一文件时，请退出一个再打开另一个。启动前设置 `SHIJU_DATA_DIR` 可以使用独立的数据目录。
- X 凭据保存在系统凭据库。原生版用户首次使用网页版时需要在设置里重新填写令牌。Linux 上保存凭据需要已配置的系统密钥环。凭据库不可用时仍可粘贴原帖和编辑草稿。
- 应用仅监听本机回环地址 `127.0.0.1`。Ollama 请求仅发往 `127.0.0.1:11434`。

## 开发与测试

在此目录用虚拟环境的 Python 运行以下命令。

```bash
python -m pip install -r requirements-dev.txt
python -m pytest -q
```

测试涵盖离线写作、原生版 JSON 兼容、自动清理、API 路由、时间线分页、限流续查和 Ollama 校验。X 和 Ollama 测试使用模拟传输。

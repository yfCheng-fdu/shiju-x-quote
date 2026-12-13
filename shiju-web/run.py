"""Start one local Uvicorn instance and open its browser tab when ready."""

import argparse
import threading
import webbrowser

import uvicorn

from app import app

HOST = "127.0.0.1"
PORT = 8765


class LocalServer(uvicorn.Server):
    def __init__(self, config, *, open_browser):
        super().__init__(config)
        self.open_browser = open_browser

    async def startup(self, sockets=None):
        await super().startup(sockets)
        if self.started:
            url = f"http://{HOST}:{self.config.port}"
            print(f"拾句 · {url}  （Ctrl+C 退出）", flush=True)
            if self.open_browser:
                threading.Thread(target=webbrowser.open, args=(url,), daemon=True).start()


def main():
    parser = argparse.ArgumentParser(description="启动拾句网页版")
    parser.add_argument("--port", type=int, default=PORT, help="本机端口")
    parser.add_argument("--no-browser", action="store_true", help="启动后不打开浏览器")
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("--port 必须在 1 到 65535 之间")
    config = uvicorn.Config(app, host=HOST, port=args.port, proxy_headers=False, access_log=False)
    LocalServer(config, open_browser=not args.no_browser).run()


if __name__ == "__main__":
    main()

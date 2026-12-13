#!/bin/sh
set -eu
cd "$(dirname "$0")"
if [ ! -x .venv/bin/python ]; then
    python_bin="${SHIJU_PYTHON:-python3}"
    "$python_bin" -c 'import sys; sys.exit("请先安装 Python 3.10 或更新版本。") if sys.version_info < (3, 10) else None'
    "$python_bin" -m venv .venv
fi
.venv/bin/python -m pip install --disable-pip-version-check -r requirements.txt
exec .venv/bin/python run.py "$@"

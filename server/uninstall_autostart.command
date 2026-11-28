#!/bin/bash
# macOS: Finder에서 더블클릭하면 터미널에서 실행돼요
cd "$(dirname "$0")"
python3 air_mouse_server.py --uninstall "$@"
echo
read -n 1 -s -r -p "아무 키나 누르면 창을 닫을 수 있어요"

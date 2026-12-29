#!/bin/bash
cd "$(dirname "$0")" || exit 1
if ! /bin/bash ./install.sh; then
    read -r -p "请查看上方提示。按回车关闭窗口。" _
    exit 1
fi

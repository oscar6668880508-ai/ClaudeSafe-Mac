#!/bin/bash
# 双击新建一套完全隔离的多开实例（独立端口、数据卷、主机名、MAC、Web 密码、上游代理、自动时区语言）
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-common.sh
. mac/lib-common.sh

first_run_default
ensure_docker

echo "【一机多开：创建全新隔离实例】"
read -r -p "请输入新实例名称（仅小写字母/数字/连字符，例如 work 或 acc2）：" name
[ -n "$name" ] || fail "未输入实例名称"

new_instance "$name"
start_instance "$name"

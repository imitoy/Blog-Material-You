#!/usr/bin/env bash
#
# build-fonts.sh — 生成站点自托管的 Maple Mono 子集（woff2）。
#
#   bash scripts/build-fonts.sh
#
# 产物（都在 blog/public/fonts/，浏览器按需下载）：
#   maple-mono-nf-latin.woff2     拉丁 + 标点 + 箭头/制表/几何/盲文，约 45 KB
#   maple-mono-nf-cn-cjk.woff2    GB2312 全集（7445 汉字）+ 全角标点，约 1.7 MB
#
# 为什么要拆两份：代码块里绝大多数页面只用到拉丁字符，45 KB 那份先到先显示；
# root.css 的 @font-face 用 unicode-range 声明中文那份的覆盖范围，浏览器只
# 在页面上真的出现汉字时才去取 1.7 MB —— 不需要任何 JavaScript。
#
# 依赖：fonttools（pyftsubset）与 brotli
#   python3 -m pip install --user fonttools brotli
#
# 字体来源：Maple Mono NF CN（SIL OFL 1.1），
#   https://github.com/subframe7536/maple-font
#
# 源文件不写死路径，按顺序解析：
#   1. MAPLE_TTF=/path/to/MapleMono-NF-CN-Regular.ttf（显式指定，优先）
#   2. fontconfig 里已安装的 "Maple Mono NF CN" 常规体（fc-match）
# 两者都没有就报错退出，并提示从哪里下载。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/blog/public/fonts"
PYFTSUBSET=${PYFTSUBSET:-pyftsubset}

# --- 依赖检查：任何一个缺失都在动手前失败，不留半成品 ---------------------
fail() { echo "[fonts] $*" >&2; exit 1; }

command -v python3 >/dev/null 2>&1 \
  || fail "缺少 python3：子集化脚本用 Python 生成 GB2312 字表。"

if ! command -v "$PYFTSUBSET" >/dev/null 2>&1; then
  fail "缺少 pyftsubset（fonttools）：python3 -m pip install --user fonttools brotli"
fi

# pyftsubset 输出 woff2 需要 brotli；模块缺失时它会跑到一半才报错，先自检掉。
python3 -c 'import brotli' 2>/dev/null \
  || fail "缺少 Python 的 brotli 模块（woff2 压缩必需）：python3 -m pip install --user brotli"

# --- 源字体：显式变量 > fontconfig > 报错 ----------------------------------
if [ -n "${MAPLE_TTF:-}" ]; then
  SRC=$MAPLE_TTF
else
  SRC=$(fc-match -f '%{file}' 'Maple Mono NF CN:style=Regular' 2>/dev/null || true)
  if [ -z "$SRC" ] || [ ! -f "$SRC" ]; then
    fail "找不到源字体。请下载 Maple Mono NF CN 后设置：
  MAPLE_TTF=/path/to/MapleMono-NF-CN-Regular.ttf bash scripts/build-fonts.sh
  上游：https://github.com/subframe7536/maple-font/releases"
  fi
fi

# 代码里会出现的非汉字字符：ASCII、Latin-1、通用标点、货币、类字母符号、
# 箭头、数学运算符、制表符与方块、几何图形、盲文（进度条之类）。
LATIN_RANGES="U+0020-007E,U+00A0-00FF,U+2000-206F,U+20A0-20BF,U+2100-214F,U+2190-21FF,U+2200-22FF,U+2500-257F,U+25A0-25FF,U+2600-27BF,U+2800-28FF"
# 汉字之外还要全角标点（《》，。：等）和 CJK 标点（、。「」等）。
CJK_PUNCT="U+3000-303F,U+FF00-FFEF"

[ -f "$SRC" ] || fail "字体文件不存在：$SRC"
echo "[fonts] 源字体：$SRC"

mkdir -p "$OUT"
CHARS=$(mktemp)
trap 'rm -f "$CHARS"' EXIT

# GB2312 全集：把两字节编码逐段解码，得到 7445 个汉字（含次常用字）。
python3 - "$CHARS" <<'PY'
import sys

chars = set()
for high in range(0xA1, 0xF8):
    for low in range(0xA1, 0xFF):
        try:
            decoded = bytes([high, low]).decode("gb2312")
        except UnicodeDecodeError:
            continue
        if len(decoded) == 1:
            chars.add(decoded)
open(sys.argv[1], "w", encoding="utf-8").write("".join(sorted(chars)))
print(f"[fonts] GB2312 汉字：{len(chars)}")
PY

# --layout-features='*' 保留连字（calt 等），否则 Maple Mono 的 ->、!= 等
# 编程连字会消失。--drop-tables+=meta 只是去掉一个用不上的元数据表。
"$PYFTSUBSET" "$SRC" \
  --unicodes="$LATIN_RANGES" \
  --layout-features='*' --drop-tables+=meta \
  --flavor=woff2 \
  --output-file="$OUT/maple-mono-nf-latin.woff2"

"$PYFTSUBSET" "$SRC" \
  --text-file="$CHARS" \
  --unicodes="$CJK_PUNCT" \
  --layout-features='*' --drop-tables+=meta \
  --flavor=woff2 \
  --output-file="$OUT/maple-mono-nf-cn-cjk.woff2"

echo "[fonts] 已生成："
ls -l "$OUT"/*.woff2 | awk '{printf "  %-34s %s bytes\n", $NF, $5}'

# 体积回归校验：子集范围被误改（比如把整份 CJK 塞进 latin）时这里会报警，
# 而不是等用户在国外网络上下 1.7 MB 的“latin”。
#
# 允许 ±2% 的偏差：woff2 的字节数还取决于 fonttools/brotli 的版本（同一份 TTF、
# 同一份 unicode 范围，不同版本能差几十字节）。仓库里的基准值是在 fonttools
# 4.69 下生成的，换个版本重新构建不必让 CI 变红。
EXPECT_LATIN=45952
EXPECT_CJK=1714716
TOLERANCE_PCT=2
check_size() {
  actual=$(wc -c < "$1")
  delta=$(( actual - $2 ))
  abs=${delta#-}
  limit=$(( $2 * TOLERANCE_PCT / 100 ))
  if [ "$abs" -gt "$limit" ]; then
    echo "[fonts] 体积异常：$(basename "$1") 为 $actual B，基线 $2 B（偏差超过 ${TOLERANCE_PCT}%）。" >&2
    echo "[fonts] 子集范围多半被改动了；若是有意为之，请更新本脚本的基线、README 与 root.css 的 unicode-range。" >&2
    return 1
  fi
  echo "[fonts] $(basename "$1")：$actual B（基线 $2 B，差 ${delta} B，在 ${TOLERANCE_PCT}% 内）。"
}
check_size "$OUT/maple-mono-nf-latin.woff2" "$EXPECT_LATIN"
check_size "$OUT/maple-mono-nf-cn-cjk.woff2" "$EXPECT_CJK"

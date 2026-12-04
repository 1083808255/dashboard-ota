#!/usr/bin/env bash
# GitHub Actions 用：抓取 4 个呼号库并合并
#   1. radioid 全球库 user.csv（17MB，含境外全部 ID/呼号/地址）
#   2. radiowo user.csv（86 段中文地址）
#   3. ESI/ytqkl stripped.zip（46 段中文地址）
#   4. BH4GYL DM9100 导出（Gitee，文件名含日期，自动取最新）
# 输出：
#   out/ids-full.csv  全量库：四库并集，按 ID 去重，优先级 BH4GYL > ESI > radiowo > 全球
#   out/ids-7628.csv  精简库：只保留 46/86/454/455 开头（含港澳台）
#   out/dashboard_ids.cache  全球 ID<TAB>呼号 缓存（供设备直接查询）
#   out/ids.json      清单：条数/大小/sha256/源文件日期
set -euo pipefail

WORK="${WORK:-$(pwd)}"
SRC="$WORK/src"
OUT="$WORK/out"
mkdir -p "$SRC" "$OUT"
UA="ids-merge/1.0 (+https://github.com/1083808255/dashboard-ota)"

fetch() {
	curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 20 -A "$UA" -o "$2" "$1"
}

echo "== 下载全球库 =="
fetch "https://database.radioid.net/static/user.csv" "$SRC/global.csv"

echo "== 下载 radiowo =="
fetch "https://www.radiowo.com/id_library/user.csv" "$SRC/radiowo.csv"

echo "== 下载 ESI =="
fetch "https://gitee.com/ytqkl/mmdvm-CNcontact/raw/main/stripped.zip" "$SRC/esi.zip"
unzip -p "$SRC/esi.zip" stripped.csv > "$SRC/esi.csv"

echo "== 查询 BH4GYL 最新文件 =="
latest=$(curl -fsSL --retry 3 --connect-timeout 20 -A "$UA" \
	"https://gitee.com/api/v5/repos/xyinmaster/mmdvm-openwrt-ota/git/trees/main" \
	| grep -o '"path":"[^"]*"' | sed 's/^"path":"//; s/"$//' \
	| grep -E '^Contacts_HONGKAIDE_DM9100_By_BH4GYL_[0-9_]+\.csv$' \
	| sort | tail -n 1) || true
if [ -z "$latest" ]; then
	echo "未找到 BH4GYL 的 Contacts csv" >&2
	exit 1
fi
echo "最新: $latest"
fetch "https://gitee.com/xyinmaster/mmdvm-openwrt-ota/raw/main/$latest" "$SRC/bh4gyl.csv"

echo "== 转码 =="
iconv -f GB18030 -t UTF-8 "$SRC/esi.csv" > "$SRC/esi.utf8.csv"
iconv -f GB18030 -t UTF-8 "$SRC/bh4gyl.csv" > "$SRC/bh4gyl.utf8.csv"

# 统一成 7 列：RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY
# BH4GYL 源：序号,别名,呼叫类型,对讲机ID,呼叫提示,呼号,城市,省份,国家,备注
echo "== 整理 BH4GYL =="
awk -F, '
NR == 1 { next }
{
	id = $4; gsub(/[ \t\r]/, "", id);
	if (id == "") next;
	name = $2; cs = $6; city = $7; prov = $8; ctry = $9;
	gsub(/^[ \t\r]+|[ \t\r]+$/, "", name);
	gsub(/^[ \t\r]+|[ \t\r]+$/, "", cs);
	gsub(/^[ \t\r]+|[ \t\r]+$/, "", city);
	gsub(/^[ \t\r]+|[ \t\r]+$/, "", prov);
	gsub(/^[ \t\r]+|[ \t\r]+$/, "", ctry);
	if (city == "") city = prov;
	print id "," cs "," name "," "" "," city "," prov "," ctry;
}' "$SRC/bh4gyl.utf8.csv" > "$SRC/bh4gyl.7.csv"

# 其余三库本身是 7 列，去掉表头、清理 CR、补齐空列
echo "== 整理 7 列库 =="
norm7() {
	awk -F, 'NR == 1 { next } {
		for (i = 1; i <= NF; i++) gsub(/\r/, "", $i);
		if ($1 == "") next;
		print $1 "," $2 "," $3 "," $4 "," $5 "," $6 "," $7;
	}' "$1"
}
norm7 "$SRC/esi.utf8.csv" > "$SRC/esi.7.csv"
norm7 "$SRC/radiowo.csv" > "$SRC/radiowo.7.csv"
norm7 "$SRC/global.csv" > "$SRC/global.7.csv"

echo "== 合并中文库（46/86/454/455/100，优先级 BH4GYL > ESI > radiowo） =="
# 注意：ESI 的 stripped.csv 现已包含全球条目，中文库必须按前缀过滤，不能整库并入
{
	echo "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY"
	cat "$SRC/bh4gyl.7.csv" "$SRC/esi.7.csv" "$SRC/radiowo.7.csv" \
		| awk -F, '$1 ~ /^(46|86|454|455|100)/ && !seen[$1]++ { print }'
} > "$OUT/ids-cn.csv"

echo "== 全球库（radioid 全量，原样 7 列） =="
{
	echo "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY"
	cat "$SRC/global.7.csv"
} > "$OUT/ids-world.csv"

echo "== 7628 精简库（46/86/454/455 的 ID<TAB>呼号，含港澳台，供硬件屏和窄带宽设备） =="
awk -F, 'NR > 1 && $1 ~ /^(46|86|454|455)/ { print $1 "\t" $2 }' "$OUT/ids-cn.csv" > "$OUT/ids-7628.lite"

echo "== 全球 ID→呼号缓存（设备端直接查询，替代本地 awk 转换） =="
awk -F, 'NR > 1 && $1 != "" && $2 != "" { print $1 "\t" $2 }' "$OUT/ids-world.csv" > "$OUT/dashboard_ids.cache"

# 数量校验：防止源站改版/返回错误页导致空库
cn_lines=$(wc -l < "$OUT/ids-cn.csv")
world_lines=$(wc -l < "$OUT/ids-world.csv")
lite_lines=$(wc -l < "$OUT/ids-7628.lite")
cache_lines=$(wc -l < "$OUT/dashboard_ids.cache")
if [ "$world_lines" -lt 100000 ] || [ "$cn_lines" -lt 10000 ] || [ "$lite_lines" -lt 10000 ] || [ "$cache_lines" -lt 100000 ]; then
	echo "合并结果异常：cn=$cn_lines world=$world_lines lite=$lite_lines cache=$cache_lines" >&2
	exit 1
fi

echo "== 生成清单 =="
VERSION=$(date -u +%Y-%m-%dT%H:%M:%SZ)
CN_BYTES=$(wc -c < "$OUT/ids-cn.csv")
WORLD_BYTES=$(wc -c < "$OUT/ids-world.csv")
LITE_BYTES=$(wc -c < "$OUT/ids-7628.lite")
CACHE_BYTES=$(wc -c < "$OUT/dashboard_ids.cache")
CN_SHA=$(sha256sum "$OUT/ids-cn.csv" | awk '{print $1}')
WORLD_SHA=$(sha256sum "$OUT/ids-world.csv" | awk '{print $1}')
LITE_SHA=$(sha256sum "$OUT/ids-7628.lite" | awk '{print $1}')
CACHE_SHA=$(sha256sum "$OUT/dashboard_ids.cache" | awk '{print $1}')
cat > "$OUT/ids.json" <<EOF
{
  "version": "$VERSION",
  "bh4gyl": "$latest",
  "cn": { "file": "ids-cn.csv", "lines": $cn_lines, "bytes": $CN_BYTES, "sha256": "$CN_SHA" },
  "world": { "file": "ids-world.csv", "lines": $world_lines, "bytes": $WORLD_BYTES, "sha256": "$WORLD_SHA" },
  "lite": { "file": "ids-7628.lite", "lines": $lite_lines, "bytes": $LITE_BYTES, "sha256": "$LITE_SHA" },
  "cache": { "file": "dashboard_ids.cache", "lines": $cache_lines, "bytes": $CACHE_BYTES, "sha256": "$CACHE_SHA" },
  "sources": {
    "radioid": "https://database.radioid.net/static/user.csv",
    "radiowo": "https://www.radiowo.com/id_library/user.csv",
    "esi": "https://gitee.com/ytqkl/mmdvm-CNcontact/raw/main/stripped.zip",
    "bh4gyl": "https://gitee.com/xyinmaster/mmdvm-openwrt-ota"
  }
}
EOF

echo "完成：cn=$((cn_lines - 1)) 条 / $CN_BYTES 字节，world=$((world_lines - 1)) 条 / $WORLD_BYTES 字节，lite=$lite_lines 条 / $LITE_BYTES 字节，cache=$cache_lines 条 / $CACHE_BYTES 字节"
echo "中文库 sha256: $CN_SHA"
echo "全球库 sha256: $WORLD_SHA"
echo "7628 库 sha256: $LITE_SHA"
echo "全球缓存 sha256: $CACHE_SHA"
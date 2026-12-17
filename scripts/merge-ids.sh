#!/usr/bin/env bash
# GitHub Actions 用：抓取 4 个呼号库并合并
#   1. radioid 全球库 user.csv（17MB，含境外全部 ID/呼号/地址）
#   2. radiowo user.csv（86 段中文地址）
#   3. ESI/ytqkl stripped.zip（46 段中文地址）
#   4. BH4GYL DM9100 导出（Gitee，文件名含日期，自动取最新）
# 输出（只生成三个库文件 + 一个清单）：
#   out/ids-cn.csv  中文库：46/86/454/455/100 并集，按 ID 去重，优先级 BH4GYL > ESI > radiowo（x86/7628 共用）
#   out/ids-world.csv  全球库 7 列（含境外地址，x86 使用）
#   out/dashboard_ids.cache  全球 ID<TAB>呼号（7628 使用）
#   out/dashboard_ids_by_call  全球 呼号<TAB>ID，按呼号字节序排序（7628 反查用）
#   out/ids.json      清单：条数/大小/sha256/源文件日期（非库文件）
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
	# DM9100 导出里缺失省份写成 "None"，当成空值，避免界面显示 None xxx
	if (prov == "None") prov = "";
	if (ctry == "None") ctry = "";
	if (city == "") city = prov;
	print id "," cs "," name "," "" "," city "," prov "," ctry;
}' "$SRC/bh4gyl.utf8.csv" > "$SRC/bh4gyl.7.csv"

# radiowo 源：RADIO_ID,CALLSIGN,NAME,CITY,STATE,COUNTRY,REMARKS
# 与标准 7 列的前 6 列位置不同，必须重排，否则界面会把国家当成省份
echo "== 整理 radiowo =="
awk -F, '
NR == 1 { next }
{
	for (i = 1; i <= NF; i++) gsub(/\r/, "", $i);
	sub(/^[ \t]+/, "", $3); sub(/[ \t]+$/, "", $3);
	if ($1 == "") next;
	print $1 "," $2 "," $3 "," "" "," $4 "," $5 "," $6;
}' "$SRC/radiowo.csv" > "$SRC/radiowo.7.csv"

# ESI / 全球库本身是标准 7 列，去掉表头、清理 CR、补齐空列
echo "== 整理 7 列库 =="
norm7() {
	awk -F, 'NR == 1 { next } {
		for (i = 1; i <= NF; i++) gsub(/\r/, "", $i);
		if ($1 == "") next;
		print $1 "," $2 "," $3 "," $4 "," $5 "," $6 "," $7;
	}' "$1"
}
norm7 "$SRC/esi.utf8.csv" > "$SRC/esi.7.csv"
norm7 "$SRC/global.csv" > "$SRC/global.7.csv"

echo "== 合并中文库（46/86/454/455/100，优先级 BH4GYL > ESI > radiowo） =="
# 注意：ESI 的 stripped.csv 现已包含全球条目，中文库必须按前缀过滤，不能整库并入
# 必须按 RADIO_ID 数值升序输出：设备端（MMDVMHost / NextionDriver / 仪表盘）
# 都对 ids-cn.csv 做二分查找，顺序不对会退化成线性扫描（单核上一次查询十几秒）。
# 表头单独保留在最前面，sort 只处理数据行。
{
	echo "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY"
	cat "$SRC/bh4gyl.7.csv" "$SRC/esi.7.csv" "$SRC/radiowo.7.csv" \
		| awk -F, '$1 ~ /^(46|86|454|455|100)/ && !seen[$1]++ { print }' \
		| LC_ALL=C sort -t, -k1,1n
} > "$OUT/ids-cn.csv"

echo "== 全球库（radioid 全量，7 列，按 RADIO_ID 升序） =="
# 7628 也用这一份（替代原来的 dashboard_ids.cache）：设备端三程序都对它做二分查找，
# 必须按 RADIO_ID 数值升序，否则会静默退化成线性扫描。上游 radioid 目前是升序的，
# 但不能依赖它——源站换导出方式就会退化，所以这里强制重排。
{
	echo "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY"
	cat "$SRC/global.7.csv" \
		| awk -F, '$1 ~ /^[0-9]+$/ && !seen[$1]++ { print }' \
		| LC_ALL=C sort -t, -k1,1n
} > "$OUT/ids-world.csv"

echo "== 全球 ID→呼号缓存（设备端直接查询） =="
# 与中文库同理：设备端对 dashboard_ids.cache 也做二分，必须按 RADIO_ID 数值升序。
# 上游 radioid 目前是升序的，但不能依赖它——源站换导出方式就会静默退化。
# 默认分隔符把 TAB 当空白，-k1,1n 取第一字段数值排序即可。
awk -F, 'NR > 1 && $1 != "" && $2 != "" { print $1 "\t" $2 }' "$OUT/ids-world.csv" \
	| LC_ALL=C sort -k1,1n > "$OUT/dashboard_ids.cache"

# 呼号→ID 反查索引：设备端 idFor() 需要「呼号找 ID」，但 cache 是按 ID 排序的，
# 呼号列完全乱序，只能整库 awk 扫描（7628 单核 10 秒，占满 CPU 且接口超时）。
# 这里额外出一份按呼号字节序排序的文件，设备端用二分查找，单次毫秒级。
# 排序规则必须与设备端比较函数一致：LC_ALL=C（纯字节序），呼号升序，同呼号按 ID 数值升序，
# 二分命中第一个即最小 ID。
echo "== 呼号→ID 索引（按呼号排序，设备端二分） =="
LC_ALL=C awk -F, 'NR > 1 && $1 != "" && $2 != "" { print $2 "\t" $1 }' "$OUT/ids-world.csv" \
	| LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k2,2n > "$OUT/dashboard_ids_by_call"

# 有序性校验：设备端三个程序都对这两个库做二分查找，顺序错了不会报错、
# 只会静默退化成线性扫描（查询从毫秒变成十几秒），必须在发布前拦住。
# 只比较数据行的 RADIO_ID 是否升序：首列非纯数字的行（表头）自动跳过，
# 不能写成 NR==1 无条件跳过——dashboard_ids.cache 没有表头，首行也是数据。
check_sorted() {
	local f=$1 sep=$2 bad
	bad=$(awk -F"$sep" '
		$1 !~ /^[0-9]+$/ { next }
		prev != "" && $1 + 0 < prev { print NR ": " prev " -> " $1; exit }
		{ prev = $1 + 0 }
	' "$f")
	if [ -n "$bad" ]; then
		echo "$f 未按 RADIO_ID 升序：$bad" >&2
		exit 1
	fi
	echo "有序性校验通过：$f"
}
check_sorted "$OUT/ids-cn.csv" ","
check_sorted "$OUT/ids-world.csv" ","
check_sorted "$OUT/dashboard_ids.cache" "$(printf '\t')"

# 数量校验：防止源站改版/返回错误页导致空库
cn_lines=$(wc -l < "$OUT/ids-cn.csv")
world_lines=$(wc -l < "$OUT/ids-world.csv")
cache_lines=$(wc -l < "$OUT/dashboard_ids.cache")
bycall_lines=$(wc -l < "$OUT/dashboard_ids_by_call")
if [ "$world_lines" -lt 100000 ] || [ "$cn_lines" -lt 10000 ] || [ "$cache_lines" -lt 100000 ] || [ "$bycall_lines" -lt 100000 ]; then
	echo "合并结果异常：cn=$cn_lines world=$world_lines cache=$cache_lines bycall=$bycall_lines" >&2
	exit 1
fi
# 索引必须与 cache 行数一致，否则说明排序或转义出错
if [ "$bycall_lines" -ne "$cache_lines" ]; then
	echo "索引行数不一致：cache=$cache_lines bycall=$bycall_lines" >&2
	exit 1
fi

echo "== 生成清单 =="
VERSION=$(date -u +%Y-%m-%dT%H:%M:%SZ)
CN_BYTES=$(wc -c < "$OUT/ids-cn.csv")
WORLD_BYTES=$(wc -c < "$OUT/ids-world.csv")
CACHE_BYTES=$(wc -c < "$OUT/dashboard_ids.cache")
BYCALL_BYTES=$(wc -c < "$OUT/dashboard_ids_by_call")
CN_SHA=$(sha256sum "$OUT/ids-cn.csv" | awk '{print $1}')
WORLD_SHA=$(sha256sum "$OUT/ids-world.csv" | awk '{print $1}')
CACHE_SHA=$(sha256sum "$OUT/dashboard_ids.cache" | awk '{print $1}')
BYCALL_SHA=$(sha256sum "$OUT/dashboard_ids_by_call" | awk '{print $1}')
cat > "$OUT/ids.json" <<EOF
{
  "version": "$VERSION",
  "bh4gyl": "$latest",
  "cn": { "file": "ids-cn.csv", "lines": $cn_lines, "bytes": $CN_BYTES, "sha256": "$CN_SHA" },
  "world": { "file": "ids-world.csv", "lines": $world_lines, "bytes": $WORLD_BYTES, "sha256": "$WORLD_SHA" },
  "cache": { "file": "dashboard_ids.cache", "lines": $cache_lines, "bytes": $CACHE_BYTES, "sha256": "$CACHE_SHA" },
  "bycall": { "file": "dashboard_ids_by_call", "lines": $bycall_lines, "bytes": $BYCALL_BYTES, "sha256": "$BYCALL_SHA" },
  "sources": {
    "radioid": "https://database.radioid.net/static/user.csv",
    "radiowo": "https://www.radiowo.com/id_library/user.csv",
    "esi": "https://gitee.com/ytqkl/mmdvm-CNcontact/raw/main/stripped.zip",
    "bh4gyl": "https://gitee.com/xyinmaster/mmdvm-openwrt-ota"
  }
}
EOF

echo "完成：cn=$((cn_lines - 1)) 条 / $CN_BYTES 字节，world=$((world_lines - 1)) 条 / $WORLD_BYTES 字节，cache=$cache_lines 条 / $CACHE_BYTES 字节，bycall=$bycall_lines 条 / $BYCALL_BYTES 字节"
echo "中文库 sha256: $CN_SHA"
echo "全球库 sha256: $WORLD_SHA"
echo "全球缓存 sha256: $CACHE_SHA"
echo "呼号索引 sha256: $BYCALL_SHA"
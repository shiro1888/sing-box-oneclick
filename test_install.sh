#!/usr/bin/env bash
# 在本机校验 install.sh：语法 + 渲染逻辑(真实生成配置后用 JSON/YAML 解析)
# 注: 用 Windows python 验证时强制 UTF-8(PYTHONUTF8), 否则写 🚀 会触发 gbk 编码错误;
#     Linux VPS 上是 UTF-8 locale, 无此问题。
cd "$(dirname "$0")" || exit 1
# MSYS2_ENV_CONV_EXCL: 阻止 Git Bash 把 /cf-abc 这种斜杠开头的环境变量值转成 Windows 路径
# (纯 Windows 测试环境问题; Linux VPS 上不存在路径转换)
if [ -n "${PYTHON:-}" ]; then
  PYTHON_BIN="$(command -v "$PYTHON" 2>/dev/null || true)"
else
  PYTHON_BIN="$(command -v python 2>/dev/null || command -v python3 2>/dev/null || true)"
fi
[ -n "$PYTHON_BIN" ] || { echo "FAIL  未找到 python/python3"; exit 1; }
export PYTHON="$PYTHON_BIN" PYTHONUTF8=1 PYTHONIOENCODING=utf-8 MSYS2_ENV_CONV_EXCL='CF_WS_PATH;WARP_ADDR_V4;WARP_ADDR_V6;PANEL_PATH;PANEL_LOGIN'
python() { "$PYTHON_BIN" "$@"; }
fail=0
TMP="${TMPDIR:-/tmp}"
# Git Bash 的 tar 会把 C:/... 当成远程主机；备份/恢复测试改用 POSIX 路径。
if command -v cygpath >/dev/null 2>&1; then TPOSIX="$(cygpath -u "$TMP")"; else TPOSIX="$TMP"; fi

# 公共测试参数(导出, 供子shell source 后复用; SB_ACTIVE_WAIT=0 避免单测反复 sleep 1s, 延迟崩溃专测会显式覆写为 1)
export SB_DIR="$TMP/sbtest" HY2_PORT=443 ANYTLS_PORT=4434 \
  HY2_PASSWORD=pw1 ANYTLS_PASSWORD=pw2 \
  TLS_SNI=www.bing.com PUBLIC_IP=1.2.3.4 LIMIT_GB=200 \
  SS_PORT=4435 SS_METHOD=2022-blake3-aes-128-gcm SS_PASSWORD=MTIzNDU2Nzg5MGFiY2RlZg== \
  SB_ACTIVE_WAIT=0

# 在干净子shell里 source 脚本(guard 阻止 main 运行)并调用一个渲染函数
render() { PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; '"$1"; }

echo "=== 1) bash -n 语法检查 ==="
if bash -n install.sh; then echo "PASS  bash -n install.sh"; else echo "FAIL  bash -n"; fail=1; fi

echo
echo "=== 2) shellcheck(若安装) ==="
if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck -S warning install.sh; then echo "PASS  shellcheck 无 warning+"; else echo "NOTE  shellcheck 有提示(见上)"; fi
else echo "skip  (未安装 shellcheck)"; fi

echo
echo "=== 3) 渲染 sing-box config ==="
CFG3="$(ANYTLS_OK=1 render render_singbox_config)"
if printf '%s' "$CFG3" | python -c "import json,sys;d=json.load(sys.stdin);assert [i['tag'] for i in d['inbounds']]==['hy2-in','anytls-in','ss-in']" 2>"$TMP/e"; then
  echo "PASS  3入站 JSON 合法且顺序正确(HY2/AnyTLS/SS)"; else echo "FAIL  config3"; cat "$TMP/e"; fail=1; fi

CFG2="$(ANYTLS_OK=0 render render_singbox_config)"
if printf '%s' "$CFG2" | python -c "import json,sys;d=json.load(sys.stdin);assert [i['tag'] for i in d['inbounds']]==['hy2-in','ss-in']" 2>"$TMP/e"; then
  echo "PASS  跳过anytls=2入站 仍是合法 JSON(含 ss-in)"; else echo "FAIL  config2"; cat "$TMP/e"; fail=1; fi

if printf '%s' "$CFG3" | python -c "import json,sys;s=[i for i in json.load(sys.stdin)['inbounds'] if i['tag']=='ss-in'][0];assert s['type']=='shadowsocks';assert s['method']=='2022-blake3-aes-128-gcm';assert s['password']" 2>"$TMP/e"; then
  echo "PASS  ss-in 入站方法/密码正确"; else echo "FAIL  ss-in"; cat "$TMP/e"; fail=1; fi

if printf '%s' "$CFG3" | python -c "import json,sys;h=[i for i in json.load(sys.stdin)['inbounds'] if i['tag']=='hy2-in'][0];assert h['listen_port']==443;assert h['tls']['enabled'] is True" 2>"$TMP/e"; then
  echo "PASS  HY2 固定 UDP 443 且启用 TLS"; else echo "FAIL  hy2-443"; cat "$TMP/e"; fail=1; fi
if printf '%s' "$CFG3" | python -c "import json,sys;h=[i for i in json.load(sys.stdin)['inbounds'] if i['tag']=='hy2-in'][0];assert 'up_mbps' not in h and 'down_mbps' not in h" 2>"$TMP/e"; then
  echo "PASS  HY2 不写 up_mbps/down_mbps(自动拥塞控制)"; else echo "FAIL  hy2-bw-default"; cat "$TMP/e"; fail=1; fi
if printf '%s' "$CFG3" | python -c "import json,sys;d=json.load(sys.stdin);assert not any('vless' in i.get('type','') for i in d['inbounds'])" 2>"$TMP/e"; then
  echo "PASS  配置里没有 VLESS 入站(VLESS/Reality 已退休)"; else echo "FAIL  vless-residual"; cat "$TMP/e"; fail=1; fi
# 路由: 默认禁BT+拦广告
if printf '%s' "$CFG3" | python -c "import json,sys;r=json.load(sys.stdin)['route'];assert any(x.get('protocol')=='bittorrent' and x.get('action')=='reject' for x in r['rules']);assert any('geosite-ads' in (x.get('rule_set') or []) for x in r['rules']);assert [s['tag'] for s in r['rule_set']]==['geosite-ads'];assert r['final']=='direct'" 2>"$TMP/e"; then
  echo "PASS  路由含 禁BT + 拦广告 rule_set + final direct"; else echo "FAIL  route"; cat "$TMP/e"; fail=1; fi
CFGNR="$(ANYTLS_OK=1 ENABLE_BLOCK_BT=0 ENABLE_BLOCK_ADS=0 render render_singbox_config)"
if printf '%s' "$CFGNR" | python -c "import json,sys;assert 'route' not in json.load(sys.stdin)" 2>"$TMP/e"; then
  echo "PASS  关闭 BT/ads 后无 route 段(仍合法 JSON)"; else echo "FAIL  route off"; cat "$TMP/e"; fail=1; fi

echo
echo "=== 4) 渲染 Clash 订阅 ==="
ANYTLS_OK=1 DOMAIN="" render render_subscription_yaml > "$TMP/sub.yaml"
if python - "$TMP/sub.yaml" <<'PYV' 2>"$TMP/e"
import yaml,sys
d=yaml.safe_load(open(sys.argv[1],encoding='utf-8'))
assert d['allow-lan'] is False
names=[p['name'] for p in d['proxies']]
assert names==['Hysteria2','AnyTLS','SS2022'], names
g=d['proxy-groups'][0]
assert g['type']=='select'
assert all(x in names for x in g['proxies']), g['proxies']
assert d['rules'][-1].startswith('MATCH,'), d['rules'][-1]
assert d['rules']==[
    'RULE-SET,meta-private-domain,DIRECT',
    'RULE-SET,meta-private-ip,DIRECT,no-resolve',
    'RULE-SET,meta-ads,REJECT',
    'RULE-SET,meta-google,🚀 节点选择',
    'RULE-SET,meta-cn-domain,DIRECT',
    'RULE-SET,meta-cn-ip,DIRECT,no-resolve',
    'MATCH,🚀 节点选择',
], d['rules']
assert list(d['rule-providers'])==['meta-private-domain','meta-private-ip','meta-ads','meta-google','meta-cn-domain','meta-cn-ip']
assert all(p['format']=='mrs' and p['interval']==86400 and p['proxy']=='🚀 节点选择' for p in d['rule-providers'].values())
assert d['dns']['fallback']==[]
assert d['dns']['default-nameserver']==['223.5.5.5','119.29.29.29']
assert 'https://doh.pub/dns-query' in d['dns']['proxy-server-nameserver']
assert d['dns']['nameserver-policy']['geosite:category-ads-all']=='rcode://success'
assert not any(r.startswith(('GEOSITE,','GEOIP,','DOMAIN-SUFFIX,google')) for r in d['rules'])
assert d['proxies'][0]['server']=='1.2.3.4'
v=[p for p in d['proxies'] if p['name']=='Hysteria2'][0]
assert v['port']==443 and 'up' not in v and 'down' not in v
ss=[p for p in d['proxies'] if p['name']=='SS2022'][0]
assert ss['type']=='ss' and ss['cipher']=='2022-blake3-aes-128-gcm' and ss['udp'] is True
PYV
then echo "PASS  订阅YAML(含anytls/IP) 合法+节点名/组/规则一致"; else echo "FAIL  subA"; cat "$TMP/e"; fail=1; fi

ANYTLS_OK=0 DOMAIN=node.example.com render render_subscription_yaml > "$TMP/sub2.yaml"
if python - "$TMP/sub2.yaml" <<'PYV' 2>"$TMP/e"
import yaml,sys
d=yaml.safe_load(open(sys.argv[1],encoding='utf-8'))
assert [p['name'] for p in d['proxies']]==['Hysteria2','SS2022']
assert d['proxies'][0]['server']=='1.2.3.4'
assert not any('node.example.com' in r for r in d['rules'])
assert len(d['rules'])==7
PYV
then echo "PASS  订阅YAML(跳anytls+域名作节点地址) 合法"; else echo "FAIL  subB"; cat "$TMP/e"; fail=1; fi

echo
echo "=== 4b) 旧状态迁移: VLESS/Reality/CF/HY2 进阶参数不再进入新配置 ==="
# 旧 secrets/env 带 VLESS/Reality/HY2 带宽/端口跳跃键时, 必须能正常读取且不报"未识别键";
# 新订阅/配置里不能复活任何已下线节点或参数。
MIG="$TMP/migrate"; rm -rf "$MIG"; mkdir -p "$MIG"
cat >"$MIG/secrets" <<'E'
HY2_PASSWORD=pw1
ANYTLS_PASSWORD=pw2
VLESS_UUID=11111111-1111-1111-1111-111111111111
REALITY_PRIVATE_KEY=PRIVKEY
REALITY_PUBLIC_KEY=PUBKEY
REALITY_SHORT_ID=abcdef0123456789
SUB_PATH=/sub.yaml
SUB_B64_PATH=/sub.txt
PANEL_PATH=/panel.html
SS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="
OBFS_PASSWORD=obfs123
E
cat >"$MIG/env" <<'E'
LIMIT_GB=200
EXPIRE_AT=""
INTERFACE=eth0
COUNT_MODE=tx
SUB_HOST="1.2.3.4"
PUBLIC_IP="1.2.3.4"
DOMAIN=""
AIRPORT_NAME="US-01"
NODE_ADDR="1.2.3.4"
HY2_PORT=4433
ANYTLS_PORT=4434
VLESS_PORT=443
SS_PORT=4435
SS_METHOD=2022-blake3-aes-128-gcm
REALITY_SNI=www.bing.com
TLS_SNI=www.bing.com
HY2_HOP_RANGE=20000-50000
HY2_UP=50
HY2_DOWN=200
HY2_UP_MBPS=80
HY2_DOWN_MBPS=160
ENABLE_BLOCK_BT=1
ENABLE_BLOCK_ADS=1
ENABLE_HY2=1
ENABLE_OBFS=1
SS_UDP=1
E
out=$(MIG="$MIG" PYTHON="$PYTHON_BIN" bash -c 'set -euo pipefail; source ./install.sh >/dev/null 2>&1
  SECRETS="$MIG/secrets"; ENVFILE="$MIG/env"; load_secrets; load_node_env
  render_singbox_config >/dev/null && render_subscription_yaml >/dev/null && render_share_links >/dev/null
  echo "HY2_PORT=$HY2_PORT ANYTLS_PORT=$ANYTLS_PORT VLESS_PORT=${VLESS_PORT:-} HOP=${HY2_HOP_RANGE:-} UP=${HY2_UP_MBPS:-}"' 2>&1)
if [ "$out" = "HY2_PORT=4433 ANYTLS_PORT=4434 VLESS_PORT= HOP= UP=" ]; then
  echo "PASS  旧 env 可读且 VLESS/HY2 进阶参数读取后丢弃"
else echo "FAIL  旧状态迁移失败: $out"; fail=1; fi
SUBM="$(MIG="$MIG" PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SECRETS="$MIG/secrets"; ENVFILE="$MIG/env"; load_secrets; load_node_env; render_subscription_yaml')"
if printf '%s' "$SUBM" | grep -qE 'Vless|vless|reality|ports:|up:|down:'; then
  echo "FAIL  迁移后订阅仍出现 VLESS/Reality/端口跳跃/带宽参数"; fail=1
else echo "PASS  迁移后订阅只有 HY2/AnyTLS/SS(无旧参数残留)"; fi
# 显式传入已下线参数必须立刻失败, 不能"看起来生效实际没配"
if HY2_HOP_RANGE=20000-50000 PYTHON="$PYTHON_BIN" bash -c 'source ./install.sh' >/dev/null 2>&1; then
  echo "FAIL  HY2_HOP_RANGE 已下线却未报错"; fail=1
else echo "PASS  HY2_HOP_RANGE 显式传入被拒绝"; fi

echo
echo "=== 4c) 分享链接 render_share_links + 通用订阅 ==="
LINKS="$(ANYTLS_OK=1 render render_share_links)"
clink() { if printf '%s' "$LINKS" | grep -qE "$1"; then echo "PASS  含 $2"; else echo "FAIL  缺 $2"; fail=1; fi; }
clink '^hysteria2://.+@1\.2\.3\.4:443/\?insecure=1&sni=' 'hysteria2:// 链接(443)'
clink '^anytls://.+@1\.2\.3\.4:4434/\?insecure=1&sni=' 'anytls:// 链接'
clink '^ss://2022-blake3-aes-128-gcm:.+@1\.2\.3\.4:4435#' 'ss SIP022 链接(method:百分号密码)'
# SS 密码里的 base64 '==' 应被百分号编码成 %3D, 不能原样出现
if printf '%s' "$LINKS" | grep -q 'ss://.*=='; then echo "FAIL  ss 密码未百分号编码"; fail=1; else echo "PASS  ss 密码已百分号编码(无裸 ==)"; fi
if printf '%s' "$LINKS" | grep -qE 'vless://|CF-Vless'; then echo "FAIL  分享链接仍含 VLESS/CF"; fail=1; else echo "PASS  分享链接只有三协议(无 VLESS/CF)"; fi

B64="$(ANYTLS_OK=1 render render_share_links | base64 -w0)"
if printf '%s' "$B64" | base64 -d 2>/dev/null | grep -q '^hysteria2://'; then echo "PASS  base64 通用订阅可解码且含链接"; else echo "FAIL  base64 往返"; fail=1; fi

echo
echo "=== 4c2) 订阅地址校验 + 原子发布保护 ==="
if NODE_ADDR=';' render render_subscription_yaml >/dev/null 2>&1; then
  echo "FAIL  非法 NODE_ADDR 被写进订阅"; fail=1
else
  echo "PASS  非法 NODE_ADDR 在渲染前被拒绝"
fi

AT="$TMP/sub-atomic"; rm -rf "$AT"; mkdir -p "$AT/www"
printf 'old-yaml\n' > "$AT/www/sub.yaml"
printf 'old-b64\n' > "$AT/www/sub.txt"
printf 'old-panel\n' > "$AT/www/panel.html"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  WWW="'"$AT"'/www"; SUB_PATH=/sub.yaml; SUB_B64_PATH=/sub.txt; PANEL_PATH=/panel.html; PANEL_MAP="'"$AT"'/no-map"
  render_share_links(){ return 1; }
  write_subscription' >/dev/null 2>&1; then
  echo "FAIL  分享链接渲染失败却仍发布订阅"; fail=1
elif [ "$(cat "$AT/www/sub.yaml")" = old-yaml ] && [ "$(cat "$AT/www/sub.txt")" = old-b64 ] && [ "$(cat "$AT/www/panel.html")" = old-panel ]; then
  echo "PASS  后续产物失败时既有 YAML/Base64/看板均保持不变"
else
  echo "FAIL  渲染失败时已有静态文件被截断或部分覆盖"; fail=1
fi

if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  WWW="'"$AT"'/www"; SUB_PATH=/sub.yaml; SUB_B64_PATH=/sub.txt; PANEL_PATH=/panel.html; PANEL_MAP="'"$AT"'/no-map"
  write_subscription' >/dev/null 2>&1 \
  && grep -q 'server: 1.2.3.4' "$AT/www/sub.yaml" \
  && base64 -d "$AT/www/sub.txt" 2>/dev/null | grep -q '@1.2.3.4:' \
  && grep -q 'class="ncard"' "$AT/www/panel.html"; then
  echo "PASS  全部产物校验成功后原子发布"
else
  echo "FAIL  合法订阅未能通过校验并发布"; fail=1
fi

# 整组提交中途失败时，前面已替换的目标也必须恢复，不能留下半新半旧静态文件。
TX="$TMP/publish-tx"; rm -rf "$TX"; mkdir -p "$TX"; printf 'old-a\n' >"$TX/a"; printf 'old-b\n' >"$TX/b"; printf 'new-a\n' >"$TX/new-a"; printf 'new-b\n' >"$TX/new-b"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  TX="'"$TX"'"; real_mv="$(type -P mv)"; n=0
  mv(){ n=$((n+1)); [ "$n" -eq 2 ] && return 1; "$real_mv" "$@"; }
  publish_files_transaction "$TX/new-a" "$TX/a" "$TX/new-b" "$TX/b"' >/dev/null 2>&1; then
  echo "FAIL  文件组中途提交失败却返回成功"; fail=1
elif [ "$(cat "$TX/a")" = old-a ] && [ "$(cat "$TX/b")" = old-b ]; then
  echo "PASS  文件组中途提交失败时整组回滚"
else
  echo "FAIL  文件组失败后留下半提交状态"; ls -la "$TX"; fail=1
fi

echo
echo "=== 4d) set 改参数(env 更新 + 校验) ==="
SETD="$TMP/setd"; mkdir -p "$SETD"
cat > "$SETD/env" <<E
LIMIT_GB=200
EXPIRE_AT="2026-12-31 23:59:59 +0800"
INTERFACE=eth0
COUNT_MODE=rx+tx
SUB_HOST=1.2.3.4
PUBLIC_IP=1.2.3.4
E
: > "$SETD/secrets"
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SETD"'/env"; SECRETS="'"$SETD"'/secrets"; TRAFFIC_PY="'"$SETD"'/nope.py"; do_set LIMIT_GB=500 COUNT_MODE=tx' >/dev/null 2>&1
if grep -q '^LIMIT_GB=500$' "$SETD/env" && grep -q '^COUNT_MODE=tx$' "$SETD/env" && grep -q 'EXPIRE_AT=' "$SETD/env" && grep -q '^INTERFACE=eth0$' "$SETD/env"; then
  echo "PASS  set 更新 LIMIT_GB/COUNT_MODE 并保留其它键"; else echo "FAIL  set 更新"; cat "$SETD/env"; fail=1; fi
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SETD"'/env"; SECRETS="'"$SETD"'/secrets"; TRAFFIC_PY="'"$SETD"'/nope.py"; do_set COUNT_MODE=bogus' >/dev/null 2>&1; then
  echo "FAIL  set 应拒绝非法 COUNT_MODE"; fail=1
else
  grep -q '^COUNT_MODE=tx$' "$SETD/env" && echo "PASS  set 拒绝非法 COUNT_MODE 且不改 env" || { echo "FAIL  set 非法值污染了 env"; fail=1; }
fi
# EXPIRE_AT 带空格作为单个参数(对应菜单 do_set "$kv")应成功
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SETD"'/env"; SECRETS="'"$SETD"'/secrets"; TRAFFIC_PY="'"$SETD"'/nope.py"; do_set "EXPIRE_AT=2030-01-02 03:04:05 +0800"' >/dev/null 2>&1
if grep -q 'EXPIRE_AT="2030-01-02 03:04:05 +0800"' "$SETD/env"; then echo "PASS  set EXPIRE_AT(带空格单参数)成功"; else echo "FAIL  set EXPIRE_AT 空格"; grep EXPIRE_AT "$SETD/env"; fail=1; fi
# EXPIRE_AT= (空值) 必须能清除到期日; 以前设过之后只能手改 env, 命令永远清不掉
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SETD"'/env"; SECRETS="'"$SETD"'/secrets"; TRAFFIC_PY="'"$SETD"'/nope.py"; do_set "EXPIRE_AT="' >/dev/null 2>&1
if grep -q '^EXPIRE_AT=""$' "$SETD/env"; then echo "PASS  set EXPIRE_AT= 清除到期日(不再只能手改 env)"; else echo "FAIL  set EXPIRE_AT= 未能清除"; grep EXPIRE_AT "$SETD/env"; fail=1; fi
# 非法值仍必须被拒(清除只认空串, 不能把乱填的日期也放过去)
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SETD"'/env"; SECRETS="'"$SETD"'/secrets"; TRAFFIC_PY="'"$SETD"'/nope.py"; do_set "EXPIRE_AT=2030-13-40 00:00:00 +0800"' >/dev/null 2>&1; then
  echo "FAIL  set 应拒绝格式错误的 EXPIRE_AT"; fail=1
else echo "PASS  set 仍拒绝格式错误的 EXPIRE_AT"; fi
# 畸形 LIMIT_GB(多点)应被拒, 不污染 env
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SETD"'/env"; SECRETS="'"$SETD"'/secrets"; TRAFFIC_PY="'"$SETD"'/nope.py"; do_set LIMIT_GB=5.5.5' >/dev/null 2>&1; then echo "FAIL  畸形 LIMIT_GB 应被拒"; fail=1; else echo "PASS  畸形 LIMIT_GB(5.5.5)被拒"; fi
# do_set 拒绝不存在的网卡(打错网卡名会让 vnstat 取不到数据、配额限流静默失效); 用 ip 桩函数模拟存在/不存在
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SETD"'/env"; SECRETS="'"$SETD"'/secrets"; TRAFFIC_PY="'"$SETD"'/nope.py"; ip(){ return 1; }; do_set INTERFACE=eth9' >/dev/null 2>&1; then
  echo "FAIL  do_set 应拒绝不存在的网卡"; fail=1
else
  grep -q '^INTERFACE=eth9$' "$SETD/env" && { echo "FAIL  非法网卡污染了 env"; fail=1; } || echo "PASS  do_set 拒绝不存在的网卡(ip 校验)"
fi
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SETD"'/env"; SECRETS="'"$SETD"'/secrets"; TRAFFIC_PY="'"$SETD"'/nope.py"; ip(){ return 0; }; do_set INTERFACE=eth1' >/dev/null 2>&1
grep -q '^INTERFACE=eth1$' "$SETD/env" && echo "PASS  do_set 接受存在的网卡并落盘" || { echo "FAIL  do_set 合法网卡未落盘"; grep INTERFACE "$SETD/env"; fail=1; }
# set 改 HY2 护栏时要保留已有 CF/WARP 入站，不能因没加载状态而把可选节点删掉。
SETX="$TMP/set-preserve"; rm -rf "$SETX"; mkdir -p "$SETX/sb" "$SETX/www"
cat >"$SETX/env" <<'E'
LIMIT_GB=200
EXPIRE_AT=""
INTERFACE=eth0
COUNT_MODE=tx
SUB_HOST="1.2.3.4"
PUBLIC_IP="1.2.3.4"
DOMAIN=""
AIRPORT_NAME="US-01"
NODE_ADDR="1.2.3.4"
HY2_PORT=4433
ANYTLS_PORT=4434
VLESS_PORT=443
SS_PORT=4435
SS_METHOD=2022-blake3-aes-128-gcm
REALITY_SNI=www.bing.com
TLS_SNI=www.bing.com
HY2_HOP_RANGE=
HY2_UP=
HY2_DOWN=
HY2_UP_MBPS=
HY2_DOWN_MBPS=
ENABLE_BLOCK_BT=1
ENABLE_BLOCK_ADS=1
ENABLE_HY2=1
ENABLE_OBFS=1
SS_UDP=1
E
cat >"$SETX/sb/secrets" <<'E'
HY2_PASSWORD=pw1
ANYTLS_PASSWORD=pw2
VLESS_UUID=11111111-1111-1111-1111-111111111111
REALITY_PRIVATE_KEY=PRIVKEY
REALITY_PUBLIC_KEY=PUBKEY
REALITY_SHORT_ID=abcdef0123456789
SUB_PATH=/sub.yaml
SUB_B64_PATH=/sub.txt
PANEL_PATH=/panel.html
SS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="
OBFS_PASSWORD=obfs123
E
cat >"$SETX/sb/cf.env" <<'E'
CF_HOSTNAME=cf.example.com
CF_PORT=28080
CF_VLESS_UUID=22222222-2222-2222-2222-222222222222
CF_WS_PATH=/cf-test
CF_VERIFIED=1
CF_NAME=CF-TEST-WS
E
cat >"$SETX/sb/warp.env" <<'E'
WARP_PRIVATE_KEY='cHJpdmtleTEyMw=='
WARP_ADDR_V4='172.16.0.2/32'
WARP_ADDR_V6='2606:4700:110:8a36::2/128'
WARP_RESERVED=''
WARP_SITES='openai'
E
printf '{"inbounds":[{"tag":"anytls-in"}],"endpoints":[{"tag":"warp"}]}' >"$SETX/sb/config.json"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$SETX"'/sb"; SECRETS="'"$SETX"'/sb/secrets"; ENVFILE="'"$SETX"'/env"; WARP_ENV="'"$SETX"'/sb/warp.env"; WWW="'"$SETX"'/www"; PANEL_MAP="'"$SETX"'/no-map"; TRAFFIC_PY="'"$SETX"'/no-traffic"
  systemctl(){ return 0; }; nginx(){ return 0; }; sing-box(){ return 0; }; config_nginx(){ return 0; }; do_set SUB_TLS=auto' >/dev/null 2>&1 \
  && grep -q '^SUB_TLS=auto$' "$SETX/env" \
  && grep -qE '"tag"[[:space:]]*:[[:space:]]*"warp"' "$SETX/sb/config.json" \
  && ! grep -q 'Vless\|CF-VLESS\|cf-vless' "$SETX/www/sub.yaml"; then
  echo "PASS  do_set 改写 SUB_TLS 并保留 WARP, 订阅不含旧 CF/VLESS"
else
  echo "FAIL  do_set 改参数破坏状态"
  grep -E '^(SUB_TLS|HY2_)' "$SETX/env" 2>/dev/null || true
  grep -E 'vless|CF-' "$SETX/www/sub.yaml" 2>/dev/null || true
  fail=1
fi
# 已下线的 HY2 带宽键必须被 set 拒绝, 且不能污染 env
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$SETX"'/sb"; SECRETS="'"$SETX"'/sb/secrets"; ENVFILE="'"$SETX"'/env"; WARP_ENV="'"$SETX"'/sb/warp.env"; WWW="'"$SETX"'/www"; PANEL_MAP="'"$SETX"'/no-map"; TRAFFIC_PY="'"$SETX"'/no-traffic"
  systemctl(){ return 0; }; nginx(){ return 0; }; sing-box(){ return 0; }; do_set HY2_UP_MBPS=80' >/dev/null 2>&1; then
  echo "FAIL  do_set 应拒绝已下线的 HY2_UP_MBPS"; fail=1
else
  grep -q '^HY2_UP_MBPS=80$' "$SETX/env" && { echo "FAIL  已下线参数污染 env"; fail=1; } || echo "PASS  do_set 拒绝已下线的 HY2 带宽参数"
fi
# main 的子命令参数要真的传下去: cf off 曾因 main 没 shift 而永远只打印帮助, 不执行清理。
cfargs="$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  need_root(){ :; }; with_maintenance_lock(){ "$@"; }; do_cf(){ printf "ARGS:%s" "$*"; }; main cf off' 2>/dev/null)"
if [ "$cfargs" = "ARGS:off" ]; then
  echo "PASS  main 把 cf off 的参数传给 do_cf"
else
  echo "FAIL  cf 子命令参数丢失: got '$cfargs'"; fail=1
fi
# apply_singbox_config: 回滚后旧服务也起不来时, 必须显式报警, 不静默谎称"节点不受影响"
AP2="$TMP/ap2"; rm -rf "$AP2"; mkdir -p "$AP2"; echo '{"old":1}' > "$AP2/config.json"; echo '{"new":1}' > "$AP2/new.json"
errout="$(PYTHON="$PYTHON_BIN" bash -c 'source ./install.sh >/dev/null 2>&1; set +e; SB_DIR="'"$AP2"'"; systemctl(){ return 1; }; apply_singbox_config "'"$AP2"'/new.json"' 2>&1)"
printf '%s' "$errout" | grep -q '回滚后 sing-box 仍未运行' && echo "PASS  apply 回滚后旧服务仍挂会显式报警" || { echo "FAIL  apply 缺回滚失败报警"; fail=1; }

echo
echo "=== 4e) HY2 obfs(端口跳跃/brutal 已下线) ==="
CFGO="$(ANYTLS_OK=1 OBFS_PASSWORD=obfspw render render_singbox_config)"
if printf '%s' "$CFGO" | python -c "import json,sys;h=[i for i in json.load(sys.stdin)['inbounds'] if i['tag']=='hy2-in'][0];assert h['obfs']['type']=='salamander' and h['obfs']['password']=='obfspw'" 2>"$TMP/e"; then echo "PASS  hy2 入站含 obfs salamander"; else echo "FAIL  hy2 obfs"; cat "$TMP/e"; fail=1; fi
SUBO="$(ANYTLS_OK=1 OBFS_PASSWORD=obfspw render render_subscription_yaml)"
if printf '%s' "$SUBO" | python -c "import yaml,sys;h=[p for p in yaml.safe_load(sys.stdin)['proxies'] if p['name']=='Hysteria2'][0];assert h['obfs']=='salamander' and h['obfs-password']=='obfspw';assert 'ports' not in h and 'up' not in h and 'down' not in h" 2>"$TMP/e"; then echo "PASS  Clash HY2 含 obfs 且无 ports/up/down"; else echo "FAIL  hy2 订阅选项"; cat "$TMP/e"; fail=1; fi
LNKO="$(ANYTLS_OK=1 OBFS_PASSWORD=obfspw render render_share_links)"
if printf '%s' "$LNKO" | grep -qE '^hysteria2://[^@]+@1\.2\.3\.4:443/\?.*obfs=salamander'; then echo "PASS  HY2 链接固定 443 + obfs(无 mport)"; else echo "FAIL  hy2 链接选项"; printf '%s\n' "$LNKO" | grep hysteria2; fail=1; fi
if printf '%s' "$LNKO" | grep -q 'mport='; then echo "FAIL  HY2 链接仍带 mport 端口跳跃"; fail=1; else echo "PASS  HY2 链接不再带 mport"; fi
NOO="$(ANYTLS_OK=1 render render_subscription_yaml)"
if printf '%s' "$NOO" | grep -qE 'obfs|ports:| up:| down:'; then echo "FAIL  默认却出现 obfs/ports/up/down"; fail=1; else echo "PASS  默认无 obfs/端口跳跃/brutal(条件渲染正确)"; fi

echo
echo "=== 4f) 可视化看板页渲染 ==="
PANEL="$(SUB_HOST=1.2.3.4 SUB_PATH=/sub-x.yaml SUB_B64_PATH=/sub-b64-x.txt ANYTLS_OK=1 AIRPORT_NAME=MyNode render render_panel_html)"
chkp() { if printf '%s' "$PANEL" | grep -qF "$1"; then echo "PASS  看板含 $2"; else echo "FAIL  看板缺 $2"; fail=1; fi; }
chkp '<!doctype html>'    'HTML 结构'
chkp '1.2.3.4/sub-x.yaml' 'Clash 订阅 URL'
chkp 'sub-b64-x.txt'      '通用订阅 URL'
chkp 'SS2022'             'SS2022 节点'
chkp '含全部节点凭证'      '明文安全警告'
chkp 'navigator.clipboard' '复制 JS'
chkp 'clash://install-config?url=http%3A%2F%2F1.2.3.4%2Fsub-x.yaml&amp;name=MyNode' 'Clash 一键导入深链(URL编码+转义)'
chkp 'shadowrocket://add/sub://aHR0cDovLzEuMi4zLjQvc3ViLWI2NC14LnR4dA==' 'Shadowrocket 深链(base64订阅URL)'
chkp '流量 / 到期'         '流量/到期卡'
chkp '限额 <b>200 GB</b>'  '限额(从环境 LIMIT_GB=200)'
chkp 'download=(\d+)'      '实时已用解析JS(同源拉订阅头)'
chkp '单节点'              '单节点分区'
chkp 'hysteria2://'        '单节点分享链接(HY2 逐条导入)'
chkp 'anytls://'           '单节点分享链接(AnyTLS)'
chkp 'onclick="cpx(this)"' '复制按钮(免逐个id)'
chkp 'onclick="tg()"'      '明暗主题切换'
chkp 'body.light'          '浅色主题样式'
chkp 'onclick="lat()"'     '延迟自测按钮'
if printf '%s' "$PANEL" | grep -qE 'CF-Vless|vless://'; then echo "FAIL  看板出现旧 CF/VLESS 节点"; fail=1; else echo "PASS  看板只有三协议(无 CF/VLESS)"; fi
# 安装上下文是 set -euo pipefail, 看板渲染不能中断(qrencode 失败/缺失都该优雅降级)
if PYTHON="$PYTHON_BIN" bash -c 'set -euo pipefail; source ./install.sh >/dev/null 2>&1 || true; SUB_HOST=1.2.3.4 SUB_PATH=/s.yaml SUB_B64_PATH=/b.txt ANYTLS_OK=1 AIRPORT_NAME=N; render_panel_html >/dev/null'; then echo "PASS  看板渲染在 set -euo pipefail 下不中断"; else echo "FAIL  看板渲染 set -e 中断"; fail=1; fi
# 看板页登录(panel-pass): 自定义登录页 + nginx 用 cookie==密码 服务端校验(非网页 JS 假门)
grep -qF 'if ($sb_ok = 0)' install.sh && grep -qF 'include $PANEL_MAP' install.sh && grep -qF 'absolute_redirect off;' install.sh \
  && echo "PASS  config_nginx 注入看板真鉴权 + 相对跳转(不泄漏内部端口)" || { echo "FAIL  缺 nginx cookie 鉴权或相对跳转保护"; fail=1; }
# 登录页渲染: 合法 HTML, 写 cookie sbauth, 跳看板路径; 不含密码
LG="$(PANEL_PATH=/panel-x.html AIRPORT_NAME=MyNode render render_panel_login_html)"
if printf '%s' "$LG" | python -c "import sys,html.parser;html.parser.HTMLParser().feed(sys.stdin.read())" 2>/dev/null && printf '%s' "$LG" | grep -qF "sbauth=" && printf '%s' "$LG" | grep -qF "location.protocol==='https:'?'; secure':''" && printf '%s' "$LG" | grep -qF '"/panel-x.html"'; then
  echo "PASS  登录页合法 HTML(HTTPS cookie 加 Secure + 跳看板)"; else echo "FAIL  登录页渲染"; fail=1; fi
# panel-pass <密码>: 写 nginx map(含密码)+ 渲染登录页
PP="$TMP/pptest"; rm -rf "$PP"; mkdir -p "$PP/www"; printf 'PANEL_PATH=/panel-x.html\n' > "$PP/secrets"
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  PUBLIC_IP=203.0.113.10   # 预置公网 IP: 否则 do_panel_pass 会走 detect_net 联网探测(每次最多 8s)
  SECRETS="'"$PP"'/secrets"; ENVFILE="'"$PP"'/nope"; PANEL_MAP="'"$PP"'/map.conf"; WWW="'"$PP"'/www"
  config_nginx(){ return 0; }; nginx(){ return 0; }
  do_panel_pass abcdef123' >/dev/null 2>&1
if grep -qF 'map $cookie_sbauth $sb_ok' "$PP/map.conf" 2>/dev/null && grep -qF '"abcdef123" 1;' "$PP/map.conf" 2>/dev/null && [ -f "$PP/www/panel-x-login.html" ]; then
  echo "PASS  panel-pass 写 nginx map(cookie==密码)+ 渲染登录页"; else echo "FAIL  panel-pass 生成"; cat "$PP/map.conf" 2>/dev/null; ls "$PP/www" 2>/dev/null; fail=1; fi
# 新认证文件已生成但 Nginx 配置失败时，map、登录页、看板必须整组恢复。
cp "$PP/map.conf" "$PP/map.before"; cp "$PP/www/panel-x-login.html" "$PP/login.before"; cp "$PP/www/panel-x.html" "$PP/panel.before"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  PUBLIC_IP=203.0.113.10
  SECRETS="'"$PP"'/secrets"; ENVFILE="'"$PP"'/nope"; PANEL_MAP="'"$PP"'/map.conf"; WWW="'"$PP"'/www"
  config_nginx(){ return 1; }; nginx(){ return 0; }; systemctl(){ return 0; }
  do_panel_pass newpass123' >/dev/null 2>&1; then
  echo "FAIL  Nginx 失败时 panel-pass 应返回失败"; fail=1
elif cmp -s "$PP/map.before" "$PP/map.conf" && cmp -s "$PP/login.before" "$PP/www/panel-x-login.html" && cmp -s "$PP/panel.before" "$PP/www/panel-x.html"; then
  echo "PASS  panel-pass/Nginx 失败时认证文件组恢复旧状态"
else
  echo "FAIL  panel-pass 失败留下半更新认证文件"; fail=1
fi
# 非法字符密码应被拒
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  PUBLIC_IP=203.0.113.10
  SECRETS="'"$PP"'/secrets"; ENVFILE="'"$PP"'/nope"; PANEL_MAP="'"$PP"'/map2.conf"; WWW="'"$PP"'/www"
  config_nginx(){ return 0; }; nginx(){ return 0; }
  do_panel_pass "bad pass!"' >/dev/null 2>&1; then echo "FAIL  panel-pass 应拒绝非法字符密码"; fail=1; else echo "PASS  panel-pass 拒绝非法字符密码"; fi
# 大写密码应被拒(nginx map 大小写不敏感, 限小写免白丢熵)
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  PUBLIC_IP=203.0.113.10
  SECRETS="'"$PP"'/secrets"; ENVFILE="'"$PP"'/nope"; PANEL_MAP="'"$PP"'/map3.conf"; WWW="'"$PP"'/www"
  config_nginx(){ return 0; }; nginx(){ return 0; }
  do_panel_pass ABCdef123' >/dev/null 2>&1; then echo "FAIL  panel-pass 应拒绝大写密码"; fail=1; else echo "PASS  panel-pass 拒绝大写密码(nginx 大小写不敏感)"; fi
# 以 ~ 开头会被 nginx map 当正则；保留字会改变 map 语义，两者都必须拒绝。
for badpw in '~abcdef' default hostnames volatile include; do
  if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
    PUBLIC_IP=203.0.113.10
    SECRETS="'"$PP"'/secrets"; ENVFILE="'"$PP"'/nope"; PANEL_MAP="'"$PP"'/reserved.conf"; WWW="'"$PP"'/www"
    config_nginx(){ return 0; }; nginx(){ return 0; }; do_panel_pass "'"$badpw"'"' >/dev/null 2>&1; then
    echo "FAIL  panel-pass 应拒绝 nginx map 特殊密码: $badpw"; fail=1
  fi
done
echo "PASS  panel-pass 拒绝 ~ 正则前缀与 map 保留字"
# panel-pass off: 删 map + 登录页
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  PUBLIC_IP=203.0.113.10
  SECRETS="'"$PP"'/secrets"; ENVFILE="'"$PP"'/nope"; PANEL_MAP="'"$PP"'/map.conf"; WWW="'"$PP"'/www"
  config_nginx(){ return 0; }; nginx(){ return 0; }
  do_panel_pass off' >/dev/null 2>&1
{ [ ! -f "$PP/map.conf" ] && [ ! -f "$PP/www/panel-x-login.html" ]; } && echo "PASS  panel-pass off 删除 map + 登录页" || { echo "FAIL  panel-pass off 未清理"; fail=1; }
# 看板"退出"按钮: 开登录时出现(清 cookie 回登录页), 未开时不出现
echo x > "$PP/map_on"
PL_ON="$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  PANEL_MAP="'"$PP"'/map_on"; PANEL_PATH=/panel-x.html; SB_DIR="'"$TMP"'/sbtest"; SUB_HOST=1.2.3.4; SUB_PATH=/s.yaml; SUB_B64_PATH=/b.txt; ANYTLS_OK=1
  render_panel_html')"
printf '%s' "$PL_ON" | grep -qF 'onclick="lo()"' && printf '%s' "$PL_ON" | grep -qF 'function lo()' && printf '%s' "$PL_ON" | grep -qF "location.protocol==='https:'?'; secure':''" \
  && echo "PASS  开登录时看板有退出按钮(按协议清 Secure cookie 后回登录页)" || { echo "FAIL  看板缺退出按钮或 Secure cookie 处理"; fail=1; }
printf '%s' "$PANEL" | grep -qF 'onclick="lo()"' && { echo "FAIL  未开登录却有退出按钮"; fail=1; } || echo "PASS  未开登录时看板无退出按钮"

echo
echo "=== 4g) backup 打包 ==="
BK="$TPOSIX/bktest"; rm -rf "$BK"; mkdir -p "$BK/sb" "$BK/out"
echo 'HY2_PASSWORD=x' > "$BK/sb/secrets"; echo 'LIMIT_GB=200' > "$BK/env"; echo cert > "$BK/sb/server.crt"; echo key > "$BK/sb/server.key"
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$BK"'/sb"; SECRETS="'"$BK"'/sb/secrets"; ENVFILE="'"$BK"'/env"; CF_ENV="'"$BK"'/sb/cf.env"; BACKUP_DIR="'"$BK"'/out"
  do_backup >/dev/null 2>&1'
bf="$(ls "$BK"/out/sing-box-backup-*.tar.gz 2>/dev/null | head -1)"
if [ -n "$bf" ] && tar tzf "$bf" 2>/dev/null | grep -q 'secrets' && tar tzf "$bf" 2>/dev/null | grep -q 'server.key'; then
  echo "PASS  backup 生成 tar.gz 且含 密钥/证书/参数"; else echo "FAIL  backup"; ls -la "$BK/out" 2>/dev/null; fail=1; fi
# 自定义订阅证书名(env 里 SUB_CERT/SUB_KEY)也必须进备份, 否则换机会丢 443 配置
BKX="$TPOSIX/bk-custom"; rm -rf "$BKX"; mkdir -p "$BKX/sb" "$BKX/out"
echo 'HY2_PASSWORD=x' > "$BKX/sb/secrets"; echo 'LIMIT_GB=200' > "$BKX/env"
echo cert > "$BKX/sb/server.crt"; echo key > "$BKX/sb/server.key"
echo custom-cert > "$BKX/sb/custom.crt"; echo custom-key > "$BKX/sb/custom.key"
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$BKX"'/sb"; SECRETS="'"$BKX"'/sb/secrets"; ENVFILE="'"$BKX"'/env"; BACKUP_DIR="'"$BKX"'/out"
  SUB_CERT="'"$BKX"'/sb/custom.crt"; SUB_KEY="'"$BKX"'/sb/custom.key"; do_backup >/dev/null 2>&1'
bfx="$(ls "$BKX"/out/sing-box-backup-*.tar.gz 2>/dev/null | head -1)"
if [ -n "$bfx" ] && tar tzf "$bfx" 2>/dev/null | grep -q 'custom.crt' && tar tzf "$bfx" 2>/dev/null | grep -q 'custom.key'; then
  echo "PASS  backup 包含自定义订阅证书与私钥"
else echo "FAIL  backup 漏掉自定义订阅证书"; ls -la "$BKX/out" 2>/dev/null; fail=1; fi

# restore 安全护栏: 含白名单外成员的 tar 必须在解包前被拒(防以 root 解任意 tar 覆盖系统文件)
if command -v tar >/dev/null 2>&1; then
  RST="$TPOSIX/rsttest"; rm -rf "$RST"; mkdir -p "$RST"; echo evil > "$RST/evil.txt"
  ( cd "$RST" && tar czf bad.tar.gz evil.txt ) 2>/dev/null
  if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SB_DIR="'"$RST"'/sb"; do_restore "'"$RST"'/bad.tar.gz"' >/dev/null 2>&1; then
    echo "FAIL  restore 应拒绝白名单外成员(evil.txt)"; fail=1
  else
    echo "PASS  restore 拒绝白名单外成员(解包前 die)"; fi

  # 合法迁移包: 只恢复密钥/参数/证书; 旧 cf.env 不属于恢复目标, 不能把已下线的 CF 状态带回新机。
  RSP="$TPOSIX/restore-good"; rm -rf "$RSP"; mkdir -p "$RSP/src/etc/sing-box" "$RSP/root/etc/sing-box"
  cat >"$RSP/src/etc/sing-box/node-secrets.env" <<'E'
HY2_PASSWORD=pw1
ANYTLS_PASSWORD=pw2
VLESS_UUID=11111111-1111-1111-1111-111111111111
REALITY_PRIVATE_KEY=PRIVKEY
REALITY_PUBLIC_KEY=PUBKEY
REALITY_SHORT_ID=abcdef0123456789
SUB_PATH=/sub.yaml
SUB_B64_PATH=/sub.txt
PANEL_PATH=/panel.html
SS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="
OBFS_PASSWORD=obfs123
E
  cat >"$RSP/src/etc/sing-box/cf.env" <<'E'
CF_HOSTNAME=cf.example.com
CF_PORT=28080
CF_VLESS_UUID=22222222-2222-2222-2222-222222222222
CF_WS_PATH=/cf-test
CF_VERIFIED=1
CF_NAME=CF-TEST-WS
E
  cat >"$RSP/src/etc/sing-box-node.env" <<'E'
SUB_CERT=/etc/sing-box/custom.crt
SUB_KEY=/etc/sing-box/custom.key
E
  printf 'CUSTOM-CERT\n' >"$RSP/src/etc/sing-box/custom.crt"
  printf 'CUSTOM-KEY\n'  >"$RSP/src/etc/sing-box/custom.key"
  ( cd "$RSP/src" && tar czf "$RSP/good.tar.gz" etc/sing-box/node-secrets.env etc/sing-box/cf.env \
      etc/sing-box-node.env etc/sing-box/custom.crt etc/sing-box/custom.key ) 2>/dev/null
  if TMPDIR="$TPOSIX" RSP="$RSP" PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
    RESTORE_ROOT="$RSP/root"; SB_DIR="$RESTORE_ROOT/etc/sing-box"; SECRETS="$SB_DIR/node-secrets.env"; ENVFILE="$RESTORE_ROOT/etc/sing-box-node.env"; CF_ENV="$SB_DIR/cf.env"; CF_PENDING_ENV="$SB_DIR/cf.restore-pending.env"; WARP_ENV="$SB_DIR/warp.env"
    do_install(){ [ -z "${CF_HOSTNAME:-}" ] && [ -z "${CF_VLESS_UUID:-}" ] && [ -z "${CF_VERIFIED:-}" ]; }; do_restore "$RSP/good.tar.gz" >/dev/null 2>&1 \
    && grep -q "^HY2_PASSWORD=pw1$" "$RSP/root/etc/sing-box/node-secrets.env" \
    && [ ! -e "$RSP/root/etc/sing-box/cf.env" ] \
    && grep -q '^CUSTOM-CERT$' "$RSP/root/etc/sing-box/custom.crt" \
    && grep -q '^CUSTOM-KEY$' "$RSP/root/etc/sing-box/custom.key"'; then
    echo "PASS  restore 恢复凭证/自定义证书且忽略已下线的 CF 状态"
  else
    echo "FAIL  restore 旧状态处理不正确"; fail=1
  fi

  # 重建失败时必须恢复迁移前状态，不能把旧机备份覆盖在当前机器后半途退出。
  printf 'HY2_PASSWORD=before\n' >"$RSP/root/etc/sing-box/node-secrets.env"
  if TMPDIR="$TPOSIX" RSP="$RSP" PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
    RESTORE_ROOT="$RSP/root"; SB_DIR="$RESTORE_ROOT/etc/sing-box"; SECRETS="$SB_DIR/node-secrets.env"; ENVFILE="$RESTORE_ROOT/etc/sing-box-node.env"; CF_ENV="$SB_DIR/cf.env"; CF_PENDING_ENV="$SB_DIR/cf.restore-pending.env"; WARP_ENV="$SB_DIR/warp.env"
    systemctl(){ return 0; }; nginx(){ return 0; }; do_install(){ return 1; }; do_restore "$RSP/good.tar.gz"' >"$RSP/fail.out" 2>&1; then
    echo "FAIL  restore 重建失败却返回成功"; fail=1
  elif grep -q '^HY2_PASSWORD=before$' "$RSP/root/etc/sing-box/node-secrets.env"; then
    echo "PASS  restore 重建失败恢复迁移前状态"
  else
    echo "FAIL  restore 失败后未恢复旧状态"
    sed -n '1,80p' "$RSP/fail.out" 2>/dev/null || true
    grep -E '^HY2_PASSWORD=' "$RSP/root/etc/sing-box/node-secrets.env" 2>/dev/null || true
    fail=1
  fi
else echo "skip  (未安装 tar, 跳过 restore 校验)"; fi

# apply_singbox_config: 重启失败必须回滚旧配置(systemctl 用桩函数模拟成功/失败)
AP="$TMP/aptest"; rm -rf "$AP"; mkdir -p "$AP"; echo '{"new":1}' > "$AP/new.json"
echo '{"old":1}' > "$AP/config.json"
if PYTHON="$PYTHON_BIN" bash -c 'source ./install.sh >/dev/null 2>&1; set +e; SB_DIR="'"$AP"'"; systemctl(){ return 1; }; apply_singbox_config "'"$AP"'/new.json"; rc=$?; [ "$rc" -ne 0 ] && grep -q old "'"$AP"'/config.json"' >/dev/null 2>&1; then
  echo "PASS  apply_singbox_config 重启失败回滚旧配置且返回非0"; else echo "FAIL  apply 回滚"; cat "$AP/config.json" 2>/dev/null; fail=1; fi
echo '{"old":1}' > "$AP/config.json"
if PYTHON="$PYTHON_BIN" bash -c 'source ./install.sh >/dev/null 2>&1; set +e; SB_DIR="'"$AP"'"; systemctl(){ return 0; }; apply_singbox_config "'"$AP"'/new.json"; rc=$?; [ "$rc" -eq 0 ] && grep -q new "'"$AP"'/config.json"' >/dev/null 2>&1; then
  echo "PASS  apply_singbox_config 重启成功切新配置且返回0"; else echo "FAIL  apply 成功路径"; cat "$AP/config.json" 2>/dev/null; fail=1; fi

# 回滚护栏接线检查(静态): 主安装路径/WARP-off 都应走回滚, 不再直接覆盖/过早删状态
grep -qF 'render_singbox_config >"$SB_DIR/config.json"' install.sh && { echo "FAIL  write_singbox_config 仍直接覆盖正式 config"; fail=1; } || echo "PASS  主安装路径不再直接覆盖正式 config"
grep -qF 'if ! rm -f "$WARP_ENV"' install.sh && grep -qF '_rollback_warp_off' install.sh \
  && echo "PASS  warp off 成功落地后才删 WARP_ENV，删除失败会回滚" || { echo "FAIL  warp off WARP_ENV 删除/回滚时机"; fail=1; }

# write_singbox_config 端到端: 重启失败必须回滚旧配置(桩 sing-box/systemctl)
WT="$TMP/wsctest"; rm -rf "$WT"; mkdir -p "$WT"; echo '{"sentinel":"old"}' > "$WT/config.json"
PYTHON="$PYTHON_BIN" bash -c 'source ./install.sh >/dev/null 2>&1; set +e
  SB_DIR="'"$WT"'"; sing-box(){ return 0; }; systemctl(){ case "$1" in restart) return 1;; *) return 0;; esac; }
  write_singbox_config' >/dev/null 2>&1
if grep -q sentinel "$WT/config.json"; then echo "PASS  write_singbox_config 重启失败端到端回滚旧配置"; else echo "FAIL  write_singbox_config 回滚"; cat "$WT/config.json" 2>/dev/null; fail=1; fi

# 主安装后半段任一步失败，都应恢复密钥/env/config/订阅/Nginx，且清掉本次新生成的随机文件。
IT="$TMP/install-tx"; rm -rf "$IT"; mkdir -p "$IT/sb" "$IT/www" "$IT/nginx/snippets" "$IT/nginx/conf.d" "$IT/systemd" "$IT/bin"
cat >"$IT/sb/secrets" <<'E'
HY2_PASSWORD=oldhy2
ANYTLS_PASSWORD=oldany
VLESS_UUID=11111111-1111-1111-1111-111111111111
REALITY_PRIVATE_KEY=oldprivate
REALITY_PUBLIC_KEY=oldpublic
REALITY_SHORT_ID=abcdef0123456789
SUB_PATH=/old.yaml
SUB_B64_PATH=/old.txt
PANEL_PATH=/old.html
SS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="
OBFS_PASSWORD=oldobfs
E
printf 'old-env\n' >"$IT/env"; printf '{"old":1}\n' >"$IT/sb/config.json"; printf 'old-yaml\n' >"$IT/www/old.yaml"; printf 'old-b64\n' >"$IT/www/old.txt"; printf 'old-panel\n' >"$IT/www/old.html"; printf 'old-header\n' >"$IT/nginx/snippets/header"; printf 'old-conf\n' >"$IT/nginx/conf.d/site"; printf 'events{} http{}\n' >"$IT/nginx/nginx.conf"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$IT"'/sb"; SECRETS="$SB_DIR/secrets"; ENVFILE="'"$IT"'/env"; WWW="'"$IT"'/www"; NGINX_SNIPPET="'"$IT"'/nginx/snippets/header"; NGINX_CONF="'"$IT"'/nginx/conf.d/site"; NGINX_MAIN="'"$IT"'/nginx/nginx.conf"; NGINX_DEFAULT_SITE="'"$IT"'/nginx/no-site"; NGINX_DEFAULT_CONF="'"$IT"'/nginx/no-default"; TRAFFIC_PY="'"$IT"'/bin/traffic.py"; CRON="'"$IT"'/cron"; SYSCTL_CONF="'"$IT"'/sysctl"; BBR_MODULE_CONF="'"$IT"'/modules"; PORTHOP_SERVICE="'"$IT"'/systemd/porthop.service"; CF_ENV="$SB_DIR/no-cf"; WARP_ENV="$SB_DIR/no-warp"
  detect_os(){ PKG=apt; }; install_deps(){ :; }; time_sync(){ :; }; install_singbox(){ ANYTLS_OK=1; }; detect_net(){ PUBLIC_IP=1.2.3.4; SUB_HOST=1.2.3.4; NODE_ADDR=1.2.3.4; INTERFACE=eth0; IS_IPV6=0; }; gen_cert(){ :; }; config_sysctl(){ :; }; write_singbox_config(){ printf new-config >"$SB_DIR/config.json"; }; write_subscription(){ printf new-yaml >"$WWW$SUB_PATH"; }; config_nginx(){ printf new-nginx >"$NGINX_CONF"; die forced-install-failure; }; install_traffic(){ :; }; config_firewall(){ :; }; porthop_cleanup(){ :; }; print_summary(){ :; }; nginx(){ return 0; }; systemctl(){ return 0; }; sysctl(){ return 0; }
  do_install' >/dev/null 2>&1; then
  echo "FAIL  主安装故障注入应返回失败"; fail=1
elif grep -q '^old-env$' "$IT/env" && grep -q '"old":1' "$IT/sb/config.json" && grep -q '^old-yaml$' "$IT/www/old.yaml" && grep -q '^old-conf$' "$IT/nginx/conf.d/site"; then
  echo "PASS  主安装后半段失败恢复旧配置与静态状态"
else
  echo "FAIL  主安装事务回滚不完整"; find "$IT" -maxdepth 3 -type f -print; fail=1
fi

echo
echo "=== 4h) WARP 解锁分流渲染 ==="
CFGW="$(ANYTLS_OK=1 WARP_PRIVATE_KEY=cHJpdmtleTEyMw== WARP_ADDR_V4=172.16.0.2/32 WARP_ADDR_V6=2606:4700:110:8a36::2/128 render render_singbox_config)"
if printf '%s' "$CFGW" | python -c "
import json,sys
d=json.load(sys.stdin)
ep=d['endpoints'][0]
assert ep['type']=='wireguard' and ep['tag']=='warp', ep
assert ep['private_key']=='cHJpdmtleTEyMw=='
assert ep['address']==['172.16.0.2/32','2606:4700:110:8a36::2/128'], ep['address']
p=ep['peers'][0]
assert p['public_key']=='bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=', p
assert p['port']==2408 and p['allowed_ips']==['0.0.0.0/0','::/0']
assert 'reserved' not in p
r=d['route']
default=set(['geosite-openai','geosite-anthropic','geosite-google-gemini','geosite-netflix','geosite-disney'])
assert any(x.get('outbound')=='warp' and default<=set(x.get('rule_set') or []) for x in r['rules']), r['rules']
tags=[s['tag'] for s in r['rule_set']]
assert all(t in tags for t in ['geosite-ads','geosite-openai','geosite-anthropic','geosite-google-gemini','geosite-netflix','geosite-disney']), tags
" 2>"$TMP/e"; then
  echo "PASS  WARP endpoint + 解锁路由 + rule_set 正确(与BT/ads共存)"; else echo "FAIL  warp"; cat "$TMP/e"; fail=1; fi

CFGWR="$(ANYTLS_OK=1 WARP_PRIVATE_KEY=k WARP_ADDR_V4=172.16.0.2/32 WARP_ADDR_V6=2606::2/128 WARP_RESERVED='1,2,3' render render_singbox_config)"
if printf '%s' "$CFGWR" | python -c "import json,sys;p=json.load(sys.stdin)['endpoints'][0]['peers'][0];assert p['reserved']==[1,2,3],p" 2>"$TMP/e"; then
  echo "PASS  WARP_RESERVED 渲染成 reserved 数组"; else echo "FAIL  warp reserved"; cat "$TMP/e"; fail=1; fi

CFGWO="$(ANYTLS_OK=1 ENABLE_BLOCK_BT=0 ENABLE_BLOCK_ADS=0 WARP_PRIVATE_KEY=k WARP_ADDR_V4=172.16.0.2/32 WARP_ADDR_V6=2606::2/128 render render_singbox_config)"
if printf '%s' "$CFGWO" | python -c "
import json,sys
d=json.load(sys.stdin)
assert d['endpoints'][0]['tag']=='warp'
r=d['route']
assert not any(x.get('protocol')=='bittorrent' for x in r['rules'])
assert [s['tag'] for s in r['rule_set']]==['geosite-openai','geosite-anthropic','geosite-google-gemini','geosite-netflix','geosite-disney'], [s['tag'] for s in r['rule_set']]
" 2>"$TMP/e"; then
  echo "PASS  WARP开+BT/ads关: 有endpoints, route仅warp规则"; else echo "FAIL  warp-only"; cat "$TMP/e"; fail=1; fi

CFGWS="$(ANYTLS_OK=1 ENABLE_BLOCK_BT=0 ENABLE_BLOCK_ADS=0 WARP_PRIVATE_KEY=k WARP_ADDR_V4=172.16.0.2/32 WARP_ADDR_V6=2606::2/128 WARP_SITES='tiktok, spotify ,Open"AI' render render_singbox_config)"
if printf '%s' "$CFGWS" | python -c "
import json,sys
d=json.load(sys.stdin)
r=d['route']
rule=[x for x in r['rules'] if x.get('outbound')=='warp'][0]
assert rule['rule_set']==['geosite-tiktok','geosite-spotify','geosite-openai'], rule['rule_set']
assert [s['tag'] for s in r['rule_set']]==['geosite-tiktok','geosite-spotify','geosite-openai'], [s['tag'] for s in r['rule_set']]
" 2>"$TMP/e"; then
  echo "PASS  WARP_SITES 自定义+清洗(去空格/大写/引号注入)"; else echo "FAIL  warp sites"; cat "$TMP/e"; fail=1; fi
CFGWE="$(ANYTLS_OK=1 ENABLE_BLOCK_BT=0 ENABLE_BLOCK_ADS=0 WARP_PRIVATE_KEY=k WARP_ADDR_V4=172.16.0.2/32 WARP_ADDR_V6=2606::2/128 WARP_SITES=',,,' render render_singbox_config)"
if printf '%s' "$CFGWE" | python -c "
import json,sys
d=json.load(sys.stdin)
rule=[x for x in d['route']['rules'] if x.get('outbound')=='warp'][0]
assert rule['rule_set'] and all(x.startswith('geosite-') for x in rule['rule_set']), rule['rule_set']
" 2>"$TMP/e"; then
  echo "PASS  WARP_SITES 只有分隔符时回退默认站点(不产生空 rule_set)"; else echo "FAIL  warp sites empty fallback"; cat "$TMP/e"; fail=1; fi

echo
echo "=== 4i) 管理面板 admin(后端 + 面板页) ==="
APY="./_sbadmin_test.py"
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ADMIN_PY="'"$APY"'" write_admin_py'
if python -m py_compile "$APY" 2>"$TMP/e"; then echo "PASS  admin 后端 py_compile"; else echo "FAIL  admin py_compile"; cat "$TMP/e"; fail=1; fi
if python - "$APY" <<'PYA' 2>"$TMP/e"
import importlib.util,sys
spec=importlib.util.spec_from_file_location("sbadmin",sys.argv[1])
m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
calls=[]; m.run=lambda a,timeout=120:(calls.append(a) or (0,"ok"))
# 校验拦截非法输入 + 命令注入尝试
assert m.do_set({"limit_gb":"5.5.5"})["ok"] is False
assert m.do_set({"count_mode":"x"})["ok"] is False
assert m.do_set({"expire_at":"bad"})["ok"] is False
assert m.do_set({})["ok"] is False
assert m.do_set({"limit_gb":"200; rm -rf /"})["ok"] is False
assert m.do_set({"limit_gb":"$(id)"})["ok"] is False
# 合法 -> subprocess 参数数组(无 shell, 空格也是单参数)
calls.clear()
assert m.do_set({"limit_gb":"200","count_mode":"tx","expire_at":"2026-12-31 23:59:59 +0800"})["ok"] is True
assert calls[0]==["bash","/etc/sing-box/install.sh","set","LIMIT_GB=200","COUNT_MODE=tx","EXPIRE_AT=2026-12-31 23:59:59 +0800"], calls
# 动作白名单
assert m.do_action({"action":"evil; rm -rf /"})["ok"] is False
calls.clear(); assert m.do_action({"action":"restart"})["ok"] is True
assert calls[0]==["bash","/etc/sing-box/install.sh","restart"], calls
# 无 admin.env -> 空 token -> 鉴权一律拒绝
assert m.TOKEN==""
PYA
then echo "PASS  admin 后端 校验/注入拦截/参数数组/白名单/空token拒绝"; else echo "FAIL  admin backend logic"; cat "$TMP/e"; fail=1; fi
rm -f "$APY"; rm -rf ./__pycache__ 2>/dev/null
ADMINHTML="$(render render_admin_html)"
adm(){ if printf '%s' "$ADMINHTML" | grep -qF "$1"; then echo "PASS  面板含 $2"; else echo "FAIL  面板缺 $2"; fail=1; fi; }
adm '__TOKEN__'   'token 占位(后端注入)'
adm 'id="limit"'  '限额输入框'
adm 'id="expire"' '到期输入框'
adm '/api/set'    'set API 端点'
adm 'X-Token'     'token 鉴权头'
adm '127.0.0.1'   '仅本机访问说明'

echo
echo
echo "=== 4j) 重装保参数 merge_env_defaults + detect_net set -e 陷阱 ==="
# 重装(二次运行 install)必须沿用已有 ENVFILE 的运行参数, 否则会静默把 LIMIT_GB 打回 200、
# EXPIRE_AT 顺延成"安装日+365天"、HY2 带宽护栏被清空。
MENV="$TMP/mergeenv.env"
cat >"$MENV" <<'ENVEOF'
LIMIT_GB=500
EXPIRE_AT="2026-08-03 10:22:10 +0800"
COUNT_MODE=max
HY2_UP_MBPS=80
HY2_DOWN_MBPS=160
ENVEOF
# a) 无显式 env: 文件值应被完整沿用; 已下线的 HY2 带宽键读取后丢弃, 不报错也不复活。
#    注意 unset: 本测试脚本顶部 export 了 LIMIT_GB=200, 不清掉就会被正确地当成"用户显式传入"而优先
out=$(unset LIMIT_GB COUNT_MODE EXPIRE_AT HY2_UP_MBPS HY2_DOWN_MBPS; PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$MENV"'"; merge_env_defaults >/dev/null 2>&1; echo "$LIMIT_GB|$COUNT_MODE|${HY2_UP_MBPS:-}|${HY2_DOWN_MBPS:-}|$EXPIRE_AT"' 2>/dev/null)
if [ "$out" = '500|max|||2026-08-03 10:22:10 +0800' ]; then
  echo "PASS  重装沿用 LIMIT_GB/COUNT_MODE/EXPIRE_AT 并丢弃已下线 HY2 带宽键"
else echo "FAIL  merge_env_defaults 未按预期迁移: got '$out'"; fail=1; fi
# b) 显式传入的 env 必须仍然优先于文件值
out=$(LIMIT_GB=999 PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$MENV"'"; merge_env_defaults >/dev/null 2>&1; echo "$LIMIT_GB|$COUNT_MODE"' 2>/dev/null)
if [ "$out" = '999|max' ]; then
  echo "PASS  显式传入 env 优先于文件值(LIMIT_GB=999 覆盖, 其余仍沿用)"
else echo "FAIL  显式 env 未优先: got '$out'"; fail=1; fi
# b2) 旧默认 HY2_PORT=4433 在升级时跟到 443; 显式传 4433 则尊重用户选择
cat >"$MENV" <<'ENVEOF'
LIMIT_GB=500
HY2_PORT=4433
ENVEOF
out=$(unset HY2_PORT; PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$MENV"'"; merge_env_defaults >/dev/null 2>&1; echo "$HY2_PORT"' 2>/dev/null)
if [ "$out" = '443' ]; then echo "PASS  旧默认 HY2_PORT=4433 升级迁移到 443"; else echo "FAIL  HY2 端口未迁移: got '$out'"; fail=1; fi
out=$(HY2_PORT=4433 PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$MENV"'"; merge_env_defaults >/dev/null 2>&1; echo "$HY2_PORT"' 2>/dev/null)
if [ "$out" = '4433' ]; then echo "PASS  显式 HY2_PORT=4433 不被强制迁移"; else echo "FAIL  显式端口被覆盖: got '$out'"; fail=1; fi
# c) restore 必须保留新机探测到的网络值，不能将备份机器的 IP/订阅 Host/网卡写回。
cat >"$MENV" <<'ENVEOF'
LIMIT_GB=500
INTERFACE=eth-old
SUB_HOST=203.0.113.10
PUBLIC_IP=203.0.113.10
ENVEOF
out=$(unset LIMIT_GB COUNT_MODE EXPIRE_AT HY2_UP_MBPS HY2_DOWN_MBPS; PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$MENV"'"; PUBLIC_IP=198.51.100.20; SUB_HOST=198.51.100.20; INTERFACE=eth-new; unset _CLI_PUBLIC_IP; merge_env_defaults 1 >/dev/null 2>&1; echo "$LIMIT_GB|$PUBLIC_IP|$SUB_HOST|$INTERFACE"' 2>/dev/null)
if [ "$out" = '500|198.51.100.20|198.51.100.20|eth-new' ]; then
  echo "PASS  restore 保留新机 IP/订阅 Host/网卡，同时沿用用户参数"
else echo "FAIL  restore 网络参数被旧备份覆盖: got '$out'"; fail=1; fi
# c2) 换 IP / 加域名时必须用显式值重新派生 SUB_HOST/NODE_ADDR，不能被旧 env 的旧 IP 覆盖。
ME2="$TMP/merge-address.env"
cat >"$ME2" <<'ENVEOF'
LIMIT_GB=500
SUB_HOST="9.9.9.9"
PUBLIC_IP="9.9.9.9"
DOMAIN=""
NODE_ADDR="9.9.9.9"
ENVEOF
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$ME2"'"; PUBLIC_IP=1.2.3.4; SUB_HOST=node.example.com; NODE_ADDR=1.2.3.4; DOMAIN=node.example.com; _CLI_PUBLIC_IP=1.2.3.4; _CLI_DOMAIN=node.example.com; _CLI_NODE_ADDR=1.2.3.4; merge_env_defaults 0 >/dev/null 2>&1; echo "$PUBLIC_IP|$SUB_HOST|$NODE_ADDR|$DOMAIN"' 2>/dev/null)
if [ "$out" = '1.2.3.4|node.example.com|1.2.3.4|node.example.com' ]; then
  echo "PASS  改 IP/域名后 PUBLIC_IP/SUB_HOST/NODE_ADDR 正确重新派生"
else echo "FAIL  地址派生被旧 env 覆盖: got '$out'"; fail=1; fi
# c3) 旧 secrets 缺 HY2/AnyTLS/SUB_PATH 时必须补齐，不能写出空密码。
SG2="$TMP/legacy-secrets"; rm -rf "$SG2"; mkdir -p "$SG2"
printf 'SS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\n' >"$SG2/secrets"
PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SB_DIR="'"$SG2"'"; SECRETS="'"$SG2"'/secrets"; gen_secrets' >/dev/null 2>&1
if grep -qE '^HY2_PASSWORD=.+$' "$SG2/secrets" && grep -qE '^ANYTLS_PASSWORD=.+$' "$SG2/secrets" && grep -qE '^SUB_PATH=/.+$' "$SG2/secrets"; then
  echo "PASS  旧 secrets 自动补齐 HY2/AnyTLS 密码与 SUB_PATH"
else echo "FAIL  旧 secrets 仍写出空密码/空订阅路径"; fail=1; fi
# d) detect_net 在纯 IPv6(ip -4 route get 失败)时不能被 set -e 静默打断, 要走到 die 提示
#    unset PUBLIC_IP: 顶部 export 了 1.2.3.4, 不清掉 detect_net 会短路、测不到这条路径
out=$(unset PUBLIC_IP INTERFACE; PYTHON="$PYTHON_BIN" bash -c '
  source ./install.sh >/dev/null 2>&1
  set -euo pipefail
  curl(){ return 1; }; ip(){ return 2; }          # 模拟纯 IPv6: curl -4 与 ip -4 route 全失败
  die(){ echo "REACHED_DIE"; exit 9; }
  detect_net' 2>&1)
case "$out" in
  *REACHED_DIE*) echo "PASS  detect_net 探测失败时走到 die 提示(未被 set -e 静默退出)" ;;
  *) echo "FAIL  detect_net 疑似被 set -e 静默打断(应出现 REACHED_DIE): '$out'"; fail=1 ;;
esac
# e) do_install 必须先 merge_env_defaults 再 gen_secrets: 否则自定义 SS_METHOD/TLS_SNI/ENABLE_OBFS
#    会在“默认值”下被误判, 重装时错误重生成密钥/证书或把已关的混淆又打开。
merge_line=$(grep -n 'merge_env_defaults "${RESTORING:-0}"' install.sh | head -1 | cut -d: -f1)
gen_line=$(grep -n '^  gen_secrets$' install.sh | tail -1 | cut -d: -f1)
if [ -n "$merge_line" ] && [ -n "$gen_line" ] && [ "$merge_line" -lt "$gen_line" ]; then
  echo "PASS  do_install 先合并已有 env 再生成密钥(自定义 SS_METHOD/TLS_SNI 不被默认值误判)"
else echo "FAIL  merge_env_defaults 晚于 gen_secrets ($merge_line vs $gen_line)"; fail=1; fi
# f) 该顺序的实际效果: env 里 SS_METHOD=256 + ENABLE_OBFS=0 时, 已有 32 字节 SS 密钥不能重生成,
#    已有关闭的混淆不能被重新打开。
SG="$TMP/secrets-order"; rm -rf "$SG"; mkdir -p "$SG"
cat >"$SG/secrets" <<'E'
HY2_PASSWORD=pw1
ANYTLS_PASSWORD=pw2
SUB_PATH=/sub.yaml
SUB_B64_PATH=/sub.txt
PANEL_PATH=/panel.html
SS_PASSWORD="MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="
OBFS_PASSWORD=keepme
E
cat >"$SG/env" <<'E'
SS_METHOD=2022-blake3-aes-256-gcm
ENABLE_OBFS=0
E
out=$(unset SS_METHOD ENABLE_OBFS; SG="$SG" PYTHON="$PYTHON_BIN" bash -c 'set -euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="$SG"; SECRETS="$SG/secrets"; ENVFILE="$SG/env"; merge_env_defaults >/dev/null 2>&1; gen_secrets >/dev/null 2>&1; load_secrets
  printf "%s|%s|%s" "$SS_METHOD" "$(ss_key_bytes "$SS_PASSWORD")" "${OBFS_PASSWORD:-}"' 2>/dev/null)
if [ "$out" = "2022-blake3-aes-256-gcm|32|" ]; then
  echo "PASS  重装按 env 的 SS_METHOD/ENABLE_OBFS 复用密钥, 不误生成也不复活混淆"
else echo "FAIL  重装密钥/混淆被默认值误改: got '$out'"; fail=1; fi
# g) 自定义订阅证书路径必须持久化, 否则重装/单独 panel 会退回 /etc/sing-box/sub.* 并悄悄关掉 443
CP="$TMP/cert-persist"; rm -rf "$CP"; mkdir -p "$CP"
out=$(CP="$CP" PYTHON="$PYTHON_BIN" bash -c 'set -euo pipefail; source ./install.sh >/dev/null 2>&1
  ENVFILE="$CP/env"; SECRETS="$CP/no-secrets"; SUB_CERT=/etc/sing-box/custom-fullchain.pem; SUB_KEY=/etc/sing-box/custom-key.pem
  SUB_HOST=1.2.3.4; PUBLIC_IP=1.2.3.4; INTERFACE=eth0; NODE_ADDR=1.2.3.4
  write_env >/dev/null 2>&1; SUB_CERT=""; SUB_KEY=""; load_node_env
  printf "%s|%s" "$SUB_CERT" "$SUB_KEY"' 2>/dev/null)
if [ "$out" = "/etc/sing-box/custom-fullchain.pem|/etc/sing-box/custom-key.pem" ]; then
  echo "PASS  SUB_CERT/SUB_KEY 写入 env 并可重新读取"
else echo "FAIL  自定义证书路径未持久化: got '$out'"; fail=1; fi

echo
echo "=== 4k) SSH 加固 do_harden(防锁死护栏 + 回滚) ==="
# do_harden 是全脚本唯一能把用户锁在 SSH 门外的函数, 这里覆盖它的 4 条安全性质。
# 路径全部指到临时目录(AKEYS/SSHD_CONFIG/SSHD_DROPIN_DIR), 不碰本机真实 SSH 配置。
HD="$TMP/harden"
# 公共 stub: 让 do_harden 在无 systemd/无 sshd 的 Windows 上也能跑到关键分支
HSTUB='detect_os(){ PKG=apt; }; systemctl(){ return 0; }; apt-get(){ return 0; }; export DEBIAN_FRONTEND=""'
# $1=场景名 $2=authorized_keys 内容 $3=sshd_config 内容 $4=sshd -t 结果(0/1)
harden_run() {
  rm -rf "$HD"; mkdir -p "$HD/dropin"
  printf '%s' "$2" > "$HD/authorized_keys"
  printf '%s' "$3" > "$HD/sshd_config"
  PYTHON="$PYTHON_BIN" bash -c '
    set +euo pipefail
    source ./install.sh >/dev/null 2>&1
    '"$HSTUB"'
    sshd(){ return '"$4"'; }
    AKEYS="'"$HD"'/authorized_keys"
    SSHD_CONFIG="'"$HD"'/sshd_config"
    SSHD_DROPIN_DIR="'"$HD"'/dropin"
    do_harden >/dev/null 2>&1
    echo "rc=$?"' 2>/dev/null
}
VALIDKEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI test@host
'
INCLUDE_CFG='Include /etc/ssh/sshd_config.d/*.conf
PasswordAuthentication yes
'
DROPIN="$HD/dropin/00-singbox-harden.conf"

# (1) 最关键: 没有有效公钥时必须拒绝, 且不能留下任何 drop-in(否则重启 sshd 就锁死)
rc=$(harden_run "nokey" "# just a comment, no key
" "$INCLUDE_CFG" 0)
if [ "$rc" != "rc=0" ] && [ ! -f "$DROPIN" ]; then
  echo "PASS  do_harden 无有效公钥时拒绝加固且不写 drop-in(防锁死)"
else echo "FAIL  do_harden 无公钥时未拒绝或已写 drop-in ($rc, dropin存在=$([ -f "$DROPIN" ] && echo yes || echo no))"; fail=1; fi

# (2) 空 authorized_keys 同样要拒绝
rc=$(harden_run "empty" "" "$INCLUDE_CFG" 0)
if [ "$rc" != "rc=0" ] && [ ! -f "$DROPIN" ]; then
  echo "PASS  do_harden 空 authorized_keys 时拒绝加固"
else echo "FAIL  do_harden 空公钥文件未拒绝 ($rc)"; fail=1; fi

# (3) 有公钥 + sshd -t 通过: 应写入 4 条关键指令
rc=$(harden_run "ok" "$VALIDKEY" "$INCLUDE_CFG" 0)
if [ -f "$DROPIN" ] \
   && grep -q '^PasswordAuthentication no' "$DROPIN" \
   && grep -q '^PubkeyAuthentication yes' "$DROPIN" \
   && grep -q '^KbdInteractiveAuthentication no' "$DROPIN" \
   && grep -q '^PermitRootLogin prohibit-password' "$DROPIN"; then
  echo "PASS  do_harden 有公钥时写入 drop-in 且四条指令齐全"
else echo "FAIL  do_harden drop-in 内容不正确 ($rc)"; [ -f "$DROPIN" ] && cat "$DROPIN"; fail=1; fi

# (4) sshd -t 校验不过: 必须回滚删掉 drop-in 并非零退出(否则 reload 后锁死)
rc=$(harden_run "badcfg" "$VALIDKEY" "$INCLUDE_CFG" 1)
if [ "$rc" != "rc=0" ] && [ ! -f "$DROPIN" ]; then
  echo "PASS  do_harden sshd -t 不过时回滚 drop-in 并报错退出"
else echo "FAIL  do_harden 校验失败未回滚 ($rc, dropin存在=$([ -f "$DROPIN" ] && echo yes || echo no))"; fail=1; fi

# (5) 主文件无 Include 时走兜底: 改主文件并留备份; 校验不过要把主文件还原回去
rc=$(harden_run "noinclude" "$VALIDKEY" "PasswordAuthentication yes
" 1)
if [ "$rc" != "rc=0" ] && ! grep -q '^PasswordAuthentication no' "$HD/sshd_config" 2>/dev/null; then
  echo "PASS  do_harden 无 Include 兜底改主文件, 校验失败后还原主文件"
else echo "FAIL  do_harden 兜底分支未还原主文件 ($rc)"; sed -n '1,5p' "$HD/sshd_config" 2>/dev/null; fail=1; fi

echo
echo "=== 4l) 机型协议组合开关 ENABLE_HY2 / SS_UDP(对齐文档「按机型选协议组合」) ==="
# 默认: 三协议齐全
render 'render_singbox_config' > "$TMP/sb_all.json"
if python -c "import json,sys; d=json.load(open(sys.argv[1])); t=[i['tag'] for i in d['inbounds']]; sys.exit(0 if 'hy2-in' in t else 1)" "$TMP/sb_all.json" 2>/dev/null; then
  echo "PASS  默认含 hy2-in 入站"; else echo "FAIL  默认应含 hy2-in"; fail=1; fi
# ENABLE_HY2=0: 服务端不应有 hy2 入站, 且 JSON 仍合法
out=$(ENABLE_HY2=0 render 'render_singbox_config')
if printf '%s' "$out" | python -c "import json,sys; d=json.load(sys.stdin); t=[i['tag'] for i in d['inbounds']]; sys.exit(0 if ('hy2-in' not in t and 'anytls-in' in t and 'ss-in' in t) else 1)" 2>/dev/null; then
  echo "PASS  ENABLE_HY2=0 服务端去掉 hy2-in 且 JSON 合法(其余协议保留)"
else echo "FAIL  ENABLE_HY2=0 服务端配置不正确"; fail=1; fi
# ENABLE_HY2=0: 订阅 YAML 不应有 Hysteria2 节点, 代理组也不能引用它(否则 mihomo 报错)
out=$(ENABLE_HY2=0 render 'render_subscription_yaml')
if ! printf '%s' "$out" | grep -q 'Hysteria2'; then
  echo "PASS  ENABLE_HY2=0 订阅不含 Hysteria2(节点与代理组均已去掉)"
else echo "FAIL  ENABLE_HY2=0 订阅仍残留 Hysteria2"; fail=1; fi
if printf '%s' "$out" | grep -q '"AnyTLS"' && printf '%s' "$out" | grep -q '"SS2022"'; then
  echo "PASS  ENABLE_HY2=0 其余节点仍在订阅内"; else echo "FAIL  ENABLE_HY2=0 误删了其它节点"; fail=1; fi
# ENABLE_HY2=0: 通用分享链接不应有 hysteria2://
out=$(ENABLE_HY2=0 render 'render_share_links')
if ! printf '%s' "$out" | grep -q 'hysteria2://'; then
  echo "PASS  ENABLE_HY2=0 分享链接不含 hysteria2://"; else echo "FAIL  分享链接仍含 hysteria2://"; fail=1; fi
# SS_UDP=0: TCP-only 稳定版, 订阅应写 udp: false
out=$(SS_UDP=0 render 'render_subscription_yaml')
if printf '%s' "$out" | grep -A6 '"SS2022"' | grep -q 'udp: false'; then
  echo "PASS  SS_UDP=0 订阅 SS2022 写成 udp: false"; else echo "FAIL  SS_UDP=0 未生效"; fail=1; fi
out=$(render 'render_subscription_yaml')
if printf '%s' "$out" | grep -A6 '"SS2022"' | grep -q 'udp: true'; then
  echo "PASS  默认 SS2022 仍是 udp: true"; else echo "FAIL  默认 SS udp 不应变"; fail=1; fi
# SS_UDP=0 服务端必须真的不收 UDP: 只改订阅等于"客户端不走、端口还开着", 清洗敏感机风险仍在
out=$(SS_UDP=0 render 'render_singbox_config')
if printf '%s' "$out" | python -c "
import sys,json; d=json.load(sys.stdin)
ss=[i for i in d['inbounds'] if i['tag']=='ss-in'][0]
sys.exit(0 if ss.get('network')=='tcp' else 1)" 2>/dev/null; then
  echo "PASS  SS_UDP=0 服务端 ss-in 加 network:tcp(真的不收 UDP)"
else echo "FAIL  SS_UDP=0 服务端仍收 UDP"; fail=1; fi
out=$(render 'render_singbox_config')
if printf '%s' "$out" | python -c "
import sys,json; d=json.load(sys.stdin)
ss=[i for i in d['inbounds'] if i['tag']=='ss-in'][0]
sys.exit(0 if 'network' not in ss else 1)" 2>/dev/null; then
  echo "PASS  默认 ss-in 不限制 network(TCP+UDP)"; else echo "FAIL  默认不该限制 SS network"; fail=1; fi
# AnyTLS 订阅节点必须有 udp: true 和 client-fingerprint(与手搓文档模板一致);
# 缺 udp 会让 mihomo 默认不走 UDP, AnyTLS 作为 HY2 替补时 UDP 流量静默失败
out=$(render 'render_subscription_yaml')
if printf '%s' "$out" | grep -A8 '"AnyTLS"' | grep -q 'udp: true' \
   && printf '%s' "$out" | grep -A8 '"AnyTLS"' | grep -q 'client-fingerprint: chrome'; then
  echo "PASS  AnyTLS 节点含 udp: true 与 client-fingerprint(对齐文档模板)"
else echo "FAIL  AnyTLS 节点缺 udp/client-fingerprint"; fail=1; fi

echo
echo "=== 4m) SS2022 密钥长度随 SS_METHOD 自适应(改方法不再让 check 失败) ==="
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  r=""
  for m in 2022-blake3-aes-128-gcm 2022-blake3-aes-256-gcm 2022-blake3-chacha20-poly1305; do
    SS_METHOD=$m; k=$(gen_ss_password)
    [ "$(ss_key_bytes "$k")" = "$(ss_need_bytes)" ] || r="$r BAD:$m"
  done
  # 同方法重跑必须判定为一致(否则会无谓地重新生成密钥、把客户端踢下线)
  SS_METHOD=2022-blake3-aes-128-gcm; k=$(gen_ss_password)
  [ "$(ss_key_bytes "$k")" = "$(ss_need_bytes)" ] || r="$r SAME_METHOD_MISDETECT"
  # 换成 256 位方法必须判定为不一致(触发重新生成)
  SS_METHOD=2022-blake3-aes-256-gcm
  [ "$(ss_key_bytes "$k")" != "$(ss_need_bytes)" ] || r="$r CHANGE_NOT_DETECTED"
  echo "${r:-OK}"' 2>/dev/null)
if [ "$out" = "OK" ]; then
  echo "PASS  SS 密钥长度与 SS_METHOD 匹配; 同方法不误重生成, 换方法能检出"
else echo "FAIL  SS 密钥长度逻辑有问题: $out"; fail=1; fi

echo
echo "=== 4n) doctor/status 订阅探测必须带 Host 头(否则健康机误报) ==="
# nginx 是双 server 结构: 默认 server(server_name _)一律 404, 订阅 server 绑 IPv6-safe Host 值。
# 不带 Host 的 curl 会命中默认 server 拿到 404, 让每台正常机器都报"订阅本机不可达"。
if grep -qF -- '-H "Host: $(url_host "$SUB_HOST")"' install.sh && grep -qF '127.0.0.1$SUB_PATH' install.sh; then
  echo "PASS  doctor/status 订阅探测带 Host 头"; else echo "FAIL  doctor/status 订阅探测缺 Host 头(健康机会误报不可达)"; fail=1; fi
# 确认 nginx 确实是"默认 server 404 + 订阅 server 绑 IPv6-safe Host"这个结构(上面结论的前提)
if grep -q 'server_name _;' install.sh && grep -q 'server_name \$sub_server_name;' install.sh; then
  echo "PASS  nginx 双 server 结构成立(默认404 + 订阅绑 SUB_HOST)"; else echo "FAIL  nginx server 结构与预期不符"; fail=1; fi
# 服务名兼容: Debian/Ubuntu 是 vnstat/cron, RHEL 系是 vnstatd/crond。
# 只认一个名字会让 RHEL 机器的 status/doctor 永远显示"未运行"。
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  systemctl(){ case "${2:-}" in vnstatd|crond) printf active;; *) printf inactive;; esac; }
  svc_active vnstat vnstatd && printf A || printf B
  svc_active cron crond && printf C || printf D
  svc_active network && printf E || printf F')
if [ "$out" = "ACF" ]; then
  echo "PASS  服务名兼容: vnstatd/crond 也判为运行中, 真没跑才报 inactive"
else echo "FAIL  svc_active 服务名兼容异常: $out"; fail=1; fi

echo
echo "=== 4o) ENABLE_OBFS=0 能在已装机器上真正关闭 HY2 混淆 ==="
OBT="$TMP/obfs"; rm -rf "$OBT"; mkdir -p "$OBT"
printf 'SS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\nOBFS_PASSWORD="oldobfs123"\nSUB_B64_PATH=/b.txt\nPANEL_PATH=/p.html\nSUB_PATH=/s.yaml\n' > "$OBT/secrets.env"
out=$(ENABLE_OBFS=0 PYTHON="$PYTHON_BIN" bash -c '
  set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$OBT"'"; SECRETS="'"$OBT"'/secrets.env"
  gen_secrets >/dev/null 2>&1
  echo "OBFS=[$OBFS_PASSWORD]"' 2>/dev/null)
if [ "$out" = "OBFS=[]" ] && grep -q '^OBFS_PASSWORD=$' "$OBT/secrets.env"; then
  echo "PASS  ENABLE_OBFS=0 清空 OBFS_PASSWORD 并原子重写 secrets(混淆真的关掉)"
else echo "FAIL  ENABLE_OBFS=0 未能关闭混淆: $out"; fail=1; fi
# 默认(ENABLE_OBFS=1)不能误删已有 obfs 密码
printf 'SS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\nOBFS_PASSWORD="keepme123"\nSUB_B64_PATH=/b.txt\nPANEL_PATH=/p.html\nSUB_PATH=/s.yaml\n' > "$OBT/secrets.env"
out=$(PYTHON="$PYTHON_BIN" bash -c '
  set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$OBT"'"; SECRETS="'"$OBT"'/secrets.env"
  gen_secrets >/dev/null 2>&1
  echo "OBFS=[$OBFS_PASSWORD]"' 2>/dev/null)
if [ "$out" = "OBFS=[keepme123]" ]; then
  echo "PASS  默认不误删已有 OBFS_PASSWORD"; else echo "FAIL  默认误改了 obfs 密码: $out"; fail=1; fi

echo
echo "=== 4p) CF-VLESS 一键路径已下线(旧状态不复活) ==="
# 即使环境里还留着旧 CF_* 变量, 订阅也不能出现 CF/VLESS 节点。
out=$(CF_HOSTNAME=cf.example.com CF_VLESS_UUID=11111111-1111-1111-1111-111111111111 CF_WS_PATH=/w CF_NAME=CF-TEST-WS CF_VERIFIED=1 \
  PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; render_subscription_yaml' 2>/dev/null)
if printf '%s' "$out" | grep -qE 'CF-TEST-WS|vless'; then
  echo "FAIL  旧 CF 变量仍能进入订阅"; fail=1
else echo "PASS  旧 CF 变量被忽略, 订阅不含 CF/VLESS"; fi
out=$(CF_HOSTNAME=cf.example.com CF_VLESS_UUID=u PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; render_share_links' 2>/dev/null)
if printf '%s' "$out" | grep -q 'cf.example.com'; then echo "FAIL  分享链接仍含旧 CF 节点"; fail=1; else echo "PASS  分享链接不含旧 CF 节点"; fi
# do_cf 不带 off: 只解释下线, 不安装任何东西
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; do_cf' 2>&1)
case "$out" in *"已下线"*) echo "PASS  do_cf 提示一键路径已下线" ;; *) echo "FAIL  do_cf 缺下线提示: $out"; fail=1 ;; esac

grep -qF 'modprobe tcp_bbr' install.sh && grep -qF 'BBR_MODULE_CONF=/etc/modules-load.d/singbox-bbr.conf' install.sh \
  && echo "PASS  BBR 模块即时加载并持久化" || { echo "FAIL  BBR 模块加载持久化缺失"; fail=1; }
# 订阅 TLS: 443 默认 server 必须黑洞(444), 订阅 server 才挂证书
grep -qF 'return 444;' install.sh && grep -qF 'listen 443 ssl;' install.sh \
  && echo "PASS  nginx 443 默认 server 黑洞 + 订阅 443 ssl 接线在位" || { echo "FAIL  443 HTTPS 订阅接线缺失"; fail=1; }

echo
echo "=== 4q) EXPIRE_AT 不再捏造安装日+365天 ==="
if ! grep -q "365 days" install.sh; then
  echo "PASS  脚本中已无 +365 天的假到期日兜底"; else echo "FAIL  仍有 +365 天捏造逻辑"; fail=1; fi
out=$(render 'render_header ""')
if printf '%s' "$out" | grep -q 'expire=0'; then
  echo "PASS  EXPIRE_AT 留空 -> expire=0(客户端视为无到期)"; else echo "FAIL  空 EXPIRE_AT 未回退 expire=0: $out"; fail=1; fi
out=$(render 'render_header "2026-12-31 23:59:59 +0800"')
if printf '%s' "$out" | grep -q 'expire=1798732799'; then
  echo "PASS  EXPIRE_AT 有值时仍正常换算时间戳"; else echo "FAIL  有值时换算异常"; fail=1; fi

echo
echo "=== 4q2) 非法日期/限额给中文提示而不是 Python traceback ==="
# 正则只能校验"长得像日期"; 2026-02-30 这类不存在的日历日以前会在 render_header 里
# 抛 ValueError traceback, 用户看不懂, 也不知道是哪个参数错了。
out=$(render 'render_header "2026-02-30 00:00:00 +0800"' 2>&1)
if printf '%s' "$out" | grep -q 'EXPIRE_AT 不是合法日期' && ! printf '%s' "$out" | grep -q 'Traceback'; then
  echo "PASS  非法日历日给出中文提示且无 traceback"
else echo "FAIL  非法日期仍抛 traceback: $(printf '%s' "$out" | head -2)"; fail=1; fi
out=$(render 'LIMIT_GB=abc; render_header ""' 2>&1)
if printf '%s' "$out" | grep -q 'LIMIT_GB 不是合法数字' && ! printf '%s' "$out" | grep -q 'Traceback'; then
  echo "PASS  非法 LIMIT_GB 给出中文提示且无 traceback"
else echo "FAIL  非法 LIMIT_GB 仍抛 traceback: $(printf '%s' "$out" | head -2)"; fail=1; fi

echo
echo "=== 4q3) 传统 SS cipher 的分享链接按 SIP002 编码 ==="
# SIP022 的 2022-* 用 method:password; 传统 AEAD/stream 方法必须 base64url(method:password)。
# 直接写 ss://aes-256-gcm:secret@... 在只认 SIP002 的客户端里会导入失败。
LINKS_LEGACY="$(ANYTLS_OK=0 ENABLE_HY2=0 SS_METHOD=aes-256-gcm SS_PASSWORD=secret render render_share_links)"
if printf '%s' "$LINKS_LEGACY" | python -c "
import base64, sys
line = [l for l in sys.stdin.read().splitlines() if l.startswith('ss://')][0]
u = line.split('://',1)[1].split('@',1)[0]
print(base64.urlsafe_b64decode(u + '=' * (-len(u) % 4)).decode())
" 2>/dev/null | grep -qx 'aes-256-gcm:secret'; then
  echo "PASS  传统 cipher 的 ss:// userinfo 是 base64url(method:password)"
else echo "FAIL  传统 cipher 分享链接格式错误: $LINKS_LEGACY"; fail=1; fi

echo
echo "=== 4q4) 运维命令回归: 随机密码可见 / admin 重启 / warp/update/ACME/3.6 ==="
grep -qF '本次看板登录密码' install.sh \
  && echo "PASS  菜单随机看板密码会打印给用户" \
  || { echo "FAIL  菜单随机密码不可见"; fail=1; }
grep -qF 'systemctl restart singbox-admin' install.sh \
  && echo "PASS  改 ADMIN_PORT 后重启 admin 服务" \
  || { echo "FAIL  admin 改端口不重启"; fail=1; }
awk '/^do_warp\(\)/,/^}/' install.sh | grep -qF 'hydrate_legacy_runtime_state' \
  && echo "PASS  do_warp 会先回填旧 env 缺失的端口/SNI" \
  || { echo "FAIL  do_warp 缺少状态回填"; fail=1; }
awk '/^do_update\(\)/,/^}/' install.sh | grep -qF 'config_nginx' \
  && echo "PASS  do_update 在订阅路径变化时重配 nginx" \
  || { echo "FAIL  do_update 路径变化不重配 nginx"; fail=1; }
grep -qF 'acme-challenge' install.sh \
  && echo "PASS  nginx 配置保留 ACME HTTP-01 路径" \
  || { echo "FAIL  缺少 ACME 路径, 证书续期会失败"; fail=1; }
if grep -qE 'subprocess\.run\(.*capture_output|subprocess\.run\(.*text=True' install.sh; then
  echo "FAIL  install.sh 仍有 Python 3.7+ 专有参数(RHEL 8 的 3.6 会崩)"; fail=1
else echo "PASS  内嵌脚本兼容 Python 3.6(capture_output/text=True 已移除)"; fi
awk '/^config_sysctl\(\)/,/^}/' install.sh | grep -qF 'rm -f "$BBR_MODULE_CONF"' \
  && echo "PASS  ENABLE_BBR=0 会清理 modules-load 残留" \
  || { echo "FAIL  ENABLE_BBR=0 仍留 modules-load"; fail=1; }

echo
echo "=== 4q5) hydrate_legacy_runtime_state 无公网 IP 也能回填端口 ==="
# warp off 是应急命令, 不能依赖 detect_net; hydrate 必须能在没有 PUBLIC_IP 时
# 仍从旧订阅 YAML 回填 HY2/AnyTLS/SS 端口与 SNI, 否则 warp off 会用默认端口重写配置。
HYD="$TMP/hydrate"; rm -rf "$HYD"; mkdir -p "$HYD/www"
printf 'HY2_PASSWORD=pw1\nANYTLS_PASSWORD=pw2\nSS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\nSUB_PATH=/sub.yaml\n' > "$HYD/secrets"
printf 'LIMIT_GB=200\n' > "$HYD/env"
cat > "$HYD/www/sub.yaml" <<'Y'
proxies:
  - name: "Hysteria2"
    type: hysteria2
    server: 1.2.3.4
    port: 8443
    sni: old.example.com
  - name: "AnyTLS"
    type: anytls
    server: 1.2.3.4
    port: 9443
    sni: old.example.com
  - name: "SS2022"
    type: ss
    server: 1.2.3.4
    port: 10443
    cipher: 2022-blake3-aes-128-gcm
proxy-groups:
  - name: "🚀 节点选择"
Y
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail
  # 顶层 export 了 HY2_PORT/PUBLIC_IP 等公共测试参数, 会变成 _CLI_* 而跳过 hydrate;
  # 这个用例要模拟"老 env 什么都没有", 先清掉。
  unset HY2_PORT ANYTLS_PORT SS_PORT TLS_SNI PUBLIC_IP NODE_ADDR
  source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$HYD"'"; SECRETS="'"$HYD"'/secrets"; ENVFILE="'"$HYD"'/env"; WWW="'"$HYD"'/www"
  load_secrets; load_node_env; hydrate_legacy_runtime_state
  printf "%s|%s|%s|%s" "$HY2_PORT" "$ANYTLS_PORT" "$SS_PORT" "$TLS_SNI"' 2>/dev/null)
out="${out//$'\r'/}"
if [ "$out" = "8443|9443|10443|old.example.com" ]; then
  echo "PASS  hydrate 在无公网 IP 时仍回填端口/SNI"
else echo "FAIL  hydrate 未正确回填: got '$out'"; fail=1; fi
rm -rf "$HYD"

echo
echo "=== 4r) 纯 IPv6 机支持(ipv6/DNS/URI 方括号) ==="
V6ENV='PUBLIC_IP=2001:db8::1 IS_IPV6=1 NODE_ADDR=2001:db8::1'
out=$(env $V6ENV PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; render_subscription_yaml' 2>/dev/null)
if printf '%s' "$out" | grep -q '^ipv6: true'; then
  echo "PASS  纯 IPv6 机订阅写 ipv6: true(否则 mihomo 禁用 AAAA 解析, 照抄会连不上)"
else echo "FAIL  IPv6 机订阅仍是 ipv6: false"; fail=1; fi
if printf '%s' "$out" | grep -q '^  ipv6: true'; then
  echo "PASS  纯 IPv6 机 DNS 段同步 ipv6: true(否则节点域名解析不到 AAAA)"
else echo "FAIL  DNS 段未跟随 ipv6 开关"; fail=1; fi
if printf '%s' "$out" | grep -q 'RULE-SET,meta-private-ip,DIRECT,no-resolve' \
   && ! printf '%s' "$out" | grep -q '^  - IP-CIDR6,'; then
  echo "PASS  私有 IPv6 由 meta-private-ip 覆盖, 不再维护手写 IP-CIDR6 规则"
else echo "FAIL  IPv6 分流仍依赖手写规则"; fail=1; fi
out=$(env $V6ENV PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; render_share_links' 2>/dev/null)
if printf '%s' "$out" | grep -q '@\[2001:db8::1\]:443' && ! printf '%s' "$out" | grep -q '@2001:db8::1:443'; then
  echo "PASS  分享链接给 IPv6 字面量加了方括号(RFC 3986)"; else echo "FAIL  IPv6 URI 未加方括号, 链接会解析错"; fail=1; fi
# NODE_ADDR 传域名时应原样使用(纯 IPv6 机推荐做法, 避免客户端对 v6 字面量支持不佳)
out=$(env PUBLIC_IP=2001:db8::1 IS_IPV6=1 NODE_ADDR=node6.example.com PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; render_subscription_yaml' 2>/dev/null)
if printf '%s' "$out" | grep -q 'server: node6.example.com'; then
  echo "PASS  NODE_ADDR 可用域名作节点地址"; else echo "FAIL  NODE_ADDR 域名未生效"; fail=1; fi
# IPv4 默认不能受影响
out=$(render 'render_subscription_yaml')
if printf '%s' "$out" | grep -q '^ipv6: false' \
   && printf '%s' "$out" | grep -q '^  ipv6: false' \
   && printf '%s' "$out" | grep -q 'RULE-SET,meta-cn-ip,DIRECT,no-resolve' \
   && ! printf '%s' "$out" | grep -q 'IP-CIDR6'; then
  echo "PASS  IPv4 机行为不变(ipv6:false + 七条 MRS 规则 + 无 IPv6 手写规则)"
else echo "FAIL  IPv4 默认行为被改动"; fail=1; fi

# 订阅 URL 和 Host 必须使用 IPv6 方括号，否则 URL 语法无效且 nginx 命中默认 404 server。
out=$(PUBLIC_IP=2001:db8::1 SUB_HOST=2001:db8::1 SUB_PATH=/sub.yaml PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; subscription_url')
if [ "$out" = 'http://[2001:db8::1]/sub.yaml' ]; then
  echo "PASS  IPv6 订阅 URL 使用方括号"
else echo "FAIL  IPv6 订阅 URL 格式错误: $out"; fail=1; fi
out=$(SUB_HOST=2001:db8::1 PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; url_host "$SUB_HOST"')
if [ "$out" = '[2001:db8::1]' ]; then
  echo "PASS  IPv6 HTTP Host/server_name 使用方括号"
else echo "FAIL  IPv6 Host 格式错误: $out"; fail=1; fi

echo
echo "=== 4s) 状态文件字面量解析 / WARP 地址拆分 / 失败状态 ==="
# 状态文件曾被 source，备份或被篡改的文件能以 root 身份执行。合法旧格式仍需兼容。
ST="$TMP/state-load"; rm -rf "$ST"; mkdir -p "$ST"
cat >"$ST/secrets.env" <<'ENVEOF'
HY2_PASSWORD=abc123
ANYTLS_PASSWORD=def456
VLESS_UUID=11111111-1111-1111-1111-111111111111
REALITY_PRIVATE_KEY=private_key
REALITY_PUBLIC_KEY=public_key
REALITY_SHORT_ID=abcdef0123456789
SUB_PATH=/sub.yaml
SUB_B64_PATH=/sub.txt
PANEL_PATH=/panel.html
SS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="
OBFS_PASSWORD=obfs123
ENVEOF
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SECRETS="'"$ST"'/secrets.env"; load_secrets; printf "%s|%s|%s" "$HY2_PASSWORD" "$SS_PASSWORD" "$PANEL_PATH"' 2>/dev/null)
if [ "$out" = 'abc123|MTIzNDU2Nzg5MGFiY2RlZg==|/panel.html' ]; then
  echo "PASS  合法旧 secrets 格式按字面量兼容读取"
else echo "FAIL  合法 secrets 未正确读取: $out"; fail=1; fi
printf 'HY2_PASSWORD=$(touch %s/pwned)\n' "$ST" > "$ST/malicious.env"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SECRETS="'"$ST"'/malicious.env"; load_secrets' >/dev/null 2>&1; then
  echo "FAIL  恶意状态文件意外被接受"; fail=1
elif [ -e "$ST/pwned" ]; then
  echo "FAIL  恶意状态文件执行了 shell"; fail=1
else echo "PASS  恶意状态文件被拒且不会执行 shell"; fi

# wgcf 新版本会将两种地址写在同一 Address 行；提取后必须得到两个独立 CIDR。
cat >"$ST/wgcf-profile.conf" <<'WGEOF'
[Interface]
PrivateKey = cHJpdmtleTEyMw==
Address = 172.16.0.2/32, 2606:4700:110:8a36::2/128
WGEOF
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; parse_wgcf_addresses "'"$ST"'/wgcf-profile.conf"; printf "%s|%s" "$WARP_ADDR_V4" "$WARP_ADDR_V6"' 2>/dev/null)
if [ "$out" = '172.16.0.2/32|2606:4700:110:8a36::2/128' ]; then
  echo "PASS  wgcf 单行双地址正确拆分为 IPv4/IPv6"
else echo "FAIL  wgcf 单行地址拆分错误: $out"; fail=1; fi

# update/restart 必须传播失败，而不是输出成功退出码 0。
UT="$TMP/update-state"; rm -rf "$UT"; mkdir -p "$UT"; : > "$UT/secrets"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SECRETS="'"$UT"'/secrets"; curl(){ return 1; }; do_update' >/dev/null 2>&1; then
  echo "FAIL  do_update 吞掉下载失败"; fail=1
else echo "PASS  do_update 正确传播下载失败"; fi
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; CF_ENV="'"$UT"'/no-cf"; systemctl(){ return 1; }; do_restart' >/dev/null 2>&1; then
  echo "FAIL  do_restart 吞掉服务失败"; fail=1
else echo "PASS  do_restart 正确传播服务失败"; fi

# 菜单包装必须让动作内部真正启用 errexit，且返回菜单后恢复调用方原来的 shell 选项。
MENU_MARK="$TMP/menu-errexit"; rm -f "$MENU_MARK"
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
  action(){ false; touch "'"$MENU_MARK"'"; }; run_menu_action action >/dev/null 2>&1; case $- in *e*) printf ON;; *) printf OFF;; esac' 2>/dev/null)
if [ "$out" = OFF ] && [ ! -e "$MENU_MARK" ]; then
  echo "PASS  菜单动作内部 errexit 生效且恢复调用方选项"
else
  echo "FAIL  菜单错误传播/选项恢复异常: $out"; fail=1
fi

# 已持有维护锁时第二个修改动作必须被拒，避免并发快照互相覆盖。
if command -v flock >/dev/null 2>&1; then
  LK="$TMP/maint-lock"; rm -rf "$LK"; mkdir -p "$LK"
  (
    PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SB_DIR="'"$LK"'"; MAINT_LOCK_WAIT=2; with_maintenance_lock bash -c "sleep 3"' >/dev/null 2>&1
  ) & lock_pid=$!
  sleep 0.3
  if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SB_DIR="'"$LK"'"; MAINT_LOCK_WAIT=1; with_maintenance_lock true' >/dev/null 2>&1; then
    echo "FAIL  维护锁未阻止并发修改"; fail=1
  else
    echo "PASS  维护锁阻止并发修改"
  fi
  wait "$lock_pid" 2>/dev/null || true
  if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SB_DIR="'"$LK"'"; MAINT_LOCK_WAIT=1; with_maintenance_lock true; with_maintenance_lock true' >/dev/null 2>&1; then
    echo "PASS  维护动作完成后释放锁，可在同一菜单进程连续运行"
  else
    echo "FAIL  维护锁完成后未释放"; fail=1
  fi
else
  echo "skip  (未安装 flock, 跳过维护锁并发测试)"
fi

echo
echo "=== 4t) 状态文件失败必须传播(不再静默续跑) ==="
# load_secrets/load_node_env 的末尾赋值曾把 load_state_file 的返回码改成 0,
# 导致 12 处 `load_* || die "…为保护现有节点拒绝继续"` 全是死代码:
# 半截读取的凭证会被 gen_secrets 当成"缺失"重新生成并写回, 订阅路径/密码静默换新。
SP="$TMP/state-prop"; rm -rf "$SP"; mkdir -p "$SP"
printf 'HY2_PASSWORD=pw1\nSS_PASSWORD="@bad@"\nSUB_PATH=/sub-real.yaml\n' > "$SP/secrets-bad"
printf 'HY2_PASSWORD=pw1\nSS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\nSUB_PATH=/sub-real.yaml\n' > "$SP/secrets-ok"
printf 'LIMIT_GB=200\nENABLE_HY2=yes\n' > "$SP/env-bad"
printf 'LIMIT_GB=200\nENABLE_HY2=1\n' > "$SP/env-ok"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SECRETS="'"$SP"'/secrets-bad"; load_secrets' >/dev/null 2>&1; then
  echo "FAIL  load_secrets 遇非法值仍返回 0(护栏失效)"; fail=1
else echo "PASS  load_secrets 非法值时返回非 0"; fi
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SP"'/env-bad"; load_node_env' >/dev/null 2>&1; then
  echo "FAIL  load_node_env 遇非法值仍返回 0(护栏失效)"; fail=1
else echo "PASS  load_node_env 非法值时返回非 0"; fi
# 合法文件仍必须正常读取(不能为了传播返回码把正常路径也判成失败)
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SECRETS="'"$SP"'/secrets-ok"; ENVFILE="'"$SP"'/env-ok"
  load_secrets && load_node_env && printf "%s|%s|%s" "$HY2_PASSWORD" "$LIMIT_GB" "$ENABLE_HY2"' 2>/dev/null)
if [ "$out" = "pw1|200|1" ]; then echo "PASS  合法状态文件仍能正常读取(返回 0)"; else echo "FAIL  合法状态文件读取异常: $out"; fail=1; fi
# 非法 secrets 时 gen_secrets 必须失败退出, 且不得改写文件(否则订阅路径/密码被静默换掉)
cp "$SP/secrets-bad" "$SP/secrets-bad.before"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; SB_DIR="'"$SP"'"; SECRETS="'"$SP"'/secrets-bad"; gen_secrets' >/dev/null 2>&1; then
  echo "FAIL  非法 secrets 时 gen_secrets 仍返回成功"; fail=1
elif cmp -s "$SP/secrets-bad.before" "$SP/secrets-bad"; then
  echo "PASS  非法 secrets 时 gen_secrets 失败且不改写文件"
else
  echo "FAIL  非法 secrets 时文件仍被改写(凭证/订阅路径被静默轮换)"; fail=1
fi
# ENABLE_BBR/ENABLE_UFW 必须能持久化并读回(否则关过一次 BBR, 重装又会被打开)
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  ENVFILE="'"$SP"'/env-bbr"; SB_DIR="'"$SP"'"
  PUBLIC_IP=1.2.3.4; SUB_HOST=1.2.3.4; NODE_ADDR=1.2.3.4; INTERFACE=eth0; EXPIRE_VALUE=""
  ENABLE_BBR=0; ENABLE_UFW=1
  write_env >/dev/null 2>&1
  ENABLE_BBR=""; ENABLE_UFW=""
  load_node_env >/dev/null 2>&1
  printf "%s|%s" "$ENABLE_BBR" "$ENABLE_UFW"' 2>/dev/null)
if [ "$out" = "0|1" ]; then echo "PASS  ENABLE_BBR/ENABLE_UFW 写入 env 并可读回"; else echo "FAIL  ENABLE_BBR/ENABLE_UFW 未持久化: $out"; fail=1; fi
# 用户按 README 手动往 env 里加这两个键时不能被判成"未识别键"
printf 'LIMIT_GB=200\nENABLE_BBR=1\nENABLE_UFW=0\n' > "$SP/env-manual"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; ENVFILE="'"$SP"'/env-manual"; load_node_env' >/dev/null 2>&1; then
  echo "PASS  env 里手动写 ENABLE_BBR/ENABLE_UFW 不再报未识别键"
else echo "FAIL  env 里手动写 ENABLE_BBR/ENABLE_UFW 被判非法"; fail=1; fi
rm -rf "$SP"

echo
echo "=== 4u) 换 IP / 域名回填不再把旧 IP 当域名 ==="
# 旧 env 的 SUB_HOST 是"旧 IP", 它同样满足 SUB_HOST != PUBLIC_IP。
# 若当域名升格成 DOMAIN, SUB_HOST 会被 elif 分支钉死在旧 IP, 订阅 URL 从此拉不到
# (节点 server: 已换成新 IP), 是最难排查的半坏状态。
MT="$TMP/merge-ip"; rm -rf "$MT"; mkdir -p "$MT"
printf 'LIMIT_GB=200\nSUB_HOST="203.0.113.10"\nPUBLIC_IP="203.0.113.10"\nDOMAIN=""\nNODE_ADDR="203.0.113.10"\nINTERFACE=eth0\n' > "$MT/env"
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  ENVFILE="'"$MT"'/env"
  PUBLIC_IP=198.51.100.20; SUB_HOST=198.51.100.20; INTERFACE=eth1; NODE_ADDR=198.51.100.20
  unset _CLI_PUBLIC_IP _CLI_SUB_HOST _CLI_NODE_ADDR _CLI_DOMAIN _CLI_INTERFACE
  merge_env_defaults >/dev/null 2>&1
  printf "%s|%s|%s|%s" "$PUBLIC_IP" "$SUB_HOST" "$DOMAIN" "$NODE_ADDR"' 2>/dev/null)
if [ "$out" = "198.51.100.20|198.51.100.20||198.51.100.20" ]; then
  echo "PASS  换 IP 后 SUB_HOST/NODE_ADDR 跟随新 IP, DOMAIN 不被旧 IP 污染"
else echo "FAIL  换 IP 后地址派生错误: got '$out'"; fail=1; fi
# 纯 IPv6 机同样: 旧 SUB_HOST 是 IPv6 字面量, 不能被当成域名
printf 'LIMIT_GB=200\nSUB_HOST="2001:db8::1"\nPUBLIC_IP="2001:db8::1"\nDOMAIN=""\nNODE_ADDR="2001:db8::1"\n' > "$MT/env6"
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  ENVFILE="'"$MT"'/env6"
  PUBLIC_IP=2001:db8::99; SUB_HOST=2001:db8::99; NODE_ADDR=2001:db8::99
  unset _CLI_PUBLIC_IP _CLI_SUB_HOST _CLI_NODE_ADDR _CLI_DOMAIN
  merge_env_defaults >/dev/null 2>&1
  printf "%s|%s|%s" "$SUB_HOST" "$DOMAIN" "$NODE_ADDR"' 2>/dev/null)
if [ "$out" = "2001:db8::99||2001:db8::99" ]; then
  echo "PASS  IPv6 机换 IP 后地址正确跟随, DOMAIN 不被 v6 字面量污染"
else echo "FAIL  IPv6 换 IP 地址派生错误: got '$out'"; fail=1; fi
# 但真正的域名仍然要被反向回填成 DOMAIN(修复不能把功能一起改掉)
printf 'LIMIT_GB=200\nSUB_HOST="node.example.com"\nPUBLIC_IP="203.0.113.10"\nDOMAIN=""\n' > "$MT/envd"
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  ENVFILE="'"$MT"'/envd"; PUBLIC_IP=198.51.100.20; SUB_HOST=198.51.100.20
  unset _CLI_PUBLIC_IP _CLI_SUB_HOST _CLI_DOMAIN
  merge_env_defaults >/dev/null 2>&1
  printf "%s|%s" "$SUB_HOST" "$DOMAIN"' 2>/dev/null)
if [ "$out" = "node.example.com|node.example.com" ]; then
  echo "PASS  旧 env 只存域名的场景仍能反向补出 DOMAIN"
else echo "FAIL  域名反向回填被误伤: got '$out'"; fail=1; fi
# 改 DOMAIN 时: NODE_ADDR 正好是旧域名(用户当初跟着域名填的)应跟随新域名;
# 独立域名/IP 是刻意的连接入口, 不能被顺手改掉。
printf 'LIMIT_GB=200\nDOMAIN="old.example.com"\nSUB_HOST="old.example.com"\nPUBLIC_IP="203.0.113.10"\nNODE_ADDR="old.example.com"\n' > "$MT/env-follow"
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  ENVFILE="'"$MT"'/env-follow"; PUBLIC_IP=198.51.100.20; DOMAIN=new.example.com; _CLI_DOMAIN=new.example.com
  merge_env_defaults >/dev/null 2>&1
  printf "%s|%s" "$SUB_HOST" "$NODE_ADDR"' 2>/dev/null)
if [ "$out" = "new.example.com|new.example.com" ]; then
  echo "PASS  改 DOMAIN 时 NODE_ADDR 跟随旧域名一起更新"
else echo "FAIL  改 DOMAIN 后 NODE_ADDR 仍指向旧域名: got '$out'"; fail=1; fi
printf 'LIMIT_GB=200\nDOMAIN="old.example.com"\nSUB_HOST="old.example.com"\nPUBLIC_IP="203.0.113.10"\nNODE_ADDR="node2.example.com"\n' > "$MT/env-keep"
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  ENVFILE="'"$MT"'/env-keep"; PUBLIC_IP=198.51.100.20; DOMAIN=new.example.com; _CLI_DOMAIN=new.example.com
  merge_env_defaults >/dev/null 2>&1
  printf "%s" "$NODE_ADDR"' 2>/dev/null)
if [ "$out" = "node2.example.com" ]; then
  echo "PASS  独立 NODE_ADDR 不会被改 DOMAIN 顺手覆盖"
else echo "FAIL  独立 NODE_ADDR 被误改: got '$out'"; fail=1; fi
rm -rf "$MT"

echo
echo "=== 4v) ENABLE_OBFS=0 时渲染不再复活混淆 ==="
# 渲染只看 OBFS_PASSWORD 是否为空, 而 do_warp/do_update 这类不经过 gen_secrets 的重渲染
# 会带着 secrets 里的旧密码, 把服务端混淆悄悄打开(客户端订阅里没有 -> 节点连不上)。
OB2="$TMP/obfs-render"; rm -rf "$OB2"; mkdir -p "$OB2"
printf 'HY2_PASSWORD=pw1\nANYTLS_PASSWORD=pw2\nSS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\nOBFS_PASSWORD=abc123\nSUB_PATH=/s.yaml\n' > "$OB2/secrets"
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$OB2"'"; SECRETS="'"$OB2"'/secrets"
  PUBLIC_IP=1.2.3.4; NODE_ADDR=1.2.3.4; SS_METHOD=2022-blake3-aes-128-gcm; ANYTLS_OK=1
  ENABLE_OBFS=0; ENABLE_HY2=1
  load_secrets >/dev/null 2>&1
  printf "cfg=%s sub=%s lnk=%s" \
    "$(render_singbox_config | grep -c salamander)" \
    "$(render_subscription_yaml | grep -c obfs)" \
    "$(render_share_links | grep -c obfs)"' 2>/dev/null)
if [ "$out" = "cfg=0 sub=0 lnk=0" ]; then
  echo "PASS  ENABLE_OBFS=0 时 config/订阅/分享链接都不含 obfs"
else echo "FAIL  ENABLE_OBFS=0 仍渲染出混淆: $out"; fail=1; fi
# 默认(ENABLE_OBFS=1)必须照常写 obfs, 不能把开关改成"永远关"
out=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
  SB_DIR="'"$OB2"'"; SECRETS="'"$OB2"'/secrets"
  PUBLIC_IP=1.2.3.4; NODE_ADDR=1.2.3.4; SS_METHOD=2022-blake3-aes-128-gcm; ANYTLS_OK=1
  ENABLE_OBFS=1; ENABLE_HY2=1
  load_secrets >/dev/null 2>&1
  printf "cfg=%s sub=%s lnk=%s" \
    "$(render_singbox_config | grep -c salamander)" \
    "$(render_subscription_yaml | grep -c obfs)" \
    "$(render_share_links | grep -c obfs)"' 2>/dev/null)
if [ "$out" = "cfg=1 sub=2 lnk=1" ]; then
  echo "PASS  ENABLE_OBFS=1 时混淆仍正常渲染(开关双向生效)"
else echo "FAIL  ENABLE_OBFS=1 渲染异常: $out"; fail=1; fi
rm -rf "$OB2"

echo
echo "=== 4w) 启用 443 HTTPS 后 80 强制跳转(不再明文下发凭证) ==="
NT="$TMP/nginx-tls"; rm -rf "$NT"; mkdir -p "$NT/sb" "$NT/www" "$NT/nginx/snippets" "$NT/nginx/conf.d"
: > "$NT/sb/server.crt"; : > "$NT/sb/server.key"; : > "$NT/sb/sub.crt"; : > "$NT/sb/sub.key"
printf 'events{}\nhttp {\n}\n' > "$NT/nginx/nginx.conf"
gen_nginx_conf() {
  PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1
    SB_DIR="'"$NT"'/sb"; WWW="'"$NT"'/www"
    NGINX_SNIPPET="'"$NT"'/nginx/snippets/s.conf"; NGINX_CONF="'"$NT"'/nginx/conf.d/00-sub.conf"
    NGINX_MAIN="'"$NT"'/nginx/nginx.conf"; NGINX_DEFAULT_SITE="'"$NT"'/nginx/nosite"
    NGINX_DEFAULT_CONF="'"$NT"'/nginx/nodefault"; PANEL_MAP="'"$NT"'/nomap"
    SUB_PATH=/sub.yaml; SUB_B64_PATH=/b.txt; PANEL_PATH=/p.html; EXPIRE_VALUE=""; LIMIT_GB=200
    ANYTLS_OK=1; ENABLE_HY2=1; '"$1"'
    nginx(){ return 0; }; systemctl(){ return 0; }; config_nginx >/dev/null 2>&1'
}
gen_nginx_conf 'DOMAIN=node.example.com; SUB_HOST=node.example.com; SUB_TLS=auto; ip(){ return 1; }'
if grep -q 'return 308 https://\$host\$request_uri' "$NT/nginx/conf.d/00-sub.conf"; then
  echo "PASS  启用 443 时订阅/看板 location 注入 80->443 强制跳转"
else echo "FAIL  启用 443 后 80 仍明文下发订阅"; fail=1; fi
if [ "$(grep -c 'return 308' "$NT/nginx/conf.d/00-sub.conf")" = 3 ]; then
  echo "PASS  跳转覆盖 Clash/通用/看板三个 location"
else echo "FAIL  跳转未覆盖全部敏感 location: $(grep -c 'return 308' "$NT/nginx/conf.d/00-sub.conf") 处"; fail=1; fi
gen_nginx_conf 'DOMAIN=""; SUB_HOST=1.2.3.4; SUB_TLS=0; ip(){ return 1; }'
if grep -q 'return 308' "$NT/nginx/conf.d/00-sub.conf"; then
  echo "FAIL  纯 HTTP 部署不应出现 308 跳转(会把用户跳到一个不存在的 https)"; fail=1
else echo "PASS  未启用 443 时不注入跳转(纯 HTTP 部署行为不变)"; fi
rm -rf "$NT"

echo
echo "=== 4x) 应急命令不被无关依赖卡住 + 证书/公钥判定修正 ==="
# warp off 是出问题时的应急动作, 完全不需要公网 IP。以前 detect_net 在 off 分支之前,
# API 探测失败的机器连"关掉分流"都做不到(直接 die 在"无法探测公网 IP")。
WT2="$TMP/warp-off"; rm -rf "$WT2"; mkdir -p "$WT2"
printf 'HY2_PASSWORD=pw1\nANYTLS_PASSWORD=pw2\nSS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\nSUB_PATH=/s.yaml\n' > "$WT2/secrets"
printf 'LIMIT_GB=200\nINTERFACE=eth0\nCOUNT_MODE=tx\nSUB_HOST=1.2.3.4\nPUBLIC_IP=1.2.3.4\nNODE_ADDR=1.2.3.4\n' > "$WT2/env"
printf 'WARP_PRIVATE_KEY=a2V5\nWARP_ADDR_V4=172.16.0.2/32\nWARP_ADDR_V6=2606::2/128\nWARP_SITES=openai\n' > "$WT2/warp.env"
printf '{"inbounds":[{"tag":"ss-in"}],"outbounds":[{"type":"direct","tag":"direct"}]}' > "$WT2/config.json"
rc=$(PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
  SB_DIR="'"$WT2"'"; SECRETS="'"$WT2"'/secrets"; ENVFILE="'"$WT2"'/env"; WARP_ENV="'"$WT2"'/warp.env"
  ANYTLS_OK=0; SS_METHOD=2022-blake3-aes-128-gcm
  curl(){ return 1; }; ip(){ return 2; }              # 模拟公网 IP 探测完全失败
  sing-box(){ return 0; }; systemctl(){ return 0; }   # 桩: 只验证不依赖真实服务
  ( do_warp off ) >/dev/null 2>&1; echo $?' 2>/dev/null)
if [ "$rc" = "0" ] && [ ! -f "$WT2/warp.env" ]; then
  echo "PASS  warp off 在公网 IP 探测失败时仍能关闭并删除 warp.env"
else echo "FAIL  warp off 仍被 detect_net 卡住: rc=$rc, warp.env存在=$([ -f "$WT2/warp.env" ] && echo yes || echo no)"; fail=1; fi
rm -rf "$WT2"

# 证书 subject 带额外 RDN(OpenSSL 3 输出 "CN=www.bing.com, O=SomeOrg")时,
# 直接从 CN 截到行尾会把 ", O=..." 当 CN, 于是每次 install 都静默重建自签证书。
CT="$TMP/cert-cn"; rm -rf "$CT"; mkdir -p "$CT"
if command -v openssl >/dev/null 2>&1; then
  MSYS2_ARG_CONV_EXCL="*" openssl req -x509 -nodes -newkey rsa:2048 \
    -keyout "$(cygpath -w "$CT/key.pem" 2>/dev/null || printf '%s' "$CT/key.pem")" \
    -out "$(cygpath -w "$CT/cert.pem" 2>/dev/null || printf '%s' "$CT/cert.pem")" \
    -days 3650 -subj "/CN=www.bing.com/O=SomeOrg" >/dev/null 2>&1
  if [ -s "$CT/cert.pem" ]; then
    cp "$CT/cert.pem" "$CT/server.crt"; cp "$CT/key.pem" "$CT/server.key"
    if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
      SB_DIR="'"$CT"'"; TLS_SNI=www.bing.com; cert_needs_regen' >/dev/null 2>&1; then
      echo "FAIL  CN 相同但被判需要重建(CN 解析被 O 字段污染)"; fail=1
    else echo "PASS  证书带额外 RDN 时 CN 仍正确解析, 不会每次重装重建"; fi
  else echo "skip  (openssl 未生成测试证书)"; fi
else echo "skip  (未安装 openssl, 跳过证书 CN 测试)"; fi
rm -rf "$CT"

# authorized_keys 里公钥带 options(from= / restrict, / command=)是常见写法,
# 只匹配行首会误判成"没有公钥"而拒绝加固。
HD2="$TMP/harden-opts"; rm -rf "$HD2"; mkdir -p "$HD2/dropin"
printf 'Include /etc/ssh/sshd_config.d/*.conf\n' > "$HD2/sshd_config"
harden_opts_rc() {
  printf '%s\n' "$1" > "$HD2/authorized_keys"
  rm -f "$HD2/dropin/00-singbox-harden.conf"
  PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
    detect_os(){ PKG=apt; }; systemctl(){ return 0; }; apt-get(){ return 0; }; sshd(){ return 0; }
    AKEYS="'"$HD2"'/authorized_keys"; SSHD_CONFIG="'"$HD2"'/sshd_config"; SSHD_DROPIN_DIR="'"$HD2"'/dropin"
    ( do_harden ) >/dev/null 2>&1; echo $?' 2>/dev/null
}
if [ "$(harden_opts_rc 'restrict,command="/bin/true" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI t@h')" = "0" ] \
   && [ -f "$HD2/dropin/00-singbox-harden.conf" ]; then
  echo "PASS  harden 接受带 options 前缀的 authorized_keys"
else echo "FAIL  harden 仍拒绝带 options 前缀的公钥"; fail=1; fi
if [ "$(harden_opts_rc 'from="1.2.3.4" ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAB t@h')" = "0" ]; then
  echo "PASS  harden 接受 from= 限定来源的公钥"
else echo "FAIL  harden 拒绝 from= 前缀公钥"; fail=1; fi
# FIDO2 安全钥匙的类型名带 @openssh.com(sk-ssh-ed25519@openssh.com), 也是合法公钥;
# 按 sk-ssh-ed25519 这种前缀匹配会把它漏掉, 硬件钥匙用户会被误判成"没有公钥"而无法加固。
if [ "$(harden_opts_rc 'sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIAAA t@h')" = "0" ] \
   && [ "$(harden_opts_rc 'sk-ecdsa-sha2-nistp256@openssh.com AAAAInNrLWVjZHNhLXNoYTItbmlzdHAyNTZAb3BlbnNzaC5jb20AAAAIbmlzdHAyNTYAAABBBBB t@h')" = "0" ]; then
  echo "PASS  harden 接受 FIDO2 sk-*@openssh.com 安全钥匙"
else echo "FAIL  harden 拒绝 FIDO2 sk-* 公钥"; fail=1; fi
# 注释/无效内容仍必须被拒(修复不能把防锁死护栏一起放宽)
if [ "$(harden_opts_rc '# ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI commented')" != "0" ] \
   && [ ! -f "$HD2/dropin/00-singbox-harden.conf" ]; then
  echo "PASS  harden 仍拒绝只有注释、没有真实公钥的 authorized_keys"
else echo "FAIL  防锁死护栏被放宽(注释行被当成公钥)"; fail=1; fi
rm -rf "$HD2"

echo
echo "=== 4y) 重启存活校验 / update 提交点 / admin 端口校验 / doctor 提示 ==="
# Type=simple 服务 restart 返回 0 后仍可能立刻退出; 成功路径必须再确认 is-active,
# 否则会把"启动即挂"报成成功, 还会把回滚备份删掉。
RS="$TMP/restart-alive"; rm -rf "$RS"; mkdir -p "$RS"
echo '{"old":1}' > "$RS/config.json"; echo '{"new":1}' > "$RS/new.json"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
  SB_DIR="'"$RS"'"; systemctl(){ case "$1" in restart) return 0;; is-active) return 3;; *) return 0;; esac; }
  apply_singbox_config "'"$RS"'/new.json"; rc=$?
  [ "$rc" -ne 0 ] && grep -q old "'"$RS"'/config.json" && exit 0
  exit 1' >/dev/null 2>&1; then
  echo "PASS  apply_singbox_config 重启后秒退会回滚旧配置并返回非0"
else echo "FAIL  apply_singbox_config 把启动即挂当成功"; fail=1; fi
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
  systemctl(){ case "$1" in restart) return 0;; is-active) return 3;; *) return 0;; esac; }
  do_restart' >/dev/null 2>&1; then
  echo "FAIL  do_restart 把启动即挂报成成功"; fail=1
else echo "PASS  do_restart 重启后服务未存活会报失败"; fi
# 模拟 Type=simple 延迟崩溃: restart 后立刻查 is-active 仍为 0, 经 sleep 观察窗后才变为 3;
# 若未等观察窗直接判成功会漏抓此类故障, 必须先 sleep 再 is-active 并回滚旧配置。
echo '{"old":1}' > "$RS/config.json"; echo '{"new":1}' > "$RS/new.json"
if PYTHON="$PYTHON_BIN" SB_ACTIVE_WAIT=1 bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
  SB_DIR="'"$RS"'"; slept=0; sleep(){ slept=1; }
  systemctl(){ case "$1" in restart) return 0;; is-active) [ "$slept" = 1 ] && return 3 || return 0;; *) return 0;; esac; }
  apply_singbox_config "'"$RS"'/new.json"; rc=$?
  [ "$rc" -ne 0 ] && [ "$slept" = 1 ] && grep -q old "'"$RS"'/config.json" && exit 0
  exit 1' >/dev/null 2>&1; then
  echo "PASS  apply_singbox_config 经观察窗抓到延迟崩溃并回滚旧配置"
else echo "FAIL  apply_singbox_config 未等待观察窗即检查 is-active"; fail=1; fi
rm -rf "$RS"

# do_update: 配置已切上线(提交点)之后订阅失败, 不能再回滚 secrets(否则线上密码与 secrets 不一致);
# 配置尚未落地前的失败仍必须回滚 secrets。
UP="$TMP/update-commit"; rm -rf "$UP"; mkdir -p "$UP/sb" "$UP/www"
printf 'SUB_PATH=/sub-old.yaml\nSS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\n' > "$UP/secrets"
printf 'LIMIT_GB=200\nEXPIRE_AT=""\nINTERFACE=eth0\nCOUNT_MODE=tx\nSUB_HOST="1.2.3.4"\nPUBLIC_IP="1.2.3.4"\nDOMAIN=""\nAIRPORT_NAME="US-01"\nNODE_ADDR="1.2.3.4"\nHY2_PORT=443\nANYTLS_PORT=4434\nSS_PORT=4435\nSS_METHOD=2022-blake3-aes-128-gcm\nTLS_SNI=www.bing.com\nSUB_TLS=auto\nENABLE_HY2=1\nENABLE_OBFS=1\nSS_UDP=1\n' > "$UP/env"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
  SB_DIR="'"$UP"'/sb"; WWW="'"$UP"'/www"; SECRETS="'"$UP"'/secrets"; ENVFILE="'"$UP"'/env"
  sing-box(){ if [ "$1" = version ]; then echo "sing-box version 1.13.0"; else return 0; fi; }
  systemctl(){ return 0; }; curl(){ return 0; }
  write_subscription(){ return 1; }
  do_update' >/dev/null 2>&1; then
  echo "FAIL  do_update 订阅失败应返回非0"; fail=1
elif grep -qE '^HY2_PASSWORD=[A-Za-z0-9]+$' "$UP/secrets" && grep -qE '^ANYTLS_PASSWORD=[A-Za-z0-9]+$' "$UP/secrets" \
     && grep -q '"anytls-in"' "$UP/sb/config.json"; then
  echo "PASS  update 配置生效后订阅失败不回滚 secrets(凭证与线上配置一致)"
else echo "FAIL  update 提交点后 secrets 被回滚, 与线上配置不一致"; fail=1; fi
printf 'SUB_PATH=/sub-old.yaml\nSS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\n' > "$UP/secrets"; rm -f "$UP/sb/config.json"
if PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
  SB_DIR="'"$UP"'/sb"; WWW="'"$UP"'/www"; SECRETS="'"$UP"'/secrets"; ENVFILE="'"$UP"'/env"
  sing-box(){ if [ "$1" = version ]; then echo "sing-box version 1.13.0"; else return 0; fi; }
  systemctl(){ return 0; }; curl(){ return 0; }
  write_singbox_config(){ return 1; }
  do_update' >/dev/null 2>&1; then
  echo "FAIL  do_update 配置失败应返回非0"; fail=1
elif ! grep -q '^HY2_PASSWORD=' "$UP/secrets"; then
  echo "PASS  update 配置未落地前失败仍回滚 secrets"
else echo "FAIL  update 配置失败后 secrets 未回滚"; fail=1; fi
rm -rf "$UP"

# do_admin: ADMIN_PORT 写盘前校验, 非法值不能写坏 admin.env(否则下次 load_admin_env 直接拒绝启动)
AD="$TMP/admin-port"; rm -rf "$AD"; mkdir -p "$AD"
printf 'HY2_PASSWORD=pw1\nANYTLS_PASSWORD=pw2\nSS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\nSUB_PATH=/s.yaml\n' > "$AD/secrets"
printf 'LIMIT_GB=200\nEXPIRE_AT=""\nINTERFACE=eth0\nCOUNT_MODE=tx\nSUB_HOST=1.2.3.4\nPUBLIC_IP=1.2.3.4\nNODE_ADDR=1.2.3.4\n' > "$AD/env"
admin_bad_port() {
  PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
    SB_DIR="'"$AD"'"; SECRETS="'"$AD"'/secrets"; ENVFILE="'"$AD"'/env"; ADMIN_ENV="'"$AD"'/admin.env"
    systemctl(){ return 0; }; python3(){ :; }
    _CLI_ADMIN_PORT="'"$1"'"
    ( do_admin ) >/dev/null 2>&1' >/dev/null 2>&1
}
if ! admin_bad_port 8088a && [ ! -e "$AD/admin.env" ] \
   && ! admin_bad_port 70000 && [ ! -e "$AD/admin.env" ] \
   && ! admin_bad_port 0 && [ ! -e "$AD/admin.env" ]; then
  echo "PASS  admin 拒绝非法/越界 ADMIN_PORT 且不写坏 admin.env"
else echo "FAIL  admin 非法端口未被拦或已写盘"; ls -l "$AD/admin.env" 2>/dev/null; fail=1; fi
rm -rf "$AD"

# doctor 的 ufw 提示必须跟随实际启用的协议(关掉的协议不再提示放行对应端口)
DR="$TMP/doctor-hint"; rm -rf "$DR"; mkdir -p "$DR/sb" "$DR/www"
printf 'HY2_PASSWORD=pw1\nANYTLS_PASSWORD=pw2\nSS_PASSWORD="MTIzNDU2Nzg5MGFiY2RlZg=="\nSUB_PATH=/s.yaml\n' > "$DR/secrets"
printf 'LIMIT_GB=200\nEXPIRE_AT=""\nINTERFACE=eth0\nCOUNT_MODE=tx\nSUB_HOST=1.2.3.4\nPUBLIC_IP=1.2.3.4\nNODE_ADDR=1.2.3.4\nHY2_PORT=443\nANYTLS_PORT=4434\nSS_PORT=4435\nSS_METHOD=2022-blake3-aes-128-gcm\nTLS_SNI=www.bing.com\nSUB_TLS=0\nENABLE_HY2=0\nENABLE_OBFS=1\nSS_UDP=0\n' > "$DR/env"
printf '{"inbounds":[{"tag":"ss-in"}]}' > "$DR/sb/config.json"
doctor_stub() {
  PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; set +e
    SB_DIR="'"$DR"'/sb"; WWW="'"$DR"'/www"; SECRETS="'"$DR"'/secrets"; ENVFILE="'"$DR"'/env"
    TRAFFIC_PY="'"$DR"'/nope.py"
    systemctl(){ printf active; }; sing-box(){ return 0; }; nginx(){ return 0; }
    ss(){ return 0; }; sysctl(){ echo 16777216; }; ufw(){ echo "Status: active"; }
    timedatectl(){ echo yes; }; curl(){ return 0; }
    do_doctor' 2>/dev/null
}
out="$(doctor_stub)"
if printf '%s\n' "$out" | grep 'ufw 已启用' | grep -qF '80/tcp、4435/tcp' \
   && ! printf '%s\n' "$out" | grep 'ufw 已启用' | grep -qE '4434|4435/udp|443/udp|443/tcp'; then
  echo "PASS  doctor ufw 提示按实际协议过滤(关闭 AnyTLS/HY2/UDP/HTTPS 不再提示对应端口)"
else echo "FAIL  doctor ufw 提示未按实际协议过滤"; printf '%s\n' "$out" | grep 'ufw 已启用'; fail=1; fi
sed -i 's/^SUB_TLS=0$/SUB_TLS=auto/' "$DR/env"
: > "$DR/sb/sub.crt"
out="$(doctor_stub)"
if printf '%s\n' "$out" | grep -qF '订阅证书只放了一半'; then
  echo "PASS  doctor 提示订阅证书只放一半(443 不会启用)"
else echo "FAIL  doctor 未提示证书半缺失"; fail=1; fi
rm -rf "$DR"

echo
echo "=== 5) 流量头 + 内嵌脚本 ==="
render 'render_header "2026-12-31 23:59:59 +0800"' > "$TMP/hdr.txt"
if grep -q 'add_header Subscription-Userinfo "upload=0; download=0; total=214748364800; expire=1798732799" always;' "$TMP/hdr.txt"; then
  echo "PASS  流量头格式+数值正确(200GB=214748364800, 到期戳1798732799)"; else echo "FAIL  header"; cat "$TMP/hdr.txt"; fail=1; fi

awk '/cat >"\$TRAFFIC_PY" <<.PYEOF.$/{f=1;next} /^PYEOF$/{f=0} f' install.sh > "$TMP/traffic_limit.py"
if [ -s "$TMP/traffic_limit.py" ] && python -m py_compile "$TMP/traffic_limit.py" 2>"$TMP/e"; then
  echo "PASS  内嵌 traffic_limit.py py_compile 通过"; else echo "FAIL  traffic py_compile"; cat "$TMP/e"; fail=1; fi
if python - "$TMP/traffic_limit.py" <<'PYT' 2>"$TMP/e"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("traffic_limit", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
assert m.STATE_DIR == "/var/lib/sing-box-node"
# os.path.join 在 Windows 开发机上会用反斜杠; 目标 Linux 上是正斜杠, 这里归一化后再比
assert m.QUOTA_FLAG.replace("\\", "/") == "/var/lib/sing-box-node/quota-stopped"
assert m.decide_enforcement(100, 100, True, False) == ("stop", True)
assert m.decide_enforcement(100, 100, False, False) == (None, False)
assert m.decide_enforcement(100, 100, False, True) == (None, True)
assert m.decide_enforcement(50, 100, False, True) == ("start", False)
assert m.decide_enforcement(50, 100, False, False) == (None, False)
# LIMIT_GB=0 => limit_bytes=0 表示"不限量", 不能被当成 0 字节配额而立刻永久停机
assert m.decide_enforcement(0, 0, True, False) == (None, False), "limit=0 在跑时不该停"
assert m.decide_enforcement(10**12, 0, True, False) == (None, False), "limit=0 无论用量多大都不该停"
assert m.decide_enforcement(0, 0, False, True) == ("start", False), "limit=0 应把此前配额停机的服务拉回来"
assert m.decide_enforcement(0, 0, False, False) == (None, False), "limit=0 不该拉起用户手动停的服务"
PYT
then echo "PASS  内嵌 traffic_limit.py 持久标记+手动停机状态机正确"; else echo "FAIL  traffic 状态机"; cat "$TMP/e"; fail=1; fi
if python - "$TMP/traffic_limit.py" <<'PYT' 2>"$TMP/e"
import importlib.util, os, sys, tempfile, types
spec = importlib.util.spec_from_file_location("traffic_limit", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
d = tempfile.mkdtemp()
flag = os.path.join(d, "quota-stopped")
open(flag, "w").close()
m.STATE_DIR = d; m.QUOTA_FLAG = flag; m.HEADER_PATH = os.path.join(d, "header")
m.load_env = lambda *a, **k: {"LIMIT_GB": "200", "INTERFACE": "eth0", "COUNT_MODE": "tx"}
m.current_month_used = lambda *a, **k: 0

def fake_run(args, **kwargs):
    if args and args[0] == "vnstat":
        return types.SimpleNamespace(returncode=0, stdout='{"interfaces": []}', stderr="")
    if args and args[0] == "systemctl":
        if args[1] == "reload":
            return types.SimpleNamespace(returncode=0, stdout="", stderr="")
        if args[1] == "start":
            return types.SimpleNamespace(returncode=1, stdout="", stderr="")
        if args[1] == "is-active":
            return types.SimpleNamespace(returncode=1, stdout="", stderr="")
    return types.SimpleNamespace(returncode=0, stdout="", stderr="")
m.subprocess.run = fake_run
m.main()
assert os.path.exists(flag), "start 失败后不应删除 quota-stopped 标记"
PYT
then echo "PASS  traffic_limit 配额恢复失败时保留标记、下轮重试"; else echo "FAIL  traffic start 失败未保留标记"; cat "$TMP/e"; fail=1; fi
# doctor 用 TRAFFIC_DRY_RUN=1 只读试运行: 超额时不能真的停 sing-box, 也不能改流量头/打标记
if python - "$TMP/traffic_limit.py" <<'PYT' 2>"$TMP/e"
import importlib.util, os, sys, tempfile, types
spec = importlib.util.spec_from_file_location("traffic_limit_dry", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
d = tempfile.mkdtemp()
m.load_env = lambda *a, **k: {"LIMIT_GB": "1", "INTERFACE": "eth0", "COUNT_MODE": "tx"}
m.current_month_used = lambda *a, **k: 5 * 1024 ** 3     # 5GB > 1GB, 正常必须停机
m.HEADER_PATH = os.path.join(d, "header.conf")
m.STATE_DIR = d
m.QUOTA_FLAG = os.path.join(d, "quota-stopped")
calls = []
def fake_run(args, **kwargs):
    calls.append(list(args))
    return types.SimpleNamespace(returncode=0, stdout='{"interfaces": []}', stderr="")
m.subprocess.run = fake_run
os.environ["TRAFFIC_DRY_RUN"] = "1"
m.main()
assert not os.path.exists(m.HEADER_PATH), "dry-run 不应写流量头"
assert not os.path.exists(m.QUOTA_FLAG), "dry-run 不应打配额标记"
assert not any("stop" in c for c in calls), f"dry-run 不应停服务: {calls}"
assert not any("reload" in c for c in calls), f"dry-run 不应 reload nginx: {calls}"
# 去掉 dry-run 后同样的输入必须真的停机 + 打标记(证明上面的"没动"不是因为它啥也没干)
os.environ.pop("TRAFFIC_DRY_RUN", None)
calls.clear()
m.main()
assert os.path.exists(m.HEADER_PATH), "真实运行应写流量头"
assert any(c[:3] == ["systemctl", "stop", "sing-box"] for c in calls), calls
assert os.path.exists(m.QUOTA_FLAG), "超额应打配额标记"
PYT
then echo "PASS  doctor 限流试运行只读(不停服务/不改流量头), 真实运行仍会停机"; else echo "FAIL  TRAFFIC_DRY_RUN 未生效"; cat "$TMP/e"; fail=1; fi
if python - "$TMP/traffic_limit.py" <<'PYT' 2>"$TMP/e"
import importlib.util, sys, datetime
spec = importlib.util.spec_from_file_location("traffic_limit", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
f = m.current_month_used
now = datetime.datetime(2026, 7, 27)
# 自然月: 命中当前 year/month 桶
nat = {"interfaces": [{"name": "eth0", "traffic": {"month": [
    {"date": {"year": 2026, "month": 6}, "rx": 100, "tx": 200},
    {"date": {"year": 2026, "month": 7}, "rx": 300, "tx": 400}]}}]}
assert f(nat, "eth0", "tx", now) == 400
assert f(nat, "eth0", "rx+tx", now) == 700
assert f(nat, "eth0", "max", now) == 400
# MonthRotate: 当前自然月无对应桶, 退回最后一个(当前账期)桶, 不再恒为 0
rot = {"interfaces": [{"name": "eth0", "traffic": {"month": [
    {"date": {"year": 2026, "month": 6}, "rx": 100, "tx": 200}]}}]}
assert f(rot, "eth0", "tx", now) == 200, "MonthRotate 账期桶应退回最后一个, 不是 0"
# 边界: 网卡不存在返回 None; 无月桶返回 0
assert f({"interfaces": []}, "eth0", "tx", now) is None
assert f({"interfaces": [{"name": "eth0", "traffic": {"month": []}}]}, "eth0", "tx", now) == 0
PYT
then echo "PASS  内嵌 traffic_limit.py 账期桶匹配(自然月命中/MonthRotate 退回/边界)"; else echo "FAIL  traffic 账期桶"; cat "$TMP/e"; fail=1; fi
if grep -q 'server_name _;' install.sh && grep -q 'listen 80 default_server' install.sh; then
  echo "PASS  nginx 使用默认 404 server + 订阅精确 server"; else echo "FAIL  nginx 双 server 静态检查"; fail=1; fi

echo
echo "=== 6) 输入校验 validate_inputs ==="
# 在干净子shell里用 env 覆盖变量后调用 validate_inputs;die 会以非0退出
run_validate() { env "$@" PYTHON="$PYTHON_BIN" bash -c 'set +euo pipefail; source ./install.sh >/dev/null 2>&1; validate_inputs'; }
ok_case()   { if run_validate "$@" >/dev/null 2>&1; then echo "PASS  $D"; else echo "FAIL  $D"; fail=1; fi; }
bad_case()  { if run_validate "$@" >/dev/null 2>&1; then echo "FAIL  $D(应被拒却通过)"; fail=1; else echo "PASS  $D"; fi; }

D="默认参数通过校验";      ok_case  -u EXPIRE_AT -u DOMAIN
D="合法 EXPIRE_AT 通过";   ok_case  EXPIRE_AT="2026-12-31 23:59:59 +0800"
D="缺时区 EXPIRE_AT 被拒"; bad_case EXPIRE_AT="2026-12-31 23:59:59"
D="不存在的日历日被拒";    bad_case EXPIRE_AT="2026-02-30 00:00:00 +0800"
D="仅日期 EXPIRE_AT 被拒"; bad_case EXPIRE_AT="2026-12-31"
D="非数字端口被拒";        bad_case HY2_PORT="abc"
D="超范围端口被拒";        bad_case SS_PORT="70000"
D="端口重复被拒";          bad_case HY2_PORT="4435"
D="非法 SNI 被拒";         bad_case TLS_SNI="a;rm -rf"
D="非法 SUB_TLS 被拒";     bad_case SUB_TLS="on"
D="非法 LIMIT_GB 被拒";    bad_case LIMIT_GB="abc"
D="非法 COUNT_MODE 被拒";  bad_case COUNT_MODE="bogus"
D="非法布尔开关被拒(yes)"; bad_case ENABLE_HY2="yes"
D="非法布尔开关被拒(true)"; bad_case ENABLE_BBR="true"
D="合法布尔开关通过";      ok_case  ENABLE_BBR=0 ENABLE_UFW=1
D="含引号 AIRPORT_NAME 被拒"; bad_case AIRPORT_NAME='bad"name'
D="相对证书路径被拒";      bad_case SUB_CERT="relative.pem"
D="含 .. 的证书路径被拒";  bad_case SUB_KEY="/etc/ssl/../key.pem"
D="合法证书路径通过";      ok_case  SUB_CERT="/etc/sing-box/fullchain.pem" SUB_KEY="/etc/sing-box/key.pem"
D="SUB_TLS=1 缺域名被拒";  bad_case SUB_TLS="1"
D="SUB_TLS=1 缺证书被拒";  bad_case SUB_TLS="1" DOMAIN="node.example.com"
# 订阅 HTTPS 占用 443/tcp 时, TCP 节点不能也抢 443(否则 nginx -t 必失败)
mkdir -p "$SB_DIR"; : > "$SB_DIR/sub.crt"; : > "$SB_DIR/sub.key"
D="HTTPS 订阅时 AnyTLS 抢 443 被拒"; bad_case SUB_TLS="auto" DOMAIN="node.example.com" ANYTLS_PORT="443"
D="HTTPS 订阅时 SS 抢 443 被拒";     bad_case SUB_TLS="auto" DOMAIN="node.example.com" SS_PORT="443"
rm -f "$SB_DIR/sub.crt" "$SB_DIR/sub.key"

echo
# 测试会往 $TMP 写二十多个临时目录/文件。全部通过时把它们清掉, 免得每跑一次就
# 在 /tmp 里积一堆 sbtest/migrate/install-tx…; 有失败则保留现场便于排查。
cleanup_tmp() {
  local p
  for p in \
    "$TMP/sbtest" "$TMP/migrate" "$TMP/sub-atomic" "$TMP/publish-tx" \
    "$TMP/setd" "$TMP/set-preserve" "$TMP/pptest" "$TMP/ap2" "$TMP/aptest" \
    "$TMP/bktest" "$TMP/bk-custom" "$TMP/rsttest" "$TMP/restore-good" \
    "$TMP/install-tx" "$TMP/wsctest" "$TMP/state-load" "$TMP/state-prop" \
    "$TMP/secrets-order" "$TMP/cert-persist" "$TMP/update-state" "$TMP/maint-lock" \
    "$TMP/obfs" "$TMP/harden" "$TMP/merge-ip" "$TMP/obfs-render" "$TMP/nginx-tls" \
    "$TMP/warp-off" "$TMP/cert-cn" "$TMP/harden-opts" "$TMP/__pycache__" \
    "$TMP/restart-alive" "$TMP/update-commit" "$TMP/admin-port" "$TMP/doctor-hint" \
    "$TMP/e" "$TMP/hdr.txt" "$TMP/traffic_limit.py" "$TMP/sub.yaml" "$TMP/sub2.yaml" \
    "$TMP/mergeenv.env" "$TMP/merge-address.env"; do
    rm -rf "$p" 2>/dev/null || true
  done
  rm -f ./_sbadmin_test.py 2>/dev/null || true
  rm -rf ./__pycache__ 2>/dev/null || true
}

if [ "$fail" = 0 ]; then
  echo "==== ALL TESTS PASS ===="
  cleanup_tmp
  echo "临时产物已清理($TMP); 有失败时会保留现场便于排查"
else
  echo "==== SOME TESTS FAILED ===="
  echo "临时产物保留在 $TMP 便于排查"
fi
exit $fail

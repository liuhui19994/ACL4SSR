#!/usr/bin/env python3
"""从 Clash/domain/*.yaml 生成 OpenClash 覆写模块 Clash/openclash-overwrite.ini。

新增一个规则类别时只需要：
  1. 建 Clash/<Name>.list 和 Clash/domain/<Name>.yaml
  2. 在下面 GROUPS 里加一行出口组
  3. 跑本脚本 → ninja commit

用法:
  python3 scripts/gen-overwrite.py            # 用当前 HEAD sha 生成
  python3 scripts/gen-overwrite.py --sha <sha>  # 指定 sha（仓库外调用时用）

设计约束（改了会静默失效，别动）:
  - 文件必须有 [YAML] 段头，否则 OpenClash 忽略整份内容
  - rules 必须写 +rules:（前置插入）；写 rules: 会整体替换机场订阅的全部规则
  - behavior: domain 配 payload: 的 yaml，不能配纯文本 .list
  - url 必须锁 commit-sha，main 有 CDN 缓存
"""
import argparse
import pathlib
import subprocess
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
DOMAIN_DIR = REPO / "Clash" / "domain"
OUT = REPO / "Clash" / "openclash-overwrite.ini"

# yaml 文件名 -> provider key 与出口策略组。顺序即规则顺序（越前优先级越高）。
# FCM 必须排在 Google 前面，否则推送流量会被商店/账号规则抢走。
# key 沿用用户现有 OpenClash 模块里的命名（oc_google_fcm / oc_taiwan_media 用下划线），
# 改名会在路由器上残留旧 path 文件，不要为了"整齐"去动它。
GROUPS = [
    ("GoogleFCM", "oc_google_fcm", "🇺🇲 美国节点"),
    ("TikTok", "oc_tiktok", "🇯🇵 日本节点"),
    ("Muse", "oc_muse", "🇺🇲 美国节点"),
    ("Gemini-Full", "oc_gemini", "🇺🇲 美国节点"),
    ("AI-All", "oc_ai_all", "🇺🇲 美国节点"),
    ("Google", "oc_google", "🇺🇲 美国节点"),
    ("Meta", "oc_meta", "🇺🇲 美国节点"),
    ("TaiwanMedia", "oc_taiwan_media", "🇹🇼 台湾节点"),
    ("MyTVSuper", "oc_mytvsuper", "🇭🇰 香港节点"),
    # EmbyDirect 必须排在 Emby 前面：Emby.list 末尾有 DOMAIN-KEYWORD,emby，
    # 会把 g.pornemby.org 这类新命名的 emby 站点整组吃掉。
    ("EmbyDirect", "oc_emby_direct", "DIRECT"),
    ("Emby", "oc_emby", "🇭🇰 香港节点"),
]

# 规则集本身表达不了的字面规则，按 provider key 追加到 +rules 里对应 RULE-SET 之后。
# behavior: domain 的 payload 只收域名，裸 IP 必须写成 IP-CIDR 字面规则。
EXTRA_RULES = {
    "oc_emby_direct": ["IP-CIDR,118.31.170.242/32,DIRECT,no-resolve"],
}

# 放在所有 RULE-SET 之前的字面规则：用来对抗路由器上规则集缓存没更新（refresh 模块
# 只重下 ini，rule_provider/*.yaml 是独立缓存，可能还是旧的）。
# 需要「某域名必须走某组」且不能被任何规则集抢走时，写在这里。
PINNED_RULES = [
    "DOMAIN-SUFFIX,g.pornemby.org,🇭🇰 香港节点",
]

DEFAULT_GROUP = "🚀 节点选择"

HEADER = """#!NAME = ACL4SSR
#!DESC = ACL4SSR 私有规则库：AI / Google / FCM / Meta / Muse / TikTok / 港澳台媒体 / Emby
#!CONFIG = all
#
# 本文件由 scripts/gen-overwrite.py 自动生成，不要手改。
#
# ============================================================================
#  OpenClash 覆写模块：只往你的机场订阅里加分流规则集，不动订阅本身
#
#  订阅式添加（推荐，以后新增类别不用再手动改）:
#    覆盖模块 → + 添加新模块 → 来源选「订阅链接」→ 填
#    https://raw.githubusercontent.com/liuhui19994/ACL4SSR/main/Clash/openclash-overwrite.ini
#    → 更新时间填 1 天 → 打开启用开关 → 重启插件
#
#  手动添加:
#    不选文件直接「下一步」→ 名称 ACL4SSR → 整段粘本文件 → Save → 开开关 → 重启插件
#
#  生效：改完必须点重启插件。reload 只重载防火墙，不会重跑覆写。
#  匹配配置文件：必须填 all，或填完整路径 /etc/openclash/config/xxx.yaml
# ============================================================================

# ---- {n} 个规则集 ----
# rule-providers 是 Hash，默认合并：只加下面这几项，机场自己的 rule-providers 原样保留。
# 全部加 oc_ 前缀，避免和机场自带的同名 provider 互相覆盖。
# URL 锁 commit-sha：raw.githubusercontent.com 的 main 分支有 CDN 缓存，
# 换内容后可能长时间不更新，所以规则文件一律按 sha 取。
[YAML]
rule-providers:
"""

FOOTER = """
# `+` 前缀 = 插到 rules 数组最前面。
# 若写成 `rules:`（无 +），会把机场订阅的全部规则全部替换掉，只剩这里几条。
+rules:
"""


def slug(name: str) -> str:
    return "oc_" + name.lower().replace("-", "_")


def resolve_sha(explicit: str | None) -> str:
    if explicit:
        return explicit
    try:
        return subprocess.check_output(
            ["git", "-C", str(REPO), "rev-parse", "HEAD"], text=True
        ).strip()
    except Exception:
        sys.exit("无法获取 HEAD sha，请用 --sha 指定")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--sha")
    args = ap.parse_args()
    sha = resolve_sha(args.sha)

    available = {p.stem for p in DOMAIN_DIR.glob("*.yaml")}
    if not available:
        sys.exit(f"{DOMAIN_DIR} 里没有 yaml")

    # 已知类别按 GROUPS 顺序；新出现的文件追加到末尾（并提示补 GROUPS 映射）
    ordered = [g for g in GROUPS if g[0] in available]
    extra = sorted(available - {g[0] for g in GROUPS})
    for name in extra:
        ordered.append((name, slug(name), DEFAULT_GROUP))
        print(f"⚠️  {name}.yaml 未在 GROUPS 里指定出口组，暂用 {DEFAULT_GROUP}", file=sys.stderr)

    missing = [g[0] for g in GROUPS if g[0] not in available]
    for name in missing:
        print(f"⚠️  GROUPS 里的 {name} 没有对应 yaml，已跳过", file=sys.stderr)

    base = f"https://raw.githubusercontent.com/liuhui19994/ACL4SSR/{sha}/Clash/domain"
    prov, rules = [], []
    for name, key, group in ordered:
        prov.append(
            f"""  {key}:
    type: http
    behavior: domain
    url: "{base}/{name}.yaml"
    path: ./rule_provider/{key}.yaml
    interval: 86400
    proxy: DIRECT"""
        )
        rules.append(f"  - RULE-SET,{key},{group}")
        for extra in EXTRA_RULES.get(key, []):
            rules.append(f"  - {extra}")

    head = [f"  - {r}" for r in PINNED_RULES]
    out = HEADER.format(n=len(ordered)) + "\n".join(prov) + FOOTER + "\n".join(head + rules) + "\n"
    OUT.write_text(out, encoding="utf-8", newline="\n")
    print(f"✅ 写入 {OUT.relative_to(REPO)}: {len(ordered)} 个规则集, sha={sha[:8]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

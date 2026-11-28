#!/usr/bin/env python3
"""扫描「信任缓存/持久化状态但从不与环境核对」的地方。

背景（2026-11-28 P0 事故）：插件把 Tailscale 地址缓存在 tailscale.json，
换了设备名（-1 → 无后缀）后仍按缓存出二维码，二维码指向不存在的域名，
手机扫码永远「未连接」。单测全绿、preflight 全绿，因为**没有任何测试问过
「缓存还成立吗」**。

本脚本不判定对错（那需要语义），它做两件事：
1) 列出所有持久化状态的读取点（JSON 文件 / UserDefaults / Keychain）；
2) 对每一处，看附近（±8 行）有没有核对动作（verify/validate/reconcile/refresh/
   status/probe/check），没有的标 ⚠️，供人工过一遍。

退出码恒 0（它是清单工具，不是门禁）；等清单稳定后可以把高危项升级成门禁。
"""

from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent
TARGETS = [
    (ROOT / "plugin" / "lib", "*.js"),
    (ROOT / "DSHPocket", "*.swift"),
]

# 「读持久化状态」的模式
READ_PATTERNS = [
    re.compile(r"readFile\(join\(LOG_DIR"),
    re.compile(r"readConfiguredUrl"),
    re.compile(r"readPersistedPort"),
    re.compile(r"readFile\(modeFile\(\)"),
    re.compile(r"readDevices\("),
    re.compile(r"readPin\("),
    re.compile(r"UserDefaults\.standard\.(string|data|bool|integer|double)\(forKey"),
    re.compile(r"ConnectionVault\.load"),
    re.compile(r"Keychain"),
]
# 「核对动作」的关键词
VERIFY_PATTERN = re.compile(
    r"verify|validate|reconcile|refresh|status|probe|check|resolve|对齐|校验|核对|纠正",
    re.IGNORECASE,
)
SKIP_FILES = {"pin.js"}   # 纯读写工具，本身不含业务判断


def main() -> int:
    rows = []
    for base, pattern in TARGETS:
        if not base.exists():
            continue
        for path in base.rglob(pattern):
            if path.name in SKIP_FILES:
                continue
            lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()
            for index, line in enumerate(lines):
                stripped = line.strip()
                if not stripped or stripped.startswith(("//", "///", "*")):
                    continue
                if not any(p.search(line) for p in READ_PATTERNS):
                    continue
                window = "\n".join(lines[max(0, index - 8): index + 9])
                validated = bool(VERIFY_PATTERN.search(window))
                rows.append((path.relative_to(ROOT), index + 1, validated, stripped[:100]))

    print(f"  持久化状态读取点：{len(rows)} 处")
    risky = [r for r in rows if not r[2]]
    print(f"  附近没有核对动作：{len(risky)} 处（需人工过）\n")
    for path, lineno, validated, code in rows:
        mark = "✅" if validated else "⚠️"
        print(f"  {mark} {path}:{lineno}  {code}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

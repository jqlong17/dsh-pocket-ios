#!/usr/bin/env python3
"""禁止业务代码出现「一触发就崩」的写法。

背景（2026-11-27）：1.1.0 曾因后台刷新里调用 `MainActor.assumeIsolated`
（非主线程会 fatalError）造成 212 次线上崩溃。事后全仓扫描发现业务代码里
`try!`/`as!`/强制解包都是 0 —— 说明这条底线守得住，于是把它固化成检查。

规则（只看业务代码，跳过测试与 .build）：
  · 禁止 try!
  · 禁止 as!
  · 禁止裸 assumeIsolated（唯一例外：AppSupport.swift 里的安全封装）
  · 禁止 fatalError / preconditionFailure（例外：同上，封装层）
"""

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent.parent
ROOTS = [ROOT / "DSHPocket", ROOT / "DSHKit" / "Sources"]

ALLOW_FILES = {"AppSupport.swift"}
PATTERNS = [
    ("try!", "try!"),
    ("as!", "as!"),
    ("assumeIsolated", "assumeIsolated"),
    ("fatalError", "fatalError"),
    ("preconditionFailure", "preconditionFailure"),
]


def is_comment(stripped: str) -> bool:
    return stripped.startswith("//") or stripped.startswith("///") or stripped.startswith("*")


def main() -> int:
    violations = []
    for base in ROOTS:
        if not base.exists():
            continue
        for path in base.rglob("*.swift"):
            if ".build" in path.parts or path.name in ALLOW_FILES:
                continue
            for lineno, raw in enumerate(path.read_text(encoding="utf-8", errors="ignore").splitlines(), 1):
                stripped = raw.strip()
                if not stripped or is_comment(stripped):
                    continue
                for needle, _label in PATTERNS:
                    if needle in stripped:
                        violations.append((path.relative_to(ROOT), lineno, needle, stripped[:110]))
                        break

    if violations:
        print(f"  ❌ 发现 {len(violations)} 处危险写法（会直接崩）：")
        for path, lineno, needle, code in violations[:20]:
            print(f"     {path}:{lineno}  [{needle}]  {code}")
        print("     → 用 `guard/if let` / `as?` / `onMainSync` 替代；确实要断言就放进 AppSupport 封装")
        return 1

    print("  ✅ 业务代码无 try!/as!/裸 assumeIsolated/fatalError")
    return 0


if __name__ == "__main__":
    sys.exit(main())

# 2. 本仓库的约定

- **`docs/` 一律不入库**（2026-11-21 用户明确）：里面的调研、宣传素材、审核文案、参考项目源码
  全部只留在本地，`.gitignore` 里是整体忽略 `docs/`。
  **不要再问「要不要把某个 docs 文件提交」**——答案永远是不要。
  README 需要展示的界面图放在 `assets/screenshots/`（不在 docs 下），改图时同步该目录。
- **spec 目录**：`spec/NN-主题.md`（已有 01–10，编号递增）。
- **测试**：`cd DSHKit && swift test`；App 编译走模拟器（真机锁屏常不可达）：
  `xcodebuild build -scheme DSHPocket -destination 'platform=iOS Simulator,id=60A51C38-4435-4056-8BE3-0F85B671BA8B'`
- **功能验证**：`ios_sim_boot` → `simctl install/launch` → 演示模式走会话列表与对话视图。
- **检查点**：大改动前后各打一次，记录只追加。

  ```bash
  ./scripts/record-checkpoint.sh baseline --spec spec/NN-xxx.md --estimate 90   # 预估分钟
  # ...改代码、跑测试、提交主改动...
  ./scripts/record-checkpoint.sh result --spec spec/NN-xxx.md --tests "swift test NNN 绿"
  ./scripts/verify-checkpoints.sh
  ./scripts/estimate-accuracy.sh   # 预估 vs 实际，输出倍率中位数用于下次校准
  ```

  记录文件 `git-checkpoints.jsonl`，每行的 `commit` 就是那次提交的完整 sha。
  规则：先提交主改动拿到 sha，再写记录；**不要 amend 合并**（会重算 sha 导致记录失效）。


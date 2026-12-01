# 3.5 提交时必须包含工程文件

`DSHPocket.xcodeproj` 在仓库根目录，**不在** `DSHPocket/` 里。新增 Swift 文件后：
- 必须在 `project.pbxproj` 注册（fileRef + group + Sources phase），否则 CI/他人拉下来编译失败；
- `git add` 要显式带上 `DSHPocket.xcodeproj`，只写 `git add DSHPocket` 会漏掉它（已踩两次）。

自检：

```bash
# 工作区每个新增 .swift 都应在 pbxproj 里出现
for f in $(git status --porcelain | awk '$1=="??"{print $2}' | grep '\.swift$'); do
  grep -q "$(basename "$f")" DSHPocket.xcodeproj/project.pbxproj || echo "未注册: $f"
done
```


---

## 3.6 改了 DSHKit 必须全新构建

本地 Swift Package 修改后，**增量构建可能继续链接旧的包产物**——表现是「代码改了、行为没变」，
甚至「修的 bug 还在」（2026-11-12 真机闪退就是这样：源码已修，设备上仍是旧二进制）。

验证或装机时用干净产物：

```bash
rm -rf /tmp/dd-fresh && xcodebuild build -scheme DSHPocket \
  -destination 'platform=iOS,id=<udid>' -derivedDataPath /tmp/dd-fresh ...
```

另外：`Dictionary(uniqueKeysWithValues:)` 遇到重复 key 是 **fatalError**（不是可选失败）。
服务端返回的列表可能重复，一律改用 `Dictionary(_:uniquingKeysWith:)`。


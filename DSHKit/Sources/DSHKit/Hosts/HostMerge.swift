import Foundation

/// 合并「同一台机器却分成多台主机」的纯逻辑。
///
/// 为什么会分叉：新地址连上后如果能读到机器名，应该并进已有机主；
/// 早于机器名机制创建的主机 `machine` 是 nil，匹配不上就新建了一台。
/// 之后一旦两条主机都带上同一个机器名，就该把它们合回去（2026-11-25 实测：
/// 同一台 Mac 因 Cloudflare 地址被拆成了「DSH 1 mac」和「DSH 2」）。
public enum HostMerge {
    /// 找出「归组键」相同的下标分组（只返回 ≥2 台的组）。
    /// 键由调用方给出：`InstanceIdentity.groupingKey(instanceId:machineName:)`。
    ///
    /// - 机器名为 nil/空串的不参与（宁可多一台，也不能把两台不同机器并掉）。
    public static func duplicateGroups(keys: [String?]) -> [[Int]] {
        var buckets: [String: [Int]] = [:]
        for (index, machine) in keys.enumerated() {
            guard let machine, !machine.isEmpty else { continue }
            buckets[machine, default: []].append(index)
        }
        return buckets.values.filter { $0.count >= 2 }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    /// 按完整主机描述查找重复分组（支持存量无 `instanceId` 主机与同机同类型有 `instanceId` 主机安全合并）。
    ///
    /// 规则：
    /// 1. `instanceId` 相同的必定归为一组；
    /// 2. 两个不同的非空 `instanceId` 永不合并（同机多实例隔离）；
    /// 3. 缺失 `instanceId` 但有 `machineName` 的存量主机，若同 `(isAcp, machineName)` 下
    ///    至多存在 1 个唯一 `instanceId`，则并入该组；若存在 ≥2 个不同 `instanceId`（归属歧义），
    ///    不向任何已知 `instanceId` 组合并。
    public static func duplicateGroups(hosts: [HostRegistryPolicy.HostDescriptor]) -> [[Int]] {
        var idBuckets: [String: [Int]] = [:]
        var machineToIds: [String: Set<String>] = [:]
        var legacyByMachine: [String: [Int]] = [:]

        func machineBucketKey(isAcp: Bool, machineName: String?) -> String? {
            guard let name = MachineNamePolicy.resolve(header: machineName)?.lowercased() else { return nil }
            return "\(isAcp ? "acp" : "dsh")::\(name)"
        }

        for (index, host) in hosts.enumerated() {
            let iid = InstanceIdentity.normalize(header: host.instanceId)
            let mKey = machineBucketKey(isAcp: host.isAcp, machineName: host.machineName)
            if let iid {
                idBuckets[iid, default: []].append(index)
                if let mKey {
                    machineToIds[mKey, default: []].insert(iid)
                }
            } else if let mKey {
                legacyByMachine[mKey, default: []].append(index)
            }
        }

        var remainingLegacy: [[Int]] = []
        for (mKey, indices) in legacyByMachine {
            let matchingIds = machineToIds[mKey] ?? []
            if matchingIds.count == 1, let singleId = matchingIds.first {
                idBuckets[singleId, default: []].append(contentsOf: indices)
            } else if indices.count >= 2 {
                remainingLegacy.append(indices.sorted())
            }
        }

        var groups = idBuckets.values.filter { $0.count >= 2 }.map { $0.sorted() }
        groups.append(contentsOf: remainingLegacy)
        return groups.sorted { $0[0] < $1[0] }
    }

    /// 合并后保留哪一台：优先当前连接的那台，否则最近使用的那台。
    public static func keeper(in group: [Int], currentIndex: Int?, lastUsedAt: [Double]) -> Int {
        if let currentIndex, group.contains(currentIndex) { return currentIndex }
        return group.max { lhs, rhs in
            let l = lhs < lastUsedAt.count ? lastUsedAt[lhs] : 0
            let r = rhs < lastUsedAt.count ? lastUsedAt[rhs] : 0
            return l < r
        } ?? group[0]
    }
}

// SessionFilter
//
// 1.2.0 的多机会话过滤：默认「全部」，可只看某台机器。
// 纯逻辑放在 DSHKit（Hosts/SessionHostFilter.swift）以便单测，这里只做类型桥接。

import Foundation
import DSHKit

enum SessionFilter: Equatable, Hashable {
    case all
    case host(String)

    /// 命中的 hostId；nil 表示不过滤。
    var hostId: String? {
        switch self {
        case .all: return nil
        case .host(let id): return id
        }
    }

    /// 过滤：会话没有 hostId 时归入「全部」，但不属于任何具体机器。
    func matches(hostIdOf session: String?) -> Bool {
        switch self {
        case .all: return true
        case .host(let id): return session == id
        }
    }

    /// 当前过滤的机器已被删除时回退到「全部」，避免列表永远空着。
    func resolved(availableHostIds: Set<String>) -> SessionFilter {
        guard case .host(let id) = self else { return .all }
        return availableHostIds.contains(id) ? self : .all
    }
}

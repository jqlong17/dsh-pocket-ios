import Foundation

/// 记忆端点的客户端。它不走 `/api/*` 的 RPC 信封，而是连接器自己的
/// `/dsh-pocket-ios/memory`；鉴权和其它自有端点一样走登录 cookie。
public extension DSHClient {
    func memory(timeout: TimeInterval = 15) async throws -> MemorySnapshot {
        let data = try await memoryData(method: "GET", path: "dsh-pocket-ios/memory",
                                        body: nil, timeout: timeout)
        return try MemoryDecoding.snapshot(from: data)
    }

    @discardableResult
    func addMemory(text: String, scope: String = "global",
                   projectPath: String? = nil, sessionId: String? = nil,
                   timeout: TimeInterval = 15) async throws -> MemoryEntry {
        var body: [String: Any] = ["text": text, "scope": scope]
        if let projectPath { body["path"] = projectPath }
        if let sessionId { body["sessionId"] = sessionId }
        let data = try await memoryData(method: "POST", path: "dsh-pocket-ios/memory",
                                        body: body, timeout: timeout)
        return try entry(from: data)
    }

    /// 记忆总开关。关闭时不注入、不允许编辑。
    @discardableResult
    func setMemoryEnabled(_ enabled: Bool, timeout: TimeInterval = 15) async throws -> Bool {
        let data = try await memoryData(method: "PATCH", path: "dsh-pocket-ios/memory/settings",
                                        body: ["enabled": enabled], timeout: timeout)
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return root?["enabled"] as? Bool ?? enabled
    }

    @discardableResult
    func updateMemory(id: String, text: String?,
                      scope: String? = nil, projectPath: String? = nil,
                      sessionId: String? = nil,
                      timeout: TimeInterval = 15) async throws -> MemoryEntry {
        var body: [String: Any] = [:]
        if let text { body["text"] = text }
        if let scope { body["scope"] = scope }
        if let projectPath { body["path"] = projectPath }
        if let sessionId { body["sessionId"] = sessionId }
        let data = try await memoryData(method: "PATCH", path: "dsh-pocket-ios/memory/\(encoded(id))",
                                        body: body, timeout: timeout)
        return try entry(from: data)
    }

    func deleteMemory(id: String, timeout: TimeInterval = 15) async throws {
        _ = try await memoryData(method: "DELETE", path: "dsh-pocket-ios/memory/\(encoded(id))",
                                  body: nil, timeout: timeout)
    }

    /// 从一段对话生成候选记忆。模型调用在宿主，单次可能要几十秒。
    func generateMemories(sessionId: String?, messages: [[String: String]],
                          scope: String = "global", path: String? = nil,
                          scopeSessionId: String? = nil,
                          timeout: TimeInterval = 120) async throws -> [String] {
        var body: [String: Any] = ["messages": messages, "scope": scope]
        if let sessionId { body["sessionId"] = sessionId }
        if let path { body["path"] = path }
        if let scopeSessionId { body["scopeSessionId"] = scopeSessionId }
        let data = try await memoryData(method: "POST", path: "dsh-pocket-ios/memory/generate",
                                        body: body, timeout: timeout)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [String] else {
            throw MemoryAPIFailure.invalidResponse
        }
        return candidates
    }

    // MARK: - 自动任务

    func autoTasks(timeout: TimeInterval = 15) async throws -> [AutoMemoryTask] {
        let data = try await memoryData(method: "GET", path: "dsh-pocket-ios/memory/auto-tasks",
                                        body: nil, timeout: timeout)
        return try JSONDecoder().decode(AutoTasksResponse.self, from: data).tasks
    }

    @discardableResult
    func createAutoTask(sessionId: String, title: String,
                        trigger: AutoMemoryTrigger, scope: String,
                        path: String?, enabled: Bool = true, lastTurn: Int = 0,
                        timeout: TimeInterval = 15) async throws -> AutoMemoryTask {
        var body: [String: Any] = [
            "sessionId": sessionId, "title": title, "scope": scope, "enabled": enabled,
            "trigger": triggerBody(trigger), "lastTurn": lastTurn,
        ]
        if let path { body["path"] = path }
        let data = try await memoryData(method: "POST", path: "dsh-pocket-ios/memory/auto-tasks",
                                        body: body, timeout: timeout)
        return try JSONDecoder().decode(AutoTaskResponse.self, from: data).task
    }

    @discardableResult
    func updateAutoTask(_ id: String, enabled: Bool? = nil,
                        trigger: AutoMemoryTrigger? = nil, scope: String? = nil,
                        path: String? = nil, timeout: TimeInterval = 15) async throws -> AutoMemoryTask {
        var body: [String: Any] = [:]
        if let enabled { body["enabled"] = enabled }
        if let trigger { body["trigger"] = triggerBody(trigger) }
        if let scope { body["scope"] = scope }
        if let path { body["path"] = path }
        let data = try await memoryData(method: "PATCH",
                                        path: "dsh-pocket-ios/memory/auto-tasks/\(encoded(id))",
                                        body: body, timeout: timeout)
        return try JSONDecoder().decode(AutoTaskResponse.self, from: data).task
    }

    func deleteAutoTask(_ id: String, timeout: TimeInterval = 15) async throws {
        _ = try await memoryData(method: "DELETE",
                                  path: "dsh-pocket-ios/memory/auto-tasks/\(encoded(id))",
                                  body: nil, timeout: timeout)
    }

    private func triggerBody(_ trigger: AutoMemoryTrigger) -> [String: Any] {
        var body: [String: Any] = ["kind": trigger.kind]
        if let every = trigger.every { body["every"] = every }
        if let hour = trigger.hour { body["hour"] = hour }
        if let minute = trigger.minute { body["minute"] = minute }
        return body
    }

    /// 清理旅程（keepEntries=true）或重置全部记忆（false）。返回剩余条目数。
    @discardableResult
    func resetMemory(keepEntries: Bool, timeout: TimeInterval = 15) async throws -> Int {
        let data = try await memoryData(method: "POST", path: "dsh-pocket-ios/memory/reset",
                                        body: ["keepEntries": keepEntries], timeout: timeout)
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return root?["entries"] as? Int ?? 0
    }

    /// 导出记忆 zip（当前状态 + 可读列表 + 变更历史 + 元数据）。
    func exportMemory(timeout: TimeInterval = 30) async throws -> Data {
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/dsh-pocket-ios/memory/export") else {
            throw DSHError.invalidAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        if let deviceToken {
            request.setValue(deviceToken, forHTTPHeaderField: "x-dsh-pocket-device")
        }
        let (data, response) = try await http.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            throw MemoryAPIFailure.server(code: "http-\(response.statusCode)",
                                          message: "导出失败（\(response.statusCode)）")
        }
        return data
    }
}

private extension DSHClient {
    func encoded(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    }

    func entry(from data: Data) throws -> MemoryEntry {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["entry"] as? [String: Any],
              let entry = MemoryDecoding.entry(from: raw) else {
            throw MemoryAPIFailure.invalidResponse
        }
        return entry
    }

    /// 发一次记忆请求，统一把 `{ ok: false, error }` 转成可读错误。
    func memoryData(method: String, path: String, body: [String: Any]?,
                    timeout: TimeInterval) async throws -> Data {
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/\(path)") else { throw DSHError.invalidAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let deviceToken {
            request.setValue(deviceToken, forHTTPHeaderField: "x-dsh-pocket-device")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await http.data(for: request)
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if response.statusCode >= 400 || (root?["ok"] as? Bool == false) {
            let error = root?["error"] as? [String: Any]
            let code = error?["code"] as? String ?? "http-\(response.statusCode)"
            let message = error?["message"] as? String ?? "请求失败（\(response.statusCode)）"
            throw MemoryAPIFailure.server(code: code, message: message)
        }
        return data
    }
}

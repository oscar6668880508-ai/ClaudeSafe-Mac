import Foundation

// MARK: - Background Local File Loading (never blocks the main thread)

final class MountCheckGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

enum MountCheckOutcome: Sendable {
    case notRunning
    case unknown
    case match
    case mismatch(mounted: String, expected: String)
}

struct LocalInstanceSnapshot: Sendable {
    var name: String
    var envMap: [String: String]
    var nodes: [ImportedNode]
}

/// 本地 .env / nodes.json 的读写全部放到这个串行后台队列。
/// 之前这些读取在主线程同步执行；一旦 open() 不返回，窗口就点不动、侧栏也没有实例。
/// 现在主线程只等待有限时间，超时后先显示「默认桌面」并给出提示。
enum LocalFileLoader {
    static let queue = DispatchQueue(label: "com.claudesafe.local-files", qos: .userInitiated)
    static let timeout: TimeInterval = 5

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    /// 在后台执行 work。timeout 秒内完成则返回结果；超时返回 nil，
    /// 之后 work 若最终完成，会在主线程调用 onLate 把结果补上。
    static func run<T: Sendable>(
        timeout: TimeInterval = LocalFileLoader.timeout,
        onLate: @escaping @MainActor @Sendable (T) -> Void = { _ in },
        _ work: @escaping @Sendable () -> T
    ) async -> T? {
        await withCheckedContinuation { (cont: CheckedContinuation<T?, Never>) in
            let gate = Gate()
            queue.async {
                let value = work()
                if gate.claim() {
                    cont.resume(returning: value)
                } else {
                    Task { @MainActor in onLate(value) }
                }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                if gate.claim() {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    // 以下函数只能在 queue 上调用

    static func envURL(workspace: URL, name: String) -> URL {
        name == "default"
            ? workspace.appendingPathComponent(".env")
            : workspace.appendingPathComponent("instances/\(name)/.env")
    }

    static func nodesURL(workspace: URL, name: String) -> URL {
        name == "default"
            ? workspace.appendingPathComponent("net/nodes.json")
            : workspace.appendingPathComponent("instances/\(name)/nodes.json")
    }

    static func readEnv(workspace: URL, name: String) -> [String: String] {
        guard let content = try? String(contentsOf: envURL(workspace: workspace, name: name), encoding: .utf8) else { return [:] }
        var dict: [String: String] = [:]
        for line in content.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            guard let eq = t.firstIndex(of: "=") else { continue }
            var val = String(t[t.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if val.count >= 2,
               (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                val = String(val.dropFirst().dropLast())
                val = val.replacingOccurrences(of: "\\\"", with: "\"")
            }
            dict[String(t[..<eq]).trimmingCharacters(in: .whitespaces)] = val
        }
        return dict
    }

    static func loadNodes(workspace: URL, name: String) -> [ImportedNode] {
        guard let data = try? Data(contentsOf: nodesURL(workspace: workspace, name: name)),
              let list = try? JSONDecoder().decode([ImportedNode].self, from: data) else {
            return []
        }
        return list
    }

    static func instanceNames(workspace: URL) -> [String] {
        let fm = FileManager.default
        var names = ["default"]
        let instDir = workspace.appendingPathComponent("instances")
        if let items = try? fm.contentsOfDirectory(at: instDir, includingPropertiesForKeys: [.isDirectoryKey]) {
            for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if fm.fileExists(atPath: url.appendingPathComponent(".env").path) {
                    names.append(url.lastPathComponent)
                }
            }
        }
        return names
    }

    /// 与原 bootstrapWorkspaceIfNeeded 相同：补齐 .env、sing-box.json，并保证默认实例身份字段。
    static func bootstrap(workspace: URL) {
        let fm = FileManager.default
        let envURL = workspace.appendingPathComponent(".env")
        let envExURL = workspace.appendingPathComponent(".env.example")
        if !fm.fileExists(atPath: envURL.path), fm.fileExists(atPath: envExURL.path) {
            try? fm.copyItem(at: envExURL, to: envURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: envURL.path)
        }
        let sbURL = workspace.appendingPathComponent("net/sing-box.json")
        let sbExURL = workspace.appendingPathComponent("net/sing-box.json.example")
        if !fm.fileExists(atPath: sbURL.path), fm.fileExists(atPath: sbExURL.path) {
            try? fm.copyItem(at: sbExURL, to: sbURL)
        }
        _ = ensureIdentity(workspace: workspace, name: "default")
    }

    /// 与原 ensureInstanceIdentity 相同的补齐规则；只在需要时写回 .env。
    static func ensureIdentity(workspace: URL, name: String) -> [String: String] {
        var map = readEnv(workspace: workspace, name: name)
        var updates: [String: String] = [:]
        if (map["BOX_HOSTNAME"] ?? "").isEmpty || map["BOX_HOSTNAME"] == "debian-desktop" {
            let names = ["alex", "claire", "daniel", "elena", "ethan", "grace", "henry", "julia", "kevin", "laura", "lucas", "maya", "nathan", "olivia", "owen", "rachel", "ryan", "sophia", "theo", "victor"]
            let sufs = ["desktop", "pc", "workstation", "linux", "dev", "office"]
            updates["BOX_HOSTNAME"] = "\(names.randomElement()!)-\(sufs.randomElement()!)"
        }
        if (map["NET_MAC_ADDRESS"] ?? "").isEmpty || map["NET_MAC_ADDRESS"] == "00:1b:21:8a:4c:2e" {
            let ouis = ["00:1b:21", "3c:97:0e", "b8:ca:3a", "f0:1f:af", "68:05:ca", "54:e1:ad"]
            let tail = (0..<3).map { _ in String(format: "%02x", Int.random(in: 0...255)) }.joined(separator: ":")
            updates["NET_MAC_ADDRESS"] = "\(ouis.randomElement()!):\(tail)"
        }
        if (map["WEB_PASSWORD"] ?? "").isEmpty {
            let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
            updates["WEB_PASSWORD"] = String((0..<16).map { _ in chars.randomElement()! })
        }
        if (map["DATA_VOLUME"] ?? "").isEmpty {
            updates["DATA_VOLUME"] = name == "default" ? "desktop_config" : "desktop-\(name)_config"
        }
        if (map["TARGET_COUNTRY"] ?? "").isEmpty {
            updates["TARGET_COUNTRY"] = "US"
        }
        if !updates.isEmpty {
            writeEnv(workspace: workspace, name: name, updates: updates)
            for (k, v) in updates { map[k] = v }
        }
        return map
    }

    private static func formatEnvValue(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        if singleLine.isEmpty { return "" }
        let needsQuotes = singleLine.contains("#")
            || singleLine.contains(" ")
            || singleLine.contains("\t")
            || singleLine.contains("\"")
            || singleLine.contains("'")
            || singleLine.contains("$")
        guard needsQuotes else { return singleLine }
        let escaped = singleLine
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// 与原 updateEnvValues 相同的合并写法（自动对含 # / 空格 / 引号的值做安全转义加引号）。
    static func writeEnv(workspace: URL, name: String, updates: [String: String]) {
        let url = envURL(workspace: workspace, name: name)
        var lines = (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n") ?? []
        var rem = updates
        for i in lines.indices {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            if let eq = t.firstIndex(of: "=") {
                let k = String(t[..<eq]).trimmingCharacters(in: .whitespaces)
                if let val = rem.removeValue(forKey: k) {
                    lines[i] = "\(k)=\(formatEnvValue(val))"
                }
            }
        }
        for (k, v) in rem.sorted(by: { $0.key < $1.key }) {
            lines.append("\(k)=\(formatEnvValue(v))")
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func snapshots(workspace: URL, ensureIdentityFirst: Bool) -> [LocalInstanceSnapshot] {
        instanceNames(workspace: workspace).map { name in
            let env = ensureIdentityFirst ? ensureIdentity(workspace: workspace, name: name) : readEnv(workspace: workspace, name: name)
            return LocalInstanceSnapshot(name: name, envMap: env, nodes: loadNodes(workspace: workspace, name: name))
        }
    }
}

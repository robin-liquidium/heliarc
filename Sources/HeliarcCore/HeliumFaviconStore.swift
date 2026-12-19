import Darwin
import Foundation
import SQLite3

public final class HeliumFaviconStore: @unchecked Sendable {
    private let fileManager: FileManager
    private let heliumRoot: URL
    private let snapshotDirectory: URL
    private var snapshotProfile: String?
    private var openDatabase: OpaquePointer?
    private var exactStatement: OpaquePointer?
    private var originStatement: OpaquePointer?

    private static let exactSQL = """
        SELECT b.image_data
        FROM icon_mapping AS m
        JOIN favicon_bitmaps AS b ON b.icon_id = m.icon_id
        WHERE m.page_url = ?1 AND length(b.image_data) > 0
        ORDER BY (b.width * b.height) DESC, b.last_updated DESC
        LIMIT 1
        """

    private static let originSQL = """
        SELECT b.image_data
        FROM icon_mapping AS m
        JOIN favicon_bitmaps AS b ON b.icon_id = m.icon_id
        WHERE (m.page_url = ?1 OR m.page_url LIKE ?2 ESCAPE '\\')
          AND length(b.image_data) > 0
        ORDER BY b.last_updated DESC, (b.width * b.height) DESC
        LIMIT 1
        """

    public init(
        fileManager: FileManager = .default,
        heliumRoot: URL? = nil,
        snapshotDirectory: URL? = nil
    ) {
        self.fileManager = fileManager
        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.heliumRoot = heliumRoot
            ?? applicationSupport.appendingPathComponent("net.imput.helium", isDirectory: true)
        self.snapshotDirectory = snapshotDirectory
            ?? caches
                .appendingPathComponent("build.robin.heliarc", isDirectory: true)
                .appendingPathComponent("helium-favicon-db", isDirectory: true)
    }

    deinit {
        closeDatabase()
    }

    public func data(for pageURL: String) -> Data? {
        guard ensureDatabaseOpen() else { return nil }
        for candidate in lookupCandidates(for: pageURL) {
            if let data = queryExact(pageURL: candidate) { return data }
        }
        guard let origin = FaviconPolicy.originURL(for: pageURL)?.absoluteString else { return nil }
        return queryOrigin(originPrefix: origin)
    }

    public func resetSnapshot() {
        closeDatabase()
        try? fileManager.removeItem(at: snapshotDirectory)
        snapshotProfile = nil
    }

    private var snapshotURL: URL {
        snapshotDirectory.appendingPathComponent("Favicons.sqlite")
    }

    private func ensureDatabaseOpen() -> Bool {
        if openDatabase != nil { return true }
        guard let databaseURL = currentSnapshot() else { return false }
        var database: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database else {
            if let database { sqlite3_close(database) }
            return false
        }
        // Keep SQLite page cache tiny (256 KB) since we do a handful of indexed lookups and close.
        sqlite3_exec(database, "PRAGMA cache_size = -256; PRAGMA temp_store = MEMORY;", nil, nil, nil)
        openDatabase = database
        return true
    }

    private func closeDatabase() {
        if let exactStatement {
            sqlite3_finalize(exactStatement)
            self.exactStatement = nil
        }
        if let originStatement {
            sqlite3_finalize(originStatement)
            self.originStatement = nil
        }
        if let openDatabase {
            sqlite3_close(openDatabase)
            self.openDatabase = nil
        }
    }

    // The caller resets the snapshot after each lookup batch, so one snapshot serves one batch.
    private func currentSnapshot() -> URL? {
        guard let profile = activeProfile(), isSafeProfileName(profile) else { return existingSnapshot() }
        if snapshotProfile == profile, let snapshot = existingSnapshot() { return snapshot }
        let source = heliumRoot.appendingPathComponent(profile, isDirectory: true).appendingPathComponent("Favicons")
        guard fileManager.fileExists(atPath: source.path) else { return existingSnapshot() }
        if makeSnapshot(source: source) { snapshotProfile = profile }
        return existingSnapshot()
    }

    private func existingSnapshot() -> URL? {
        fileManager.fileExists(atPath: snapshotURL.path) ? snapshotURL : nil
    }

    private func activeProfile() -> String? {
        let localState = heliumRoot.appendingPathComponent("Local State")
        guard let data = try? Data(contentsOf: localState),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let lastUsed = profile["last_used"] as? String else { return "Default" }
        return lastUsed
    }

    private func isSafeProfileName(_ value: String) -> Bool {
        value == "Default" || (value.hasPrefix("Profile ") && !value.contains("/"))
    }

    private func makeSnapshot(source: URL) -> Bool {
        try? fileManager.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        let sidecars = ["-journal", "-wal", "-shm"]
        for _ in 0..<2 {
            let candidate = snapshotDirectory.appendingPathComponent("candidate-\(UUID().uuidString).sqlite")
            let candidateSidecars = sidecars.map { URL(fileURLWithPath: candidate.path + $0) }
            defer {
                try? fileManager.removeItem(at: candidate)
                for url in candidateSidecars { try? fileManager.removeItem(at: url) }
            }
            guard cloneOrCopy(source, to: candidate) else { continue }
            for (suffix, dest) in zip(sidecars, candidateSidecars) {
                let src = URL(fileURLWithPath: source.path + suffix)
                if fileManager.fileExists(atPath: src.path) {
                    _ = cloneOrCopy(src, to: dest)
                }
            }
            guard databaseIsReadable(candidate) else { continue }
            try? fileManager.removeItem(at: snapshotURL)
            for suffix in sidecars {
                try? fileManager.removeItem(at: URL(fileURLWithPath: snapshotURL.path + suffix))
            }
            do {
                try fileManager.moveItem(at: candidate, to: snapshotURL)
                for (suffix, src) in zip(sidecars, candidateSidecars) {
                    if fileManager.fileExists(atPath: src.path) {
                        try? fileManager.moveItem(at: src, to: URL(fileURLWithPath: snapshotURL.path + suffix))
                    }
                }
                return true
            } catch {
                continue
            }
        }
        return false
    }

    private func cloneOrCopy(_ source: URL, to destination: URL) -> Bool {
        if clonefile(source.path, destination.path, 0) == 0 { return true }
        do {
            try fileManager.copyItem(at: source, to: destination)
            return true
        } catch {
            return false
        }
    }

    /// Fast structural validation: checks SQLite header/journal replay and verifies the
    /// expected tables are queryable without scanning the entire multi-megabyte B-tree.
    private func databaseIsReadable(_ url: URL) -> Bool {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let database else {
            if let database { sqlite3_close(database) }
            return false
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        let checkSQL = "SELECT 1 FROM icon_mapping LIMIT 1"
        guard sqlite3_prepare_v2(database, checkSQL, -1, &statement, nil) == SQLITE_OK else {
            return false
        }
        let step = sqlite3_step(statement)
        sqlite3_finalize(statement)
        return step == SQLITE_ROW || step == SQLITE_DONE
    }

    private func queryExact(pageURL: String) -> Data? {
        guard let database = openDatabase else { return nil }
        if exactStatement == nil {
            guard sqlite3_prepare_v2(database, Self.exactSQL, -1, &exactStatement, nil) == SQLITE_OK else {
                return nil
            }
        }
        guard let statement = exactStatement else { return nil }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        sqlite3_bind_text(statement, 1, pageURL, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    private func queryOrigin(originPrefix: String) -> Data? {
        guard let database = openDatabase else { return nil }
        if originStatement == nil {
            guard sqlite3_prepare_v2(database, Self.originSQL, -1, &originStatement, nil) == SQLITE_OK else {
                return nil
            }
        }
        guard let statement = originStatement else { return nil }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        sqlite3_bind_text(statement, 1, originPrefix, -1, SQLITE_TRANSIENT)
        let pattern = escapedLikePrefix(originPrefix + "/") + "%"
        sqlite3_bind_text(statement, 2, pattern, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    private func lookupCandidates(for value: String) -> [String] {
        guard var components = URLComponents(string: value),
              components.scheme == "http" || components.scheme == "https" else { return [] }
        var result = [value]
        components.fragment = nil
        if let normalized = components.url?.absoluteString, normalized != value { result.append(normalized) }
        return result
    }

    private func escapedLikePrefix(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

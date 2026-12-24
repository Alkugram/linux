import Foundation

/// What AlkuGram remembers about a signed-in account, in `<folder>/alkugram/account.json`: written when the account
/// becomes ready, read to list the accounts in Settings and to start each on the right servers.
public struct AccountInfo: Codable, Equatable {
    public var userId: Int64
    public var firstName: String
    public var lastName: String
    public var phone: String
    public var testDC: Bool
    /// The small profile photo TDLib had downloaded when the account was last open, and the name colour, for the
    /// avatar Settings shows while another account is open.
    public var photoPath: String?
    public var accentColorId: Int64?
    public var isPremium: Bool?
    /// What stands beside the name in Settings (PeerMarks), as it was when the account was last open.
    public var marks: Marks?
    public struct Marks: Codable, Equatable {
        /// A `Media` name and its width in points; "" for none.
        public var mark: String
        public var width: Int
        public var isScam, isFake, isVerified: Bool
        public init(mark: String, width: Int, isScam: Bool, isFake: Bool, isVerified: Bool) {
            self.mark = mark
            self.width = width
            self.isScam = isScam
            self.isFake = isFake
            self.isVerified = isVerified
        }
    }

    public init(userId: Int64, firstName: String, lastName: String, phone: String, testDC: Bool,
                photoPath: String? = nil, accentColorId: Int64? = nil, isPremium: Bool? = nil, marks: Marks? = nil) {
        self.userId = userId
        self.firstName = firstName
        self.lastName = lastName
        self.phone = phone
        self.testDC = testDC
        self.photoPath = photoPath
        self.accentColorId = accentColorId
        self.isPremium = isPremium
        self.marks = marks
    }

    /// The name Settings shows: the first name, else the last, else the phone (the Mac's accountTitle).
    public var title: String {
        !firstName.isEmpty ? firstName : !lastName.isEmpty ? lastName : phone.isEmpty ? " " : "+" + phone
    }
}

/// One account's folder under the accounts directory.
public struct AccountFolder: Equatable {
    public var name: String
    public var url: URL
    public var info: AccountInfo?
    public init(name: String, url: URL, info: AccountInfo?) {
        self.name = name
        self.url = url
        self.info = info
    }
}

/// The accounts directory: one folder per account (TDLib's database and files, AlkuGram's own data), as Telegram for
/// macOS keeps one record per account. `~/.local/share/AlkuGram/accounts/<n>` on a desktop ($XDG_DATA_HOME is
/// honoured); in the build container the folders live in /build/accounts. The account the app opens by default is
/// named in the `active` file.
public final class AccountsDirectory {
    public let root: URL
    private var fileManager: FileManager { .default }

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    /// The directory a desktop keeps its accounts in.
    public static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment,
                                   home: String = NSHomeDirectory()) -> URL {
        let data = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.local/share"
        return URL(fileURLWithPath: data).appendingPathComponent("AlkuGram/accounts")
    }

    /// Where an account folder keeps `account.json`.
    public static func infoURL(_ folder: URL) -> URL {
        folder.appendingPathComponent("alkugram/account.json")
    }

    public static func info(at folder: URL) -> AccountInfo? {
        guard let data = try? Data(contentsOf: infoURL(folder)) else { return nil }
        return try? JSONDecoder().decode(AccountInfo.self, from: data)
    }

    public static func save(_ info: AccountInfo, at folder: URL) {
        let url = infoURL(folder)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(info) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// The signed-in accounts: folders with an `account.json`, "main" first, then by name (numbers in order).
    public func folders() -> [AccountFolder] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: root.path) else { return [] }
        let folders = names.compactMap { name -> AccountFolder? in
            let url = root.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard !name.hasPrefix("."), fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  let info = Self.info(at: url) else { return nil }
            return AccountFolder(name: name, url: url, info: info)
        }
        return folders.sorted { Self.order($0.name, $1.name) }
    }

    static func order(_ a: String, _ b: String) -> Bool {
        if a == "main" || b == "main" { return a == "main" && b != "main" }
        switch (Int(a), Int(b)) {
        case let (x?, y?): return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a < b
        }
    }

    /// A new, empty folder for an account being added: the smallest number not taken ("2" next to "main").
    public func newFolder() -> URL {
        var n = 2
        while fileManager.fileExists(atPath: root.appendingPathComponent(String(n)).path) { n += 1 }
        let url = root.appendingPathComponent(String(n))
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The folder the app opens when no `--dir` is given.
    public var active: String? {
        get {
            guard let text = try? String(contentsOf: root.appendingPathComponent("active"), encoding: .utf8) else { return nil }
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty || name.contains("/") ? nil : name
        }
        set {
            try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            let url = root.appendingPathComponent("active")
            if let newValue { try? Data((newValue + "\n").utf8).write(to: url, options: .atomic) } else { try? fileManager.removeItem(at: url) }
        }
    }

    /// The folder to open by default: the active one if it still exists, else "main".
    public func defaultFolder() -> URL {
        if let active, fileManager.fileExists(atPath: root.appendingPathComponent(active).path) {
            return root.appendingPathComponent(active)
        }
        return root.appendingPathComponent("main")
    }

    /// Moves the single-account folder of earlier versions (`~/.local/share/AlkuGram/main`) to `accounts/main`.
    public func adoptLegacy(_ legacy: URL) {
        let main = root.appendingPathComponent("main")
        guard !fileManager.fileExists(atPath: main.path), fileManager.fileExists(atPath: legacy.path) else { return }
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try? fileManager.moveItem(at: legacy, to: main)
    }

    /// Removes a folder of this directory (an account that logged out, or a sign-in given up).
    public func remove(_ folder: URL) {
        guard folder.standardizedFileURL.deletingLastPathComponent().path == root.path else { return }
        try? fileManager.removeItem(at: folder)
        if active == folder.lastPathComponent { active = nil }
    }
}

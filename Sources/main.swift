import AppKit
import Foundation
import SQLite3
import zlib

let fm = FileManager.default
#if ARCHIVE_TEST
  // No test code opens user databases, launches the UI or registers a login item.
  let testRoot = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build")
    .resolvingSymlinksInPath()
  let home = testRoot.appendingPathComponent("archive-tests-" + UUID().uuidString)
#else
  let home = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
#endif
// Use a stable day boundary, even if the computer moves between time zones.
let clock = DateFormatter()
clock.locale = Locale(identifier: "en_US_POSIX")
clock.timeZone = TimeZone(identifier: "America/Los_Angeles")
clock.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
func stamp(_ t: Double) -> String { clock.string(from: Date(timeIntervalSinceReferenceDate: t)) }
func day(_ t: Double) -> String {
  let c = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSinceReferenceDate: t))
  return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
}
func valid(_ t: Double) -> Bool { t > 500_000_000 && t < Date.timeIntervalSinceReferenceDate + 600 }
typealias Row = [String: String]
final class Store {
  var db: OpaquePointer?
  init?(_ p: URL) {
    guard !((try? p.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false) else {
      return nil
    }
    let rc = sqlite3_open_v2(p.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
    guard rc == SQLITE_OK, sqlite3_db_readonly(db, "main") == 1 else { return nil }
    sqlite3_busy_timeout(db, 1200)
    sqlite3_exec(
      db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY;", nil, nil,
      nil)
  }
  deinit { if db != nil { sqlite3_close_v2(db) } }
  func rows(_ sql: String) -> [Row]? {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_stmt_readonly(stmt) == 1 else { return nil }
    var result = [Row]()
    while true {
      let code = sqlite3_step(stmt)
      if code == SQLITE_DONE { return result }
      if code != SQLITE_ROW { return nil }
      var row = Row()
      for i in 0..<sqlite3_column_count(stmt) {
        if let data = sqlite3_column_text(stmt, i) {
          row[String(cString: sqlite3_column_name(stmt, i)).lowercased()] = String(cString: data)
        }
      }
      result.append(row)
    }
  }

}
// Only decode the protobuf fields needed for the time series.
// Field 2 is the kind, 3 is gain/loss, 4 is CFAbsoluteTime and 6 is the bundle.
struct Pulse: Hashable { let t: Double, key: Data, on: Bool, kind: Int }
func decode(_ bytes: UnsafeRawBufferPointer) -> Pulse? {
  var pos = 0
  var kind = 0
  var on: Int?
  var t: Double?
  var id: Data?
  func num() -> Int? {
    var n = 0
    for shift in stride(from: 0, through: 63, by: 7) {
      guard pos < bytes.count else { return nil }
      let b = Int(bytes[pos])
      pos += 1
      n |= (b & 127) << shift
      if b < 128 { return n }
    }
    return nil
  }
  while pos < bytes.count {
    guard let tag = num(), tag > 0 else { return nil }
    let f = tag >> 3
    switch tag & 7 {
    case 0:
      guard let value = num() else { return nil }
      if f == 2 { kind = value }
      if f == 3 { on = value }
    case 1:
      guard bytes.count - pos >= 8 else { return nil }
      if f == 4 {
        t = Double(bitPattern: bytes.loadUnaligned(fromByteOffset: pos, as: UInt64.self))
      }
      pos += 8
    case 2:
      guard let count = num(), count >= 0, count <= bytes.count - pos else { return nil }
      if f == 6 && count > 0 && count <= 1024 { id = Data(bytes[pos..<(pos + count)]) }
      pos += count
    case 5:
      guard bytes.count - pos >= 4 else { return nil }
      pos += 4
    default: return nil
    }
  }
  guard let t = t, valid(t), let id = id, let status = on, status == 0 || status == 1 else {
    return nil
  }
  return Pulse(t: t, key: id, on: status == 1, kind: kind)
}
func children(_ url: URL, dirs: Bool) -> [URL]? {
  guard
    let listing = try? fm.contentsOfDirectory(
      at: url,
      includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
      options: [.skipsHiddenFiles])
  else { return nil }
  return listing.filter { file in
    guard
      let v = try? file.resourceValues(forKeys: [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
      ]), v.isSymbolicLink == false
    else { return false }
    return dirs
      ? v.isDirectory == true : (v.isRegularFile == true && UInt64(file.lastPathComponent) != nil)
  }.sorted { $0.lastPathComponent < $1.lastPathComponent }
}
func tag(_ s: String?) -> String { (s ?? "").lowercased().replacingOccurrences(of: "-", with: "") }

let appID = "local.iPhoneActivityArchive"
let root = home.appendingPathComponent("Application Support/iPhoneActivityArchive")
let sourceRoot = home.appendingPathComponent("Biome/streams/restricted")
let dbFile = "archive.sqlite"
let focusName = "App.InFocus"
let watched = [
  focusName, "ScreenTime.AppUsage", "ScreenTime.WebUsage", "ScreenTime.NotificationUsage",
  "ScreenTime.Pickup", "ScreenTime.Pickups", "ScreenTime.DeviceUsage", "ScreenTime.ScreenUsage",
]
let zone = TimeZone(identifier: "America/Los_Angeles")!
var cal = Calendar(identifier: .gregorian)
cal.timeZone = zone
let now = Date.timeIntervalSinceReferenceDate
_ = umask(0o077)
struct Problem: Error, CustomStringConvertible {
  let description: String
  init(_ s: String) { description = s }
}
let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
final class WriteDB {
  var ptr: OpaquePointer?
  init(_ url: URL) throws {
    let rc = sqlite3_open_v2(
      url.path, &ptr, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW, nil)
    guard rc == SQLITE_OK else { throw Problem("Archive open failed (\(rc))") }
    sqlite3_busy_timeout(ptr, 6000)
    try exec(
      "PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;"
    )
  }
  deinit { sqlite3_close_v2(ptr) }
  func check(_ code: Int32) throws {
    if code != SQLITE_OK {
      throw Problem("SQLite error \(code): " + String(cString: sqlite3_errmsg(ptr)))
    }
  }
  func exec(_ sql: String) throws { try check(sqlite3_exec(ptr, sql, nil, nil, nil)) }
  func statement(_ sql: String) throws -> OpaquePointer {
    var st: OpaquePointer?
    try check(sqlite3_prepare_v2(ptr, sql, -1, &st, nil))
    guard let s = st else { throw Problem("Missing prepared statement") }
    return s
  }
  func read(_ sql: String, _ visit: (OpaquePointer) throws -> Void) throws {
    let q = try statement(sql)
    defer { sqlite3_finalize(q) }
    while true {
      let step = sqlite3_step(q)
      if step == SQLITE_DONE { return }
      guard step == SQLITE_ROW else { throw Problem("Archive read failed: \(step)") }
      try visit(q)
    }
  }
  func scalar(_ sql: String) throws -> String {
    var out = ""
    try read(sql) { if let v = sqlite3_column_text($0, 0) { out = String(cString: v) } }
    return out
  }
  func put(_ s: OpaquePointer, _ args: [Any?]) throws {
    sqlite3_reset(s)
    sqlite3_clear_bindings(s)
    for (i, a) in args.enumerated() {
      let j = Int32(i + 1)
      switch a {
      case let v as Data:
        try check(
          v.withUnsafeBytes { sqlite3_bind_blob(s, j, $0.baseAddress, Int32(v.count), transient) })
      case let v as String: try check(sqlite3_bind_text(s, j, v, -1, transient))
      case let v as Int: try check(sqlite3_bind_int64(s, j, Int64(v)))
      case let v as Double: try check(sqlite3_bind_double(s, j, v))
      case nil: try check(sqlite3_bind_null(s, j))
      default: throw Problem("Unsupported field type")
      }
    }
    let code = sqlite3_step(s)
    if code != SQLITE_DONE { try check(code) }
  }
  func run(_ sql: String, _ args: [Any?]) throws {
    let s = try statement(sql)
    defer { sqlite3_finalize(s) }
    try put(s, args)
  }
  func initialize() throws {
    try exec(
      """
       CREATE TABLE IF NOT EXISTS phone(singleton INTEGER PRIMARY KEY CHECK(singleton=1),peer TEXT NOT NULL,hardware TEXT NOT NULL,paired_cf REAL NOT NULL);
       CREATE TABLE IF NOT EXISTS raw_events(
        stream TEXT NOT NULL, segment TEXT NOT NULL, offset_bytes INTEGER NOT NULL, crc32 INTEGER NOT NULL,
        file_header BLOB NOT NULL, record_header BLOB NOT NULL, payload BLOB NOT NULL, trailer BLOB NOT NULL,
        recorded_cf REAL, time_cf REAL, bundle TEXT, in_focus INTEGER, kind INTEGER, saved_cf REAL NOT NULL,
        PRIMARY KEY(stream,segment,offset_bytes,crc32)) WITHOUT ROWID;
       CREATE INDEX IF NOT EXISTS by_event ON raw_events(stream,kind,time_cf);
       CREATE VIEW IF NOT EXISTS app_events AS
         SELECT DISTINCT time_cf,bundle,in_focus FROM raw_events WHERE stream='App.InFocus' AND kind=1 AND time_cf IS NOT NULL;
       CREATE TABLE IF NOT EXISTS sessions(start_cf REAL NOT NULL,end_cf REAL NOT NULL,bundle TEXT NOT NULL, PRIMARY KEY(start_cf,bundle,end_cf)) WITHOUT ROWID;
       CREATE TABLE IF NOT EXISTS daily(day TEXT PRIMARY KEY,foreground_s REAL NOT NULL,sum_s REAL NOT NULL,overlap_s REAL NOT NULL,starts INTEGER NOT NULL,unmatched INTEGER NOT NULL) WITHOUT ROWID;
       CREATE TABLE IF NOT EXISTS runs(id INTEGER PRIMARY KEY,run_cf REAL NOT NULL,mode TEXT NOT NULL,scanned INTEGER NOT NULL,added INTEGER NOT NULL,invalid INTEGER NOT NULL,unparsed INTEGER NOT NULL,latest_cf REAL,events INTEGER,pairs INTEGER,orphans INTEGER);
       PRAGMA user_version=1;
      """)
  }
}

func isPhone(_ code: String) -> Bool {
  code.range(of: "^iPhone[0-9]+,[0-9]+$", options: .regularExpression) != nil
}

// Remote folders use Biome peer IDs. Resolve hardware through the alternate
// identifier as well. An iOS platform flag alone cannot exclude an iPad.
func identify(_ db: WriteDB) throws -> String {
  let pinned = try db.scalar("SELECT peer FROM phone")
  let base = sourceRoot.appendingPathComponent("App.InFocus/remote")
  guard let dirs = children(base, dirs: true) else {
    throw Problem("App.InFocus is unavailable. Check Full Disk Access and the device sync state.")
  }
  var models = [String: Set<String>]()
  if let k = Store(home.appendingPathComponent("Application Support/Knowledge/knowledgeC.db")),
    let rows = k.rows(
      "SELECT ZDEVICEID, ZRAPPORTID, ZMODEL FROM ZSYNCPEER WHERE ZMODEL IS NOT NULL")
  {
    for row in rows {
      guard let hardware = row["zmodel"], !hardware.isEmpty else { continue }
      for field in ["zdeviceid", "zrapportid"] {
        let id = tag(row[field])
        if !id.isEmpty { models[id, default: []].insert(hardware) }
      }
    }
  }
  if let s = Store(home.appendingPathComponent("Biome/sync/sync.db")),
    let peers = s.rows(
      "SELECT device_identifier, ids_device_identifier, model FROM DevicePeer WHERE me=0")
  {
    for peer in peers {
      let id = tag(peer["device_identifier"])
      guard !id.isEmpty else { continue }
      let matches = models[tag(peer["ids_device_identifier"])] ?? []
      models[id, default: []].formUnion(matches)
      if let hardware = peer["model"],
        isPhone(hardware) || hardware.hasPrefix("iPad") || hardware.hasPrefix("Mac")
      {
        models[id, default: []].insert(hardware)
      }
    }
  }
  if !pinned.isEmpty {
    let hardware = try db.scalar("SELECT hardware FROM phone")
    let mapped = models[tag(pinned)] ?? []
    guard dirs.contains(where: { $0.lastPathComponent == pinned }), isPhone(hardware),
      mapped.isEmpty || mapped == [hardware]
    else { throw Problem("Pinned iPhone missing or changed. No other device was imported.") }
    return pinned
  }
  let pref = root.appendingPathComponent("preferred-model.txt")
  var preferred: String?
  if fm.fileExists(atPath: pref.path) {
    let code = try String(contentsOf: pref, encoding: .utf8).trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard isPhone(code) else {
      throw Problem("Invalid preferred-model.txt. Expected an iPhone hardware identifier.")
    }
    preferred = code
  }
  var candidates = [(String, String)]()
  for dir in dirs {
    let id = dir.lastPathComponent
    guard let matches = models[tag(id)], matches.count == 1, let hardware = matches.first,
      isPhone(hardware),
      preferred == nil || preferred == hardware, let files = children(dir, dirs: false),
      !files.isEmpty
    else { continue }
    candidates.append((id, hardware))
  }
  guard candidates.count == 1, let (id, hardware) = candidates.first else {
    throw Problem(
      "Found " + String(candidates.count)
        + " eligible iPhones. Need exactly one. Check sync or set preferred-model.txt before the first import."
    )
  }
  try db.run("INSERT INTO phone VALUES (1,?,?,?)", [id, hardware, now])
  return id
}
// SEGB v2 uses a 32-byte segment header and a reverse index of 16-byte
// entries. Multiple states may refer to one record. Keep only live records.
struct Parsed {
  var scanned = 0, added = 0, invalid = 0, unparsed = 0, skipped = 0
  mutating func ingest(
    _ data: Data, stream: String, segment: String, db: WriteDB, ins: OpaquePointer
  ) throws {
    try data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
      func word(_ at: Int) -> Int { Int(b.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
      guard b.count >= 32, word(0) == 0x4247_4553, word(4) <= (b.count - 32) / 16 else {
        invalid += 1
        return
      }
      let table = b.count - word(4) * 16
      var ends = [Int: Int]()
      for at in stride(from: b.count - 16, through: table, by: -16) {
        let end = word(at) + 32
        if end > 32 && end <= table && word(at + 4) != 0 { ends[end] = at }
      }
      let header = Data(b[0..<32])
      var start = 32
      for end in ends.keys.sorted() {
        defer { start = (end + 3) & ~3 }
        guard let off = ends[end], word(off + 4) == 1 else {
          skipped += 1
          continue
        }
        guard start + 8 < end else {
          invalid += 1
          continue
        }
        let body = UnsafeRawBufferPointer(rebasing: b[start + 8..<end])
        let crc = word(start)
        guard Int(crc32(0, body.bindMemory(to: Bytef.self).baseAddress, uInt(body.count))) == crc
        else {
          invalid += 1
          continue
        }
        let e = stream == focusName ? decode(body) : nil
        if stream == focusName && e == nil { unparsed += 1 }
        let rt = Double(bitPattern: b.loadUnaligned(fromByteOffset: off + 8, as: UInt64.self))
        let name = e.flatMap { String(data: $0.key, encoding: .utf8) }
        let seq: Int? = e.map { $0.on ? 1 : 0 }
        let rtValue: Double? = rt.isFinite ? rt : nil
        // Original bytes are never decoded and re-serialized for storage.
        let vals: [Any?] = [
          stream, segment, start, crc, header, Data(b[start..<start + 8]), Data(body),
          Data(b[off..<off + 16]), rtValue, e?.t, name, seq, e?.kind, now,
        ]
        try db.put(ins, vals)
        scanned += 1
        added += Int(sqlite3_changes(db.ptr))
      }
    }
  }
  mutating func collect(_ db: WriteDB, _ peer: String) throws {
    let ins = try db.statement(
      "INSERT OR IGNORE INTO raw_events VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
    defer { sqlite3_finalize(ins) }
    for stream in watched {
      let dir = sourceRoot.appendingPathComponent(stream + "/remote/" + peer)
      if (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
        throw Problem("Refusing a symlinked device directory.")
      }
      guard let files = children(dir, dirs: false), !files.isEmpty else {
        if stream == focusName {
          throw Problem("No segment for pinned iPhone. Previous archive retained.")
        }
        continue
      }
      for f in files {
        guard let size = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize,
          size < 268_435_456, let d = try? Data(contentsOf: f)
        else {
          invalid += 1
          continue
        }
        try ingest(d, stream: stream, segment: f.lastPathComponent, db: db, ins: ins)
      }
    }
  }
}
struct Slice: Equatable { let start: Double, end: Double, bundle: String }
struct Tally { var net = 0.0, gross = 0.0, starts = 0, unmatched = 0 }
// Keep incomplete events for later imports. The daily measure is the union
// of all paired foreground intervals clipped at Pacific calendar midnights.
struct Stats {
  var events = 0, orphans = 0, latest = 0.0, first = 0.0
  var spans = [Slice](), totals = [String: Tally]()
  mutating func aggregate(_ d: WriteDB) throws {
    var active = [String: Double]()
    func orphan(_ time: Double) {
      orphans += 1
      totals[day(time), default: Tally()].unmatched += 1
    }
    try d.read(
      "SELECT time_cf,bundle,in_focus FROM app_events WHERE bundle IS NOT NULL ORDER BY time_cf,in_focus,bundle"
    ) { s in
      let t = sqlite3_column_double(s, 0)
      let key = String(cString: sqlite3_column_text(s, 1))
      if events == 0 { first = t }
      latest = t
      events += 1
      if sqlite3_column_int(s, 2) == 1 {
        if let old = active.updateValue(t, forKey: key) { orphan(old) }
      } else if let start = active.removeValue(forKey: key) {
        if t > start && t - start <= 86400 {
          spans.append(Slice(start: start, end: t, bundle: key))
        } else {
          orphan(start)
          orphan(t)
        }
      } else {
        orphan(t)
      }
    }
    for start in active.values { orphan(start) }
    spans.sort { $0.start < $1.start }
    var frontier = 0.0
    for span in spans {
      var a = span.start
      totals[day(a), default: Tally()].starts += 1
      while a < span.end {
        let b = cal.dateInterval(of: .day, for: Date(timeIntervalSinceReferenceDate: a))!.end
          .timeIntervalSinceReferenceDate
        let end = min(b, span.end)
        guard end > a else { throw Problem("Midnight split failed") }
        let label = day(a)
        totals[label, default: Tally()].gross += end - a
        totals[label, default: Tally()].net += max(0, end - max(frontier, a))
        frontier = max(frontier, end)
        a = end
      }
    }
  }
  func store(_ db: WriteDB) throws {
    guard !spans.isEmpty else { throw Problem("Missing usable pairs. No daily totals replaced.") }
    try db.exec("DELETE FROM daily; DELETE FROM sessions;")
    let rows = try db.statement("INSERT INTO sessions VALUES(?,?,?)")
    defer { sqlite3_finalize(rows) }
    for s in spans { try db.put(rows, [s.start, s.end, s.bundle]) }
    let daily = try db.statement("INSERT INTO daily VALUES(?,?,?,?,?,?)")
    defer { sqlite3_finalize(daily) }
    for key in totals.keys.sorted() {
      let t = totals[key]!
      try db.put(daily, [key, t.net, t.gross, max(0, t.gross - t.net), t.starts, t.unmatched])
    }
  }
  func csv() -> String {
    var lines = [
      "date_pacific,foreground_hh_mm_ss,foreground_seconds,overlap_removed_seconds,paired_starts,unpaired_events,coverage"
    ]
    var cur = cal.startOfDay(for: Date(timeIntervalSinceReferenceDate: first))
    let stop = cal.startOfDay(for: Date(timeIntervalSinceReferenceDate: now))
    while cur <= stop {
      let label = day(cur.timeIntervalSinceReferenceDate)
      defer { cur = cal.date(byAdding: .day, value: 1, to: cur)! }
      guard let x = totals[label], x.net > 0 else {
        lines.append(label + ",,,,,,no_paired_data")
        continue
      }
      let s = Int(x.net.rounded())
      let formatted = String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
      let status =
        cur == stop
        ? "in_progress"
        : (label == day(first)
          ? "first_observed" : (label == day(latest) ? "last_observed" : "observed"))
      lines.append(
        [
          label, formatted, String(x.net), String(max(0, x.gross - x.net)), String(x.starts),
          String(x.unmatched), status,
        ].joined(separator: ","))
    }
    return lines.joined(separator: "\n") + "\n"
  }
}
func backup(_ db: WriteDB, root: URL, first: Bool) throws {
  let dst = root.appendingPathComponent("backup.sqlite")
  if !first,
    let dt = try? dst.resourceValues(forKeys: [.contentModificationDateKey])
      .contentModificationDate, cal.isDate(dt, inSameDayAs: Date())
  {
    return
  }
  let tmp = root.appendingPathComponent("snapshot-" + UUID().uuidString + ".sqlite")
  defer { try? fm.removeItem(at: tmp) }
  try db.run("VACUUM INTO ?", [tmp.path])
  guard let snap = Store(tmp), snap.rows("PRAGMA quick_check")?.first?["quick_check"] == "ok" else {
    throw Problem("Backup validation failed")
  }
  guard rename(tmp.path, dst.path) == 0 else { throw Problem("Unable to place backup") }
}
func archive(_ mode: String, at folder: URL) throws -> String {
  let db = try WriteDB(folder.appendingPathComponent(dbFile))
  try db.initialize()
  try db.exec("BEGIN IMMEDIATE")
  var committed = false
  defer { if !committed { try? db.exec("ROLLBACK") } }
  let peer = try identify(db)
  var r = Parsed()
  try r.collect(db, peer)
  var stats = Stats()
  try stats.aggregate(db)
  let first = try db.scalar("SELECT count(*) FROM runs") == "0"
  if first || r.added > 0 { try stats.store(db) }
  try db.run(
    "INSERT INTO runs(run_cf,mode,scanned,added,invalid,unparsed,latest_cf,events,pairs,orphans) VALUES(?,?,?,?,?,?,?,?,?,?)",
    [
      now, mode, r.scanned, r.added, r.invalid, r.unparsed, stats.latest, stats.events,
      stats.spans.count, stats.orphans,
    ])
  try db.exec("COMMIT")
  committed = true
  try stats.csv().write(
    to: folder.appendingPathComponent("daily.csv"), atomically: true, encoding: .utf8)
  var text =
    "One pinned iPhone · America/Los_Angeles\nLast check: " + stamp(now) + " (" + mode + ")\n"
  text += "Range: " + stamp(stats.first) + " — " + stamp(stats.latest) + "\n"
  text +=
    "App events: \(stats.events). Paired intervals: \(stats.spans.count). Unmatched: \(stats.orphans).\n"
  text +=
    "Read: \(r.scanned). Newly stored: \(r.added). Integrity warnings: \(r.invalid). Not decoded: \(r.unparsed).\n"
  if now - stats.latest > 36 * 3600 {
    text += "Warning: No fresh phone events for more than 36 hours. Check synchronization.\n"
  }
  try backup(db, root: folder, first: first)
  return text
}
#if !ARCHIVE_TEST
  func scheduledJob() throws -> String {
    let label = appID + ".hourly"
    let agents = home.appendingPathComponent("LaunchAgents")
    try fm.createDirectory(
      at: agents, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let plist = agents.appendingPathComponent(label + ".plist")
    guard let exe = Bundle.main.executableURL else { throw Problem("Missing application URL") }
    if exe.pathComponents.contains(".build") {
      throw Problem("Move the app out of .build before installing the hourly job.")
    }
    let config: [String: Any] = [
      "Label": label, "ProgramArguments": [exe.path, "--scheduled"], "RunAtLoad": true,
      "StartCalendarInterval": ["Minute": 17], "ProcessType": "Background", "LowPriorityIO": true,
      "AssociatedBundleIdentifiers": [appID],
    ]
    let data = try PropertyListSerialization.data(
      fromPropertyList: config, format: .xml, options: 0)
    if fm.fileExists(atPath: plist.path) {
      guard
        let prev = try? PropertyListSerialization.propertyList(
          from: Data(contentsOf: plist), format: nil) as? NSDictionary, prev.isEqual(to: config)
      else { throw Problem("Existing schedule differs, retained unchanged") }
    } else {
      try data.write(to: plist, options: .withoutOverwriting)
    }
    func launch(_ a: [String]) throws -> Int32 {
      let t = Process()
      t.executableURL = URL(fileURLWithPath: "/bin/launchctl")
      t.arguments = a
      t.standardOutput = FileHandle.nullDevice
      t.standardError = FileHandle.nullDevice
      try t.run()
      t.waitUntilExit()
      return t.terminationStatus
    }
    let user = "gui/\(getuid())"
    if try launch(["print", user + "/" + label]) != 0 {
      let code = try launch(["bootstrap", user, plist.path])
      if code != 0 && (try? launch(["print", user + "/" + label])) != 0 {
        throw Problem("LaunchAgent not registered (\(code))")
      }
    }
    return "Hourly at :17, at login and after missed calendar triggers."
  }
  func runArchive(scheduled: Bool) -> Bool {
    do {
      try fm.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let attr = try fm.attributesOfItem(atPath: root.path)
      guard attr[.type] as? FileAttributeType == .typeDirectory,
        attr[.ownerAccountID] as? NSNumber == NSNumber(value: getuid())
      else { return false }
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    } catch { return false }
    let note = root.appendingPathComponent("status.txt")
    let install = root.appendingPathComponent("schedule.txt")
    var ok = true
    do {
      let fd = open(
        root.appendingPathComponent(".lock").path, O_CREAT | O_WRONLY | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { throw Problem("Unable to open lock") }
      defer { close(fd) }
      guard flock(fd, LOCK_EX) == 0 else { throw Problem("Failed to obtain lock") }
      let msg = try archive(scheduled ? "scheduled" : "manual", at: root)
      try msg.write(to: note, atomically: true, encoding: .utf8)
    } catch {
      ok = false
      try? ("Check failed " + stamp(now) + "\n" + String(describing: error) + "\n").write(
        to: note, atomically: true, encoding: .utf8)
    }
    if !scheduled && ok {
      do { try scheduledJob().write(to: install, atomically: true, encoding: .utf8) } catch {
        ok = false
        try? String(describing: error).write(to: install, atomically: true, encoding: .utf8)
      }
    }
    return ok
  }
  // Finder launch performs a backfill and installs the login/calendar job.
  // Scheduled launches have no GUI and never change the launch configuration.
  if CommandLine.arguments.contains("--scheduled") { exit(runArchive(scheduled: true) ? 0 : 1) }
  final class Panel: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
      let wnd = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 600, height: 295),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
      window = wnd
      wnd.title = "iPhone Activity Archive"
      wnd.isReleasedWhenClosed = false
      let text = NSTextField(wrappingLabelWithString: "Checking local iPhone activity…")
      text.frame = NSRect(x: 24, y: 60, width: 552, height: 208)
      text.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
      text.isSelectable = true
      wnd.contentView!.addSubview(text)
      let btn = NSButton(title: "Show Archive", target: self, action: #selector(reveal))
      btn.frame = NSRect(x: 18, y: 14, width: 150, height: 32)
      wnd.contentView!.addSubview(btn)
      let quit = NSButton(title: "Close", target: self, action: #selector(done))
      quit.frame = NSRect(x: 480, y: 14, width: 104, height: 32)
      wnd.contentView!.addSubview(quit)
      wnd.center()
      wnd.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      DispatchQueue.main.async {
        let ok = runArchive(scheduled: false)
        let status =
          (try? String(contentsOf: root.appendingPathComponent("status.txt"), encoding: .utf8))
          ?? "Failed to read status."
        let schedule =
          (try? String(contentsOf: root.appendingPathComponent("schedule.txt"), encoding: .utf8))
          ?? ""
        text.stringValue =
          (ok ? "Local archive updated\n\n" : "Action required\n\n") + status + "\n" + schedule
      }
    }
    @objc func reveal() { NSWorkspace.shared.open(root) }
    @objc func done() { NSApp.terminate(nil) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  }
  let application = NSApplication.shared
  let delegate = Panel()
  application.delegate = delegate
  application.setActivationPolicy(.regular)
  application.run()
#endif

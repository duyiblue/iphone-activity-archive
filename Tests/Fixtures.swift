#if ARCHIVE_TEST
  // This file is compiled together with Sources/main.swift only in test.sh.
  // All bytes below are generated in memory. No Apple data is used.
  func little<T: FixedWidthInteger>(_ value: T) -> Data {
    var copy = value.littleEndian
    return withUnsafeBytes(of: &copy) { Data($0) }
  }
  func segment(_ rows: [(Double, String, Bool, UInt8)]) -> Data {
    var block = Data("SEGB".utf8)
    block.append(little(UInt32(rows.count)))
    block.append(Data(repeating: 0, count: 24))
    var footer = Data()
    for (time, name, gain, kind) in rows {
      var event = Data([0x10, kind, 0x18, gain ? 1 : 0, 0x21])
      event.append(little(time.bitPattern))
      event.append(contentsOf: [0x32, UInt8(name.utf8.count)])
      event.append(contentsOf: name.utf8)
      let sum = event.withUnsafeBytes { b in
        UInt32(crc32(0, b.bindMemory(to: Bytef.self).baseAddress, uInt(b.count)))
      }
      block.append(little(sum))
      block.append(little(UInt32(0)))
      block.append(event)
      var entry = little(UInt32(block.count - 32))
      entry.append(little(UInt32(1)))
      entry.append(little(time.bitPattern))
      footer = entry + footer
      while block.count % 4 != 0 { block.append(0) }
    }
    return block + footer
  }
  func fixtureTests() throws {
    guard home.lastPathComponent.hasPrefix("archive-tests-"),
      home.deletingLastPathComponent().standardizedFileURL.path
        == testRoot.standardizedFileURL.path
    else { throw Problem("Refusing to create a fixture outside a fresh temporary directory") }
    try fm.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: home) }
    func folder(_ path: String) throws -> URL {
      let u = home.appendingPathComponent(path)
      try fm.createDirectory(at: u, withIntermediateDirectories: true)
      return u
    }
    let k = try WriteDB(
      try folder("Application Support/Knowledge").appendingPathComponent("knowledgeC.db"))
    try k.exec(
      """
      CREATE TABLE ZSYNCPEER(ZDEVICEID TEXT,ZRAPPORTID TEXT,ZMODEL TEXT);
      INSERT INTO ZSYNCPEER VALUES ('x','id1','iPhone999,1'),('y','id2','iPad999,1'),('z','id3','iPhone999,3');
      """)
    let s = try WriteDB(try folder("Biome/sync").appendingPathComponent("sync.db"))
    try s.exec(
      """
      CREATE TABLE DevicePeer(device_identifier TEXT,ids_device_identifier TEXT,model TEXT,me INTEGER);
      INSERT INTO DevicePeer VALUES ('one','id1','ios',0),('tablet','id2','ios',0),('two','id3','ios',0);
      """)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let t = ISO8601DateFormatter().date(from: "2024-03-10T08:00:00Z")!
      .timeIntervalSinceReferenceDate
    let data = segment([
      (t - 60.125, "A", true, 1), (t - 20, "B", true, 1), (t - 5, "overlay", true, 3),
      (t, "B", false, 1), (t + 50.25, "A", false, 1), (t + 99, "orphan", true, 1),
    ])
    let prefix = "Biome/streams/restricted/App.InFocus/remote/"
    for id in ["one", "tablet", "two", "unknown"] {
      try data.write(
        to: try folder(prefix + id).appendingPathComponent(id == "one" ? "100" : "222"))
    }
    func mustRefuse(_ reason: String) throws {
      do { _ = try archive("fixture", at: root) } catch let err as Problem
        where err.description.contains(reason)
      { return }
      throw Problem("Expected refusal: " + reason)
    }
    try mustRefuse("eligible iPhones")
    try "iPhone999,1".write(
      to: root.appendingPathComponent("preferred-model.txt"), atomically: true, encoding: .utf8)
    _ = try archive("fixture", at: root)
    _ = try archive("fixture", at: root)
    let db = try WriteDB(root.appendingPathComponent(dbFile))
    func expect(_ query: String, _ expected: String) throws {
      let value = try db.scalar(query)
      if value != expected { throw Problem("Test failed: " + query + ", got " + value) }
    }
    try expect("SELECT peer FROM phone", "one")
    try expect("SELECT count(*) FROM raw_events", "6")
    try expect("SELECT count(*) FROM raw_events WHERE segment!='100'", "0")
    try expect("SELECT added FROM runs ORDER BY id DESC LIMIT 1", "0")
    try expect("SELECT count(*) FROM app_events", "5")
    try expect("SELECT count(*) FROM sessions", "2")
    try expect("SELECT orphans FROM runs LIMIT 1", "1")
    try expect("SELECT foreground_s FROM daily WHERE day='2024-03-09'", "60.125")
    try expect("SELECT overlap_s FROM daily WHERE day='2024-03-09'", "20.0")
    try expect("SELECT foreground_s FROM daily WHERE day='2024-03-10'", "50.25")
    let backup = Store(root.appendingPathComponent("backup.sqlite"))
    guard backup?.rows("PRAGMA quick_check")?.first?["quick_check"] == "ok" else {
      throw Problem("Invalid snapshot")
    }
    let target = home.appendingPathComponent(prefix + "one/100")
    var damaged = data
    damaged[40] ^= 1
    try damaged.write(to: target)
    _ = try archive("fixture", at: root)
    try expect("SELECT invalid FROM runs ORDER BY id DESC LIMIT 1", "1")
    try expect("SELECT count(*) FROM raw_events", "6")
    try segment([(t + 102, "orphan", false, 1)]).write(to: target)
    _ = try archive("fixture", at: root)
    try expect("SELECT count(*) FROM raw_events", "7")
    try expect("SELECT count(*) FROM sessions", "3")
    try expect("SELECT orphans FROM runs ORDER BY id DESC LIMIT 1", "0")
    try fm.removeItem(at: target.deletingLastPathComponent())
    try mustRefuse("Pinned iPhone missing")
    try expect("SELECT count(*) FROM raw_events", "7")
    try expect("PRAGMA integrity_check", "ok")
    print(
      "Passed: phone selection, pinning, source loss, duplicate imports, CRC validation, late events, pairing, overlays, overlap, day boundaries and backup."
    )
  }
  do { try fixtureTests() } catch {
    fputs("Test failure: " + String(describing: error) + "\n", stderr)
    exit(1)
  }
#endif

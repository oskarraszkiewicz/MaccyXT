import Foundation
import SQLite3

/// Owns a single read-only connection. No SQLite work runs on the main actor.
actor UnicodeDatabase {
  private let url: URL?
  private let searchLanguage: String
  private var connection: OpaquePointer?
  private var supportedPositions: [Int]?
  private var groupedSupportedPositions: [String: [Int]] = [:]
  private var skinTonePositions: (tone: EmojiSkinTone, positions: [Int])?
  private var skinToneIndex: EmojiSkinToneIndex?
  private static let columns = "value, name, codepoints, category, subgroup, base_name, keywords, popularity, has_variants"
  private static let supportBatchSize = 2_048

  init(url: URL?, language: String = Bundle.main.preferredLocalizations.first ?? "en") {
    self.url = url
    searchLanguage = Locale(identifier: language).language.languageCode?.identifier ?? "en"
  }

  deinit { sqlite3_close(connection) }

  func count(query: String? = nil, supportedOnly: Bool = false) throws -> Int {
    if supportedOnly {
      if query == nil { return try supportedPositionIndex().count }
      return try filteredCount(query: query)
    }
    let filter = Self.filter(query, language: searchLanguage)
    return try statement("SELECT count(*) FROM characters\(filter.sql)", values: filter.values) { statement in
      try step(statement)
      return Int(sqlite3_column_int64(statement, 0))
    }
  }

  /// Returns the number of variant/value groups, with emoji, presentation and
  /// styled variants represented by a single item. The regular `count` API is
  /// intentionally kept unchanged because other consumers need every Unicode
  /// scalar in the database.
  func groupedCount(
    query: String? = nil, supportedOnly: Bool = false, skinTone: EmojiSkinTone? = nil
  ) throws -> Int {
    if let skinTone {
      return try groupedSupportedPositionIndex(
        query: query, skinTone: skinTone, supportedOnly: supportedOnly
      ).count
    }
    if supportedOnly { return try groupedSupportedPositionIndex(query: query).count }
    let grouped = groupedQuery(query, select: "c.value")
    return try statement(grouped.sql, values: grouped.values) { statement in
      var count = 0
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        count += 1
      }
      return count
    }
  }

  func page(
    query: String? = nil, offset: Int, limit: Int, supportedOnly: Bool = false
  ) throws -> [UnicodeCharacter] {
    guard offset >= 0, limit > 0 else { return [] }
    if supportedOnly {
      if query == nil { return try supportedPage(offset: offset, limit: limit) }
      return try filteredPage(query: query, offset: offset, limit: limit)
    }
    let filter = Self.filter(query, language: searchLanguage)
    let order = query == nil ? "position" : "popularity DESC, position"
    let sql = "SELECT \(Self.columns) FROM characters\(filter.sql) ORDER BY \(order) LIMIT ? OFFSET ?"
    return try statement(sql, values: filter.values) { statement in
      let next = Int32(filter.values.count + 1)
      sqlite3_bind_int64(statement, next, Int64(limit))
      sqlite3_bind_int64(statement, next + 1, Int64(offset))
      return try readItems(statement)
    }
  }

  /// Returns one representative for each variant/value group. Presentation
  /// variants (with or without a variation selector) and styled Unicode
  /// characters share one group. For a variant group the representative is
  /// the last source entry.
  func groupedPage(
    query: String? = nil, offset: Int, limit: Int, supportedOnly: Bool = false,
    skinTone: EmojiSkinTone? = nil
  ) throws -> [UnicodeCharacter] {
    guard offset >= 0, limit > 0 else { return [] }
    if let skinTone {
      let positions = try groupedSupportedPositionIndex(
        query: query, skinTone: skinTone, supportedOnly: supportedOnly,
        prefixLimit: query == nil && supportedOnly && offset == 0 ? limit : nil
      )
      guard offset < positions.count else { return [] }
      let end = offset + min(limit, positions.count - offset)
      let items = try groupedItems(at: Array(positions[offset..<end]))
      let index = try emojiSkinToneIndex()
      return items.map { index.applying(skinTone, to: $0) }
    }
    if supportedOnly {
      let positions = try groupedSupportedPositionIndex(query: query)
      guard offset < positions.count else { return [] }
      let end = min(positions.count, offset + limit)
      return try groupedItems(at: Array(positions[offset..<end]))
    }
    let grouped = groupedQuery(
      query,
      select: "c.value, c.name, c.codepoints, c.category, c.subgroup, c.base_name, c.keywords, c.popularity, c.has_variants"
    )
    return try statement(grouped.sql, values: grouped.values) { statement in
      var skipped = 0
      var result: [UnicodeCharacter] = []
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        let item = try readItem(statement)
        if supportedOnly && !CharacterSupport.isSupported(item.value) { continue }
        if skipped < offset {
          skipped += 1
        } else {
          result.append(item)
          if result.count == limit { break }
        }
      }
      return result
    }
  }

  /// Count and first-page decoding share the same supported-position scan,
  /// including filtered searches which deliberately have no retained index.
  func groupedPageWithCount(
    query: String?, limit: Int, skinTone: EmojiSkinTone? = nil
  ) throws -> (count: Int, items: [UnicodeCharacter]) {
    let positions = try groupedSupportedPositionIndex(query: query, skinTone: skinTone)
    let items = try groupedItems(at: Array(positions.prefix(max(0, limit))))
    if let skinTone {
      let index = try emojiSkinToneIndex()
      return (positions.count, items.map { index.applying(skinTone, to: $0) })
    }
    return (positions.count, items)
  }

  func emojiSkinToneIndex() throws -> EmojiSkinToneIndex {
    if let skinToneIndex { return skinToneIndex }
    let entries = try statement(
      "SELECT position, \(Self.columns) FROM characters WHERE category IS NOT NULL ORDER BY position"
    ) { statement in
      var entries: [EmojiSkinToneIndex.Entry] = []
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        entries.append(EmojiSkinToneIndex.Entry(
          position: Int(sqlite3_column_int64(statement, 0)),
          character: try readItem(statement, columnOffset: 1)
        ))
      }
      return entries
    }
    let index = EmojiSkinToneIndex(entries: entries)
    try Task.checkCancellation()
    skinToneIndex = index
    return index
  }

  func items(for values: [String], supportedOnly: Bool = false) throws -> [UnicodeCharacter] {
    try values.compactMap { value in
      let item = try statement(
        "SELECT \(Self.columns) FROM characters WHERE value = ? ORDER BY position LIMIT 1",
        values: [value.precomposedStringWithCanonicalMapping]
      ) { try readItems($0).first }
      return supportedOnly && !CharacterSupport.isSupported(item?.value ?? "") ? nil : item
    }
  }

  /// Keep the stored identity even if its original tone cannot be rendered.
  /// Support is checked on the globally displayed variant, off the main actor.
  func storedItems(for values: [String], skinTone: EmojiSkinTone) throws -> [UnicodeCharacter] {
    let index = try emojiSkinToneIndex()
    return try items(for: values).filter { CharacterSupport.isSupported(index.applying(skinTone, to: $0).value) }
  }

  func variants(baseName: String, supportedOnly: Bool = false) throws -> [UnicodeCharacter] {
    let items = try statement(
      "SELECT \(Self.columns) FROM characters WHERE base_name = ? AND has_variants = 1 ORDER BY position",
      values: [baseName]
    ) { try readItems($0) }
    return supportedOnly ? items.filter { CharacterSupport.isSupported($0.value) } : items
  }

  func presentationVariants(value: String, supportedOnly: Bool = false) throws -> [UnicodeCharacter] {
    let sql = """
      SELECT \(Self.columns)
      FROM characters
      WHERE presentation_value = ?
      ORDER BY position
      """
    let items = try statement(sql, values: [Self.presentationValue(value)]) { try readItems($0) }
    return supportedOnly ? items.filter { CharacterSupport.isSupported($0.value) } : items
  }

  func releaseMemory() {
    // A later request reopens the small read-only connection on demand.
    // Actor isolation ensures no statement is executing when it is closed.
    sqlite3_close(connection)
    connection = nil
  }

  private func open() throws {
    guard connection == nil else { return }
    guard let url else { throw CocoaError(.fileNoSuchFile) }
    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
      let error = databaseError(database)
      sqlite3_close(database)
      throw error
    }
    connection = database
    do {
      // Bound the page cache to 1 MiB and avoid mapping the complete database.
      guard sqlite3_exec(database, "PRAGMA cache_size = -1024; PRAGMA mmap_size = 0;", nil, nil, nil) == SQLITE_OK else {
        throw databaseError(database)
      }
      let version = try statement("PRAGMA user_version") { statement in
        try step(statement)
        return sqlite3_column_int(statement, 0)
      }
      guard version == 5 else { throw CocoaError(.fileReadCorruptFile) }
    } catch {
      sqlite3_close(database)
      connection = nil
      throw error
    }
  }

  private func statement<T>(
    _ sql: String, values: [String] = [], read: (OpaquePointer) throws -> T
  ) throws -> T {
    try Task.checkCancellation()
    try open()
    var prepared: OpaquePointer?
    guard sqlite3_prepare_v2(connection, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
      throw databaseError(connection)
    }
    defer { sqlite3_finalize(prepared) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, value) in values.enumerated() {
      guard sqlite3_bind_text(prepared, Int32(index + 1), value, -1, transient) == SQLITE_OK else {
        throw databaseError(connection)
      }
    }
    sqlite3_progress_handler(connection, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
    defer { sqlite3_progress_handler(connection, 0, nil, nil) }
    return try read(prepared)
  }

  @discardableResult
  private func step(_ statement: OpaquePointer) throws -> Int32 {
    let result = sqlite3_step(statement)
    if result == SQLITE_INTERRUPT { throw CancellationError() }
    guard result == SQLITE_ROW || result == SQLITE_DONE else { throw databaseError(connection) }
    return result
  }

  private func readItems(_ statement: OpaquePointer) throws -> [UnicodeCharacter] {
    var items: [UnicodeCharacter] = []
    while try step(statement) == SQLITE_ROW {
      try Task.checkCancellation()
      items.append(try readItem(statement))
    }
    return items
  }

  private func readItem(_ statement: OpaquePointer) throws -> UnicodeCharacter {
    try readItem(statement, columnOffset: 0)
  }

  private func readItem(_ statement: OpaquePointer, columnOffset: Int32) throws -> UnicodeCharacter {
    let keywords = try JSONDecoder().decode([String].self, from: Data(text(statement, columnOffset + 6).utf8))
    return UnicodeCharacter(
      value: text(statement, columnOffset), name: text(statement, columnOffset + 1),
      codepoints: text(statement, columnOffset + 2), group: optionalText(statement, columnOffset + 3),
      subgroup: optionalText(statement, columnOffset + 4), baseName: optionalText(statement, columnOffset + 5),
      keywords: keywords, popularity: Int(sqlite3_column_int64(statement, columnOffset + 7)),
      hasVariants: sqlite3_column_int(statement, columnOffset + 8) != 0
    )
  }

  private func groupedSupportedPositionIndex(
    query: String?, skinTone: EmojiSkinTone? = nil, supportedOnly: Bool = true,
    prefixLimit: Int? = nil
  ) throws -> [Int] {
    if query == nil, supportedOnly, let skinTone, let cached = skinTonePositions, cached.tone == skinTone {
      return cached.positions
    }
    let index = try skinTone.map { _ in try emojiSkinToneIndex() }
    let key = query == nil && skinTone == nil && supportedOnly ? "all" : nil
    if let key, let positions = groupedSupportedPositions[key] { return positions }
    let grouped: (sql: String, values: [String])
    let previewLimit: Int?
    // Searches need dynamic grouping because a query can match a non-representative variant.
    if query == nil, try hasPickerOrder() {
      grouped = ("SELECT position, value FROM picker_order ORDER BY ordinal", [])
      previewLimit = prefixLimit
    } else {
      previewLimit = nil
      grouped = groupedQuery(query, select: "c.position, c.value")
    }
    let batchSize = min(previewLimit ?? Self.supportBatchSize, Self.supportBatchSize)
    let positions = try statement(grouped.sql, values: grouped.values) { statement in
      var result: [Int] = []
      var pendingPositions: [Int] = []
      var pendingValues: [String] = []
      var emittedSkinTonePositions = Set<Int>()
      func flush() {
        let supported = supportedOnly
          ? CharacterSupport.supportedValues(pendingValues)
          : Array(repeating: true, count: pendingValues.count)
        result.append(contentsOf: zip(pendingPositions, supported).compactMap { $1 ? $0 : nil })
        pendingPositions.removeAll(keepingCapacity: true)
        pendingValues.removeAll(keepingCapacity: true)
      }
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        let position = Int(sqlite3_column_int64(statement, 0))
        let value = text(statement, 1)
        if let skinTone, let replacement = index?.replacement(for: value, tone: skinTone) {
          // Normalize and deduplicate before pagination. Mixed-tone couples
          // and their uniform-tone forms must not occupy duplicate cells.
          guard emittedSkinTonePositions.insert(replacement.position).inserted else { continue }
          pendingPositions.append(replacement.position)
          pendingValues.append(replacement.character.value)
        } else {
          pendingPositions.append(position)
          pendingValues.append(value)
        }
        if pendingValues.count == batchSize {
          flush()
          // A cold picker can display its first page before scanning the rest.
          if let previewLimit, result.count >= previewLimit { return result }
        }
      }
      if !pendingValues.isEmpty { flush() }
      return result
    }
    // A prefix is never a complete scroll index, even if it fills a page exactly.
    if previewLimit != nil { return positions }
    if let key { groupedSupportedPositions[key] = positions }
    if query == nil, supportedOnly, let skinTone {
      // Retain only the active tone's browsing positions, not six full indexes.
      skinTonePositions = (skinTone, positions)
    }
    return positions
  }

  private func hasPickerOrder() throws -> Bool {
    try statement("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'picker_order'") {
      try step($0) == SQLITE_ROW
    }
  }

  private func groupedItems(at positions: [Int]) throws -> [UnicodeCharacter] {
    guard !positions.isEmpty else { return [] }
    let placeholders = Array(repeating: "?", count: positions.count).joined(separator: ",")
    let sql = "SELECT position, \(Self.columns) FROM characters WHERE position IN (\(placeholders))"
    return try statement(sql, values: positions.map(String.init)) { statement in
      var items: [Int: UnicodeCharacter] = [:]
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        let position = Int(sqlite3_column_int64(statement, 0))
        items[position] = try readItem(statement, columnOffset: 1)
      }
      return positions.compactMap { items[$0] }
    }
  }

  private func supportedPositionIndex() throws -> [Int] {
    if let supportedPositions { return supportedPositions }
    let positions = try statement("SELECT position, value FROM characters ORDER BY position") { statement in
      var positions: [Int] = []
      var batchPositions: [Int] = []
      var batchValues: [String] = []
      func flushBatch() {
        let supported = CharacterSupport.supportedValues(batchValues)
        positions.append(contentsOf: zip(batchPositions, supported).compactMap { $1 ? $0 : nil })
        batchPositions.removeAll(keepingCapacity: true)
        batchValues.removeAll(keepingCapacity: true)
      }
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        batchPositions.append(Int(sqlite3_column_int64(statement, 0)))
        batchValues.append(text(statement, 1))
        if batchValues.count == Self.supportBatchSize { flushBatch() }
      }
      if !batchValues.isEmpty { flushBatch() }
      return positions
    }
    self.supportedPositions = positions
    return positions
  }

  private func supportedPage(offset: Int, limit: Int) throws -> [UnicodeCharacter] {
    let positions = try supportedPositionIndex()
    guard offset < positions.count else { return [] }
    let first = positions[offset]
    return try statement(
      "SELECT \(Self.columns) FROM characters WHERE position >= ? ORDER BY position",
      values: [String(first)]
    ) { statement in
      var items: [UnicodeCharacter] = []
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        let item = try readItem(statement)
        if CharacterSupport.supportedValues([item.value]).first == true {
          items.append(item)
          if items.count == limit { break }
        }
      }
      return items
    }
  }

  private func filteredCount(query: String?) throws -> Int {
    let filter = Self.filter(query, language: searchLanguage)
    let order = query == nil ? "position" : "popularity DESC, position"
    return try statement(
      "SELECT value FROM characters\(filter.sql) ORDER BY \(order)", values: filter.values
    ) { statement in
      var count = 0
      var values: [String] = []
      func flushBatch() {
        count += CharacterSupport.supportedValues(values).filter { $0 }.count
        values.removeAll(keepingCapacity: true)
      }
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        values.append(text(statement, 0))
        if values.count == Self.supportBatchSize { flushBatch() }
      }
      if !values.isEmpty { flushBatch() }
      return count
    }
  }

  private func filteredPage(query: String?, offset: Int, limit: Int) throws -> [UnicodeCharacter] {
    let filter = Self.filter(query, language: searchLanguage)
    let order = query == nil ? "position" : "popularity DESC, position"
    return try statement(
      "SELECT \(Self.columns) FROM characters\(filter.sql) ORDER BY \(order)", values: filter.values
    ) { statement in
      var skipped = 0
      var result: [UnicodeCharacter] = []
      while try step(statement) == SQLITE_ROW {
        try Task.checkCancellation()
        let item = try readItem(statement)
        guard CharacterSupport.supportedValues([item.value]).first == true else { continue }
        if skipped < offset {
          skipped += 1
        } else {
          result.append(item)
          if result.count == limit { break }
        }
      }
      return result
    }
  }

  private func text(_ statement: OpaquePointer, _ column: Int32) -> String {
    sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
  }

  private func optionalText(_ statement: OpaquePointer, _ column: Int32) -> String? {
    sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : text(statement, column)
  }

  private func databaseError(_ database: OpaquePointer?) -> Error {
    NSError(domain: "UnicodeDatabase", code: Int(sqlite3_errcode(database)), userInfo: [
      NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))
    ])
  }

  private static func letterBase(_ query: String?) -> String? {
    guard let query else { return nil }
    let character = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = character.folding(
      options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")
    )
    guard character.count == 1, base.unicodeScalars.count == 1,
          let scalar = base.unicodeScalars.first, CharacterSet.letters.contains(scalar) else { return nil }
    return base.lowercased()
  }

  private static func prefersMatchedLetter(_ query: String?) -> Bool {
    guard let query else { return false }
    return letterBase(query) != nil || languageFilter(query) != nil
      || accentFilter(query) != nil || scriptFilter(query) != nil
  }

  private static func filter(_ query: String?, language: String) -> (sql: String, values: [String]) {
    guard let query else { return ("", []) }
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix(":"), trimmed.hasSuffix(":"), trimmed.count > 2 {
      let shortcode = trimmed.dropFirst().dropLast()
      if shortcode.allSatisfy({ $0.isLetter || $0.isNumber || "_+-".contains($0) }) {
        return filter(String(shortcode), language: language)
      }
    }
    if let scoped = languageFilter(query) { return scoped }
    if let accented = accentFilter(query) { return accented }
    if let scoped = scriptFilter(query) {
      // Some official emoji names have the same syntax as script scopes.
      // Keep e.g. "flag: Poland" and "flaga: Polska" searchable literally.
      guard trimmed.contains(": ") else { return scoped }
      var sql = scoped.sql + " OR base_name = ?"
      var values = scoped.values + [trimmed.lowercased()]
      if language == "pl" {
        sql += " OR position IN (SELECT position FROM localized_emoji WHERE name = ?)"
        values.append(polishInput(trimmed))
      }
      return (sql, values)
    }
    if let base = letterBase(query) {
      let character = query.trimmingCharacters(in: .whitespacesAndNewlines)
      // Unicode letter names include the base letter as a complete token:
      // "LATIN CAPITAL LETTER U WITH DIAERESIS", for example. Do not use
      // prefix matching here: U must not also find UMBRELLA or UPSILON.
      return (
        " WHERE (instr(' ' || lower(name) || ' ', ?) > 0 OR value = ? OR value = ?)",
        [" letter \(base) ", character.lowercased(), character.uppercased()]
      )
    }
    let standard = language == "pl" ? polishFilter(query) ?? canonicalFilter(query) : canonicalFilter(query)
    guard let aliases = characterAliasFilter(trimmed, language: language) else { return standard }
    return (standard.sql + " OR " + aliases.sql, standard.values + aliases.values)
  }

  /// Consecutive characters often share their script, block and category.
  /// Test each vocabulary once, then expand only matching ranges by primary key.
  private static func characterAliasFilter(_ query: String, language: String) -> (sql: String, values: [String])? {
    let input = language == "pl" ? polishInput(query) : query.lowercased()
    let terms = input.split { $0.isWhitespace || $0 == "_" }.map(String.init)
    guard input.count >= 2, !terms.isEmpty else { return nil }
    let columns = language == "pl" ? "a.english || ' ' || a.polish" : "a.english"
    let conditions = terms.map { term in
      // "a z ogonkiem" must not accept every word that starts with A.
      term.count == 1
        ? "instr(' ' || \(columns) || ' ', ' ' || ? || ' ') > 0"
        : "instr(' ' || \(columns), ' ' || ?) > 0"
    }
    let sql = """
      position IN (
        SELECT ch.position FROM character_aliases a CROSS JOIN characters ch
        WHERE \(conditions.joined(separator: " AND "))
          AND ch.position BETWEEN a.first_position AND a.last_position
      )
      """
    return (sql, terms)
  }

  private static func canonicalFilter(_ query: String) -> (sql: String, values: [String]) {
    let aliases = ["umlaut": "diaeresis", "dashes": "dash", "quotes": "quotation", "quote": "quotation"]
    let terms = query.precomposedStringWithCanonicalMapping.lowercased().split(whereSeparator: \.isWhitespace).map {
      aliases[String($0)] ?? String($0)
    }
    guard !terms.isEmpty else { return ("", []) }
    // Match at a word boundary while retaining prefix search ("smil" finds
    // "smiling"). Using instr instead of LIKE keeps %, _ and quotes literal.
    return (
      " WHERE " + terms.map { _ in "(instr(' ' || searchable, ' ' || ?) > 0 OR value = ?)" }.joined(separator: " AND "),
      terms.flatMap { [$0, $0] }
    )
  }

  /// Language prefixes browse the language's writing system. For common Latin
  /// languages the scope is the basic Latin alphabet plus its diacritic forms;
  /// other languages reuse the existing Unicode script browser.
  private static func languageFilter(_ query: String) -> (sql: String, values: [String])? {
    guard let colon = query.firstIndex(of: ":") else { return nil }
    let prefix = query[..<colon].lowercased()
      .replacingOccurrences(of: "_", with: " ")
      .replacingOccurrences(of: "-", with: " ")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let englishLetters = "abcdefghijklmnopqrstuvwxyzàáâäæçèéêëïñöøùúüÿ"
    let polishLetters = "aąbcćdeęfghijklłmnńoóprsśtuwyzźż"
    let frenchLetters = "abcdefghijklmnopqrstuvwxyzàâæçéèêëîïôœùûüÿ"
    let germanLetters = "abcdefghijklmnopqrstuvwxyzäöüßẞ"
    let spanishLetters = "abcdefghijklmnopqrstuvwxyzáéíñóúü"
    let italianLetters = "abcdefghijklmnopqrstuvwxyzàèéìòù"
    let portugueseLetters = "abcdefghijklmnopqrstuvwxyzàáâãçéêíóôõúü"
    let dutchLetters = "abcdefghijklmnopqrstuvwxyzáéëï"
    let swedishLetters = "abcdefghijklmnopqrstuvwxyzåäöé"
    let danishLetters = "abcdefghijklmnopqrstuvwxyzæøåé"
    let finnishLetters = "abcdefghijklmnopqrstuvwxyzåäö"
    let icelandicLetters = "abcdefghijklmnopqrstuvwxyzáæðéíóöúýþ"
    let czechLetters = "abcdefghijklmnopqrstuvwxyzáčďéěíňóřšťúůýž"
    let slovakLetters = "abcdefghijklmnopqrstuvwxyzáäčďéíĺľňóôŕšťúýž"
    let slovenianLetters = "abcdefghijklmnopqrstuvwxyzčšž"
    let croatianLetters = "abcdefghijklmnopqrstuvwxyzčćđšž"
    let hungarianLetters = "abcdefghijklmnopqrstuvwxyzáéíóöőúüű"
    let romanianLetters = "abcdefghijklmnopqrstuvwxyzăâîșț"
    let turkishLetters = "abcçdefgğhıijklmnoöprsştuüvyzİ"
    let vietnameseLetters = "abcdefghijklmnopqrstuvwxyzàáảãạăằắẳẵặâầấẩẫậèéẻẽẹêềếểễệìíỉĩịòóỏõọôồốổỗộơờớởỡợùúủũụưừứửữựỳýỷỹỵđ"
    let welshLetters = "abcdefghijklmnopqrstuvwxyzŵŷ"
    let latinLanguages: [String: String] = [
      "en": englishLetters, "english": englishLetters,
      "pl": polishLetters, "polish": polishLetters,
      "fr": frenchLetters, "french": frenchLetters,
      "de": germanLetters, "german": germanLetters,
      "es": spanishLetters, "spanish": spanishLetters,
      "it": italianLetters, "italian": italianLetters,
      "pt": portugueseLetters, "portuguese": portugueseLetters,
      "nl": dutchLetters, "dutch": dutchLetters,
      "sv": swedishLetters, "swedish": swedishLetters,
      "da": danishLetters, "danish": danishLetters,
      "no": danishLetters, "norwegian": danishLetters,
      "fi": finnishLetters, "finnish": finnishLetters,
      "is": icelandicLetters, "icelandic": icelandicLetters,
      "cs": czechLetters, "czech": czechLetters,
      "sk": slovakLetters, "slovak": slovakLetters,
      "sl": slovenianLetters, "slovenian": slovenianLetters,
      "hr": croatianLetters, "croatian": croatianLetters,
      "hu": hungarianLetters, "hungarian": hungarianLetters,
      "ro": romanianLetters, "romanian": romanianLetters,
      "tr": turkishLetters, "turkish": turkishLetters,
      "vi": vietnameseLetters, "vietnamese": vietnameseLetters,
      "ga": englishLetters, "irish": englishLetters,
      "cy": welshLetters, "welsh": welshLetters,
      "et": finnishLetters, "estonian": finnishLetters,
      "lv": "abcdefghijklmnopqrstuvzāčēģīķļņšūž", "latvian": "abcdefghijklmnopqrstuvzāčēģīķļņšūž",
      "lt": "abcdefghijklmnopqrstuvwxyząčęėįšųūž", "lithuanian": "abcdefghijklmnopqrstuvwxyząčęėįšųūž"
    ]
    let scripts: [String: String] = [
      "el": "greek", "greek": "greek",
      "ru": "cyrillic", "russian": "cyrillic", "uk": "cyrillic", "ukrainian": "cyrillic",
      "bg": "cyrillic", "bulgarian": "cyrillic", "sr": "cyrillic", "serbian": "cyrillic",
      "mk": "cyrillic", "macedonian": "cyrillic",
      "ar": "arabic", "arabic": "arabic", "fa": "arabic", "persian": "arabic",
      "he": "hebrew", "hebrew": "hebrew", "hi": "devanagari", "hindi": "devanagari",
      "ko": "hangul", "korean": "hangul", "ja": "japanese", "japanese": "japanese",
      "zh": "han", "chinese": "han"
    ]
    let suffix = String(query[query.index(after: colon)...]).lowercased()
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard latinLanguages[prefix] != nil || scripts[prefix] != nil else { return nil }
    let accentParts = suffix.split(separator: ":", omittingEmptySubsequences: false)
    let startsWithAccent = suffix == "accent" || suffix == "diacritic"
      || suffix.hasPrefix("accent:") || suffix.hasPrefix("diacritic:")
    let accentOnly = startsWithAccent
    let remaining = accentOnly
      ? (accentParts.count > 1 ? accentParts.dropFirst().joined(separator: ":") : "")
      : suffix
    if let alphabet = latinLanguages[prefix] {
      let allowedCharacters = Set(alphabet.map(String.init) + alphabet.map { String($0).uppercased() })
      let placeholders = Array(repeating: "?", count: allowedCharacters.count).joined(separator: ",")
      var clauses = ["value IN (\(placeholders))"]
      var values = Array(allowedCharacters)
      if accentOnly { clauses.append("position IN (SELECT position FROM diacritic_characters)") }
      if !remaining.isEmpty {
        if let base = letterBase(remaining) {
          clauses.append("(instr(' ' || lower(name), ' letter \(base)') > 0 OR value = ? OR value = ?)")
          values += [base, base.uppercased()]
        } else {
          let filter = Self.filter(remaining, language: "en")
          if !filter.sql.isEmpty {
            clauses.append("(\(filter.sql.dropFirst(7)))")
            values += filter.values
          }
        }
      }
      return (" WHERE " + clauses.joined(separator: " AND "), values)
    }
    let script = scripts[prefix]!
    if accentOnly {
      let scriptFilter = Self.scriptFilter("\(script):\(remaining)") ?? Self.scriptFilter("\(script):")!
      let clauses = ["(\(scriptFilter.sql.dropFirst(7)))", "position IN (SELECT position FROM diacritic_characters)"]
      return (" WHERE " + clauses.joined(separator: " AND "), scriptFilter.values)
    }
    return Self.scriptFilter("\(script):\(suffix)")
  }

  /// Search every precomposed diacritic form and combining mark, optionally
  /// narrowing by base letter (`accent:a`) or by its Unicode name (`accent:acute`).
  private static func accentFilter(_ query: String) -> (sql: String, values: [String])? {
    let lowered = query.lowercased()
    guard lowered.hasPrefix("accent:") || lowered.hasPrefix("diacritic:") else { return nil }
    let colon = query.firstIndex(of: ":")!
    let value = String(query[query.index(after: colon)...])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    var clauses = ["position IN (SELECT position FROM diacritic_characters)"]
    var values: [String] = []
    if !value.isEmpty {
      if let base = letterBase(value) {
        clauses.append("instr(' ' || lower(name), ' letter \(base)') > 0")
      } else {
        let filter = Self.filter(value, language: "en")
        if !filter.sql.isEmpty {
          clauses.append("(\(filter.sql.dropFirst(7)))")
          values = filter.values
        }
      }
    }
    return (" WHERE " + clauses.joined(separator: " AND "), values)
  }

  private static func polishInput(_ query: String) -> String {
    query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl"))
      .replacingOccurrences(of: "ł", with: "l")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// Polish vocabulary stays outside the shared index. Canonical Unicode names
  /// and English aliases remain available in every interface language.
  private static func polishFilter(_ query: String) -> (sql: String, values: [String])? {
    let input = polishInput(query)
    guard input.count >= 2 else { return nil }
    let translations: [(aliases: [String], canonical: String)] = [
      (["nie lubie", "nie podoba mi sie", "nie popieram"], "thumbs down"),
      (["pauza", "myslnik"], "em dash"),
      (["polpauza"], "en dash"),
      (["pauza dialogowa"], "horizontal bar"),
      (["lacznik", "dywiz"], "hyphen"),
      (["lacznik nierozdzielajacy"], "non-breaking hyphen"),
      (["znak minus"], "minus sign"),
      (["wielokropek", "trzy kropki"], "horizontal ellipsis"),
      (["cudzyslow"], "quotation"),
      (["cudzyslow polski"], "double low-9 quotation mark"),
      (["apostrof"], "right single quotation mark"),
      (["twarda spacja", "spacja nierozdzielajaca"], "no-break space"),
      (["waska spacja"], "narrow no-break space"),
      (["spacja zerowej szerokosci"], "zero width space"),
      (["punkt listy", "wypunktowanie"], "bullet"),
      (["kropka srodkowa"], "middle dot"),
      (["mnozenie"], "multiplication sign"),
      (["dzielenie"], "division sign"),
      (["w przyblizeniu"], "almost equal to"),
      (["nierowne"], "not equal to"),
      (["interpunkcja"], "punctuation")
    ]
    let matches = translations.filter { $0.aliases.contains { $0.hasPrefix(input) } }
    let localizedTerms = input.split(whereSeparator: \.isWhitespace).map(String.init)
    let localized = "position IN (SELECT position FROM localized_symbols WHERE " + localizedTerms.map { _ in
      "instr(' ' || searchable || ' ', ' ' || ? || ' ') > 0"
    }.joined(separator: " AND ") + ")"
    let emojiTerms = input.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    var clauses = [localized]
    var values = localizedTerms
    if !emojiTerms.isEmpty, !input.hasPrefix("-"), !input.hasPrefix("+") {
      let emoji = "position IN (SELECT position FROM localized_emoji WHERE " + emojiTerms.map { _ in
        "instr(' ' || searchable, ' ' || ?) > 0"
      }.joined(separator: " AND ") + ")"
      clauses.append(emoji)
      values += emojiTerms
    }
    let filters = matches.map { canonicalFilter($0.canonical) }
    clauses += filters.map { "(\($0.sql.dropFirst(7)))" }
    values += filters.flatMap(\.values)
    let canonical = canonicalFilter(query)
    clauses.append("(\(canonical.sql.dropFirst(7)))")
    values += canonical.values
    return (
      " WHERE " + clauses.joined(separator: " OR "),
      values
    )
  }

  /// Script names follow Unicode character names, so new scripts do not need
  /// a hard-coded alphabet table. Romanizations are generated offline with ICU.
  private static func scriptFilter(_ query: String) -> (sql: String, values: [String])? {
    guard let colon = query.firstIndex(of: ":") else { return nil }
    let prefix = query[..<colon].lowercased()
      .replacingOccurrences(of: "_", with: " ")
      .replacingOccurrences(of: "-", with: " ")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !prefix.isEmpty,
          prefix.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || $0 == " " }) else {
      return nil
    }
    let aliases = [
      "rune": "runic", "runes": "runic", "roman": "latin",
      "russian": "cyrillic", "ukrainian": "cyrillic", "hindi": "devanagari",
      "korean": "hangul", "kana": "japanese", "romaji": "japanese",
      "hanzi": "han", "chinese": "han", "pinyin": "han", "kanji": "han"
    ]
    let script = aliases[prefix] ?? prefix
    var clauses: [String]
    var values: [String]
    switch script {
    case "han":
      clauses = ["(instr(lower(name), 'cjk ideograph-') = 1"
        + " OR instr(lower(name), 'cjk unified ideograph-') = 1"
        + " OR instr(lower(name), 'cjk compatibility ideograph-') = 1)"]
      values = []
    case "japanese":
      clauses = ["(instr(lower(name), 'hiragana ') = 1 OR instr(lower(name), 'katakana ') = 1)"]
      values = []
    default:
      clauses = ["instr(lower(name), ?) = 1"]
      values = [script + " "]
    }
    let input = String(query[query.index(after: colon)...])
      .precomposedStringWithCanonicalMapping.lowercased()
      .trimmingCharacters(in: .whitespacesAndNewlines)
    // An empty suffix browses the script. Literal input and SQL metacharacters
    // stay bound parameters, never SQL or LIKE patterns.
    // Exclude the script label from name matching: "hangul:han" must not
    // match every character just because HANGUL itself starts with HAN.
    let name = script == "han" || script == "japanese"
      ? "lower(name)" : "substr(lower(name), \(script.unicodeScalars.count + 2))"
    for term in input.split(whereSeparator: \.isWhitespace).map(String.init) {
      let nameMatch = term.count == 1
        ? "instr(' ' || \(name) || ' ', ' ' || ? || ' ') > 0"
        : "instr(' ' || \(name), ' ' || ?) > 0"
      clauses.append("(\(nameMatch) OR instr(' ' || searchable || ' ', ?) > 0 OR value = ?)")
      values += [term, " romanization:\(term) ", term]
    }
    return (" WHERE " + clauses.joined(separator: " AND "), values)
  }

  private static func presentationValue(_ value: String) -> String {
    guard value.unicodeScalars.count > 1 else { return value }
    return value.replacingOccurrences(of: "\u{FE0E}", with: "")
      .replacingOccurrences(of: "\u{FE0F}", with: "")
  }

  private static func directionalQuery(_ query: String?) -> String? {
    guard let query else { return nil }
    let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return normalized == "left" || normalized == "right" ? normalized : nil
  }

  private static func countryCodeShortcut(_ query: String?) -> String? {
    guard let query else { return nil }
    let code = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard code.utf8.count == 2, code.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
    return code
  }

  /// Group variants by base name. Merge duplicate Unicode rows by presentation
  /// value so the picker only displays one representative per group.
  private func groupedQuery(_ query: String?, select: String) -> (sql: String, values: [String]) {
    let filter = Self.filter(query, language: searchLanguage)
    var values = filter.values
    let directionalQuery = Self.directionalQuery(query)
    let letterQuery = Self.prefersMatchedLetter(query)
    let order = query == nil ? "g.group_position" : "g.group_popularity DESC, g.group_position"
    // Keep the matching plain letter visible instead of replacing it with
    // the last mathematical style in its variant group.
    let representative = letterQuery ? "m.group_position" : """
      CASE WHEN m.group_key LIKE 'b:mathematical:%' AND m.group_position = m.last_match
           THEN m.group_position ELSE COALESCE(s.representative_position, m.group_position) END
      """
    let priority = directionalQuery.map { direction in
      """
      CASE
        WHEN instr(lower(c.name), 'pointing') > 0
         AND (instr(lower(c.name), 'hand') > 0 OR instr(lower(c.name), 'index') > 0)
         AND instr(lower(c.name), '\(direction)') > 0 THEN 3
        WHEN instr(lower(c.name), 'arrow') > 0
         AND instr(lower(c.name), '\(direction)') > 0 THEN 2
        WHEN instr(lower(c.name), '\(direction)') > 0
         AND (instr(lower(c.name), 'hand') > 0 OR instr(lower(c.name), 'fist') > 0) THEN 1
        ELSE 0
      END
      """
    } ?? "0"
    let ordering: String
    if let countryCodeShortcut = Self.countryCodeShortcut(query) {
      ordering = "CASE WHEN instr(' ' || c.searchable, ' countrycode_\(countryCodeShortcut)') > 0 THEN 1 ELSE 0 END DESC, \(order)"
    } else if directionalQuery != nil {
      ordering = "g.group_directional_priority DESC, \(order)"
    } else if let query, !letterQuery {
      // An exact name wins over more popular prefix matches, e.g. gęś vs gest.
      let label = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      var exact = "c.base_name = ? OR g.group_position IN (SELECT position FROM character_labels WHERE language = 'en' AND label = ?)"
      values += [label, label]
      if searchLanguage == "pl" {
        exact += " OR c.position IN (SELECT position FROM localized_emoji WHERE name = ?)"
        exact += " OR g.group_position IN (SELECT position FROM character_labels WHERE language = 'pl' AND label = ?)"
        let localized = Self.polishInput(query)
        values += [localized, localized]
      }
      ordering = "CASE WHEN \(exact) THEN 1 ELSE 0 END DESC, \(order)"
    } else {
      ordering = order
    }

    let sql = """
      WITH variant_keys AS (
        SELECT value,
               presentation_value,
               CASE WHEN has_variants = 1
                    THEN 'b:' || base_name
                    ELSE 'v:' || presentation_value END AS group_key,
               position, popularity
        FROM characters
        WHERE base_name IS NOT NULL
      ), variant_stats AS (
        SELECT e.group_key,
               CASE WHEN substr(e.group_key, 1, 2) = 'b:'
                    THEN MAX(e.position) ELSE MIN(e.position) END AS representative_position,
               MAX(e.popularity) AS group_popularity
        FROM variant_keys e
        GROUP BY e.group_key
      ), filtered AS (
        SELECT c.position, c.value, c.presentation_value, c.popularity,
               \(priority) AS directional_priority
        FROM characters c\(filter.sql)
      ), matched_groups AS (
        SELECT COALESCE(e.group_key, 'v:' || f.presentation_value) AS group_key,
               MIN(f.position) AS group_position,
               MAX(f.position) AS last_match,
               MAX(f.popularity) AS matched_popularity,
               MAX(f.directional_priority) AS matched_directional_priority
        FROM filtered f
        LEFT JOIN variant_keys e ON e.presentation_value = f.presentation_value
        GROUP BY COALESCE(e.group_key, 'v:' || f.presentation_value)
      ), grouped AS (
        SELECT m.group_key, m.group_position,
               \(representative) AS representative_position,
               MAX(m.matched_popularity, COALESCE(s.group_popularity, 0)) AS group_popularity,
               MAX(m.matched_directional_priority) AS group_directional_priority
        FROM matched_groups m
        LEFT JOIN variant_stats s ON s.group_key = m.group_key
        GROUP BY m.group_key, m.group_position
      )
      SELECT \(select)
      FROM characters c
      JOIN grouped g ON c.position = g.representative_position
      ORDER BY \(ordering)
      """
    return (sql, values)
  }

}

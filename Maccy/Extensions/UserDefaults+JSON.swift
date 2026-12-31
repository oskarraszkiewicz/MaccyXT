import Foundation

extension UserDefaults {
  func decodeJSON<Value: Decodable>(_ type: Value.Type, forKey key: String) -> Value? {
    guard let data = data(forKey: key) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  func setJSON<Value: Encodable>(_ value: Value, forKey key: String) {
    guard let data = try? JSONEncoder().encode(value) else { return }
    set(data, forKey: key)
  }
}

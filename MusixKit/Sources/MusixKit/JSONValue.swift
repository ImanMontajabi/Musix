import Foundation

/// JSON whose shape is not ours to decide: the library of 0.19.x, and rules this version passes on untouched.
public enum JSONValue: Sendable, Hashable, Codable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
    } else if let bool = try? value.decode(Bool.self) {
      self = .bool(bool)
    } else if let number = try? value.decode(Double.self) {
      self = .number(number)
    } else if let string = try? value.decode(String.self) {
      self = .string(string)
    } else if let array = try? value.decode([JSONValue].self) {
      self = .array(array)
    } else {
      self = .object(try value.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .null: try value.encodeNil()
    case .bool(let bool): try value.encode(bool)
    case .number(let number): try value.encode(number)
    case .string(let string): try value.encode(string)
    case .array(let array): try value.encode(array)
    case .object(let object): try value.encode(object)
    }
  }

  subscript(key: String) -> JSONValue? { if case .object(let object) = self { object[key] } else { nil } }
  var array: [JSONValue] { if case .array(let array) = self { array } else { [] } }
  var object: [String: JSONValue] { if case .object(let object) = self { object } else { [:] } }
  /// Nil for an empty string too: 0.19.x writes those for what it does not know.
  var string: String? { if case .string(let string) = self, !string.isEmpty { string } else { nil } }
  var double: Double? { if case .number(let number) = self, number.isFinite { number } else { nil } }
  /// Nil for zero too, for the same reason.
  var count: Int? { double.flatMap { Int(exactly: $0.rounded()) }.flatMap { $0 > 0 ? $0 : nil } }
  var bool: Bool? { if case .bool(let bool) = self { bool } else { nil } }
}

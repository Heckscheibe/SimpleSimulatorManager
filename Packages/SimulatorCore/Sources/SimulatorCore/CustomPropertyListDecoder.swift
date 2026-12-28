//
//  CustomPropertyListDecoder.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 20.10.23.
//

import Foundation
import os

protocol DecodableURLContainer: Decodable {
    var url: URL? { get set }
}

class CustomPropertyListDecoder: PropertyListDecoder, Sendable, @unchecked Sendable {
    func decode<T: DecodableURLContainer>(_ type: T.Type, at url: URL) throws -> T {
        let data = try Data(contentsOf: url)
        var object = try decode(T.self, from: data)
        object.url = url.deletingLastPathComponent()
        return object
    }
}

extension KeyedDecodingContainer {
    /// An optional date that is only shown, such as a device's last boot. A value that is not a
    /// date reads as unknown: failing the whole decode would drop the device from the list, and
    /// cleanup offers a device with unreadable metadata for deletion.
    func decodeDateIfUsable(forKey key: Key) -> Date? {
        do {
            return try decodeIfPresent(Date.self, forKey: key)
        } catch {
            os_log("Ignoring unusable date for %{public}@: %{public}@", key.stringValue, error.localizedDescription)
            return nil
        }
    }
}

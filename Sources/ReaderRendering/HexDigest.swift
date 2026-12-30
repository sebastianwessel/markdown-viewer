extension Sequence where Element == UInt8 {
    /// Lowercase hexadecimal, as Git and SHA-256 identifiers are written.
    /// Stored keys depend on this exact form.
    public var hex: String {
        let digits = Array("0123456789abcdef".utf8)
        var text = [UInt8]()
        text.reserveCapacity(underestimatedCount * 2)
        for byte in self {
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 15)])
        }
        return String(decoding: text, as: UTF8.self)
    }
}

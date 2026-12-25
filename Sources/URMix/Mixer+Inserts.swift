import Foundation

/// The two effect slots of each input.
extension Mixer {
    func insert(input: Int, slot: Int) -> Insert {
        Insert(rawValue: value(Param(id: ID.insertType + slot, index: input))) ?? .none
    }

    /// The effect actually switched in on an input, if any.
    func insert(input: Int) -> Insert? {
        (0..<2).first { value(Param(id: ID.insertOn + $0, index: input)) == 1 && insert(input: input, slot: $0) != .none }
            .map { insert(input: input, slot: $0) }
    }

    /// The instance an effect would take in a slot, or nil when the device could not honour it.
    /// Follows the vendor library's rules: an input cannot hold two effects of one kind, the unit has
    /// two guitar amps and one Pitch Fix, and each effect kind has a fixed range of instance numbers.
    private func instance(for insert: Insert, input: Int, slot: Int) -> Int? {
        if insert != .none, insert.kind == self.insert(input: input, slot: 1 - slot).kind { return nil }
        let owned = value(Param(id: ID.insertPatch + slot, index: input))
        let taken = Set((0..<Self.inputs).flatMap { other in (0..<2).map { value(Param(id: ID.insertPatch + $0, index: other)) } })
            .subtracting([owned])
        let rate = value(Param(id: ID.sampleRateCode))
        switch insert.kind {
        case .none: return 0
        case .strip: return input + 1
        case .amp: return rate < 4 ? [17, 18].first { !taken.contains($0) } : nil
        case .pitch: return rate < 2 && !taken.contains(19) ? 19 : nil
        }
    }

    func canInsert(_ insert: Insert, input: Int, slot: Int) -> Bool {
        insert == self.insert(input: input, slot: slot) || instance(for: insert, input: input, slot: slot) != nil
    }

    /// Returns false, changing nothing, when the device could not honour the request.
    @discardableResult
    func setInsert(_ insert: Insert, input: Int, slot: Int) -> Bool {
        let old = self.insert(input: input, slot: slot)
        guard insert != old else { return true }
        guard let instance = instance(for: insert, input: input, slot: slot) else { return false }
        if insert.kind == .amp { set(Param(id: ID.ampType, index: instance - 17), insert.rawValue - Insert.clean.rawValue) }
        set(Param(id: ID.insertType + slot, index: input), insert.rawValue)
        set(Param(id: ID.insertOn + slot, index: input), insert == .none ? 0 : 1)
        set(Param(id: ID.insertPatch + slot, index: input), instance)
        // Pitch Fix has a switch of its own, which goes with the slot holding it.
        if old.kind == .pitch || insert.kind == .pitch { set(Param(id: ID.pitchFixOn), insert.kind == .pitch ? 1 : 0) }
        return true
    }

    func setInsertOn(_ isOn: Bool, input: Int, slot: Int) {
        let insert = insert(input: input, slot: slot)
        guard !isOn || insert != .none else { return }
        set(Param(id: ID.insertOn + slot, index: input), isOn ? 1 : 0)
        if insert.kind == .pitch { set(Param(id: ID.pitchFixOn), isOn ? 1 : 0) }
    }
}

import SwiftUI

/// The two insert slots of an input, plus the channel strip's two main knobs when one is loaded.
struct InsertEditor: View {
    let input: Int
    @Environment(Mixer.self) private var mixer

    private func slider(_ title: String, _ param: Param) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 44, alignment: .leading)
            Slider(value: Binding(get: { Double(mixer.value(param)) }, set: { mixer.set(param, Int($0.rounded())) }),
                   in: Double(Wire.range(param.id).lowerBound)...Double(Wire.range(param.id).upperBound))
                .tint(Theme.gold).frame(width: 150)
        }
    }

    var body: some View {
        ForEach(0..<2, id: \.self) { slot in
            HStack(spacing: 10) {
                Picker(slot == 0 ? "Insert A" : "Insert B", selection: Binding(
                    get: { mixer.insert(input: input, slot: slot) }, set: { mixer.setInsert($0, input: input, slot: slot) })) {
                    ForEach(Insert.allCases, id: \.self) { insert in
                        // Greyed out when the unit has none left, or the slot beside it already holds one.
                        Text(insert.title).tag(insert).selectionDisabled(!mixer.canInsert(insert, input: input, slot: slot))
                    }
                }
                .frame(width: 210)
                Toggle("On", isOn: Binding(get: { mixer.value(Param(id: ID.insertOn + slot, index: input)) == 1 },
                                           set: { mixer.setInsertOn($0, input: input, slot: slot) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .disabled(mixer.insert(input: input, slot: slot) == .none)
            }
        }
        if (0..<2).contains(where: { mixer.insert(input: input, slot: $0) == .channelStrip }) {
            slider("Drive", Param(id: ID.stripDrive, index: input))
            slider("Morph", Param(id: ID.stripMorph, index: input))
        }
    }
}

/// Sends and processing for one source, opened from its lane.
struct LaneDetail: View {
    let model: LaneModel
    @Environment(Mixer.self) private var mixer

    private func flag(_ param: Param) -> Binding<Bool> {
        Binding(get: { mixer.value(param) == 1 }, set: { mixer.set(param, $0 ? 1 : 0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(mixer.name(model.key, default: model.name)).font(.system(size: 12, weight: .semibold)).kerning(0.8)
            if let input = model.input {
                InsertEditor(input: input)
                Divider()
            }
            if let reverb = model.reverb {
                HStack(spacing: 10) {
                    Toggle("Reverb", isOn: flag(reverb.isOn)).toggleStyle(.switch).controlSize(.mini)
                    Slider(value: Binding(get: { Double(mixer.value(reverb.level)) }, set: { mixer.set(reverb.level, Int($0.rounded())) }),
                           in: 0...127)
                        .tint(Theme.gold).frame(width: 130).disabled(mixer.value(reverb.isOn) == 0)
                    Text(readout(mixer.value(reverb.level))).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                }
            }
            if let input = model.input {
                Toggle("Invert Phase", isOn: flag(Param(id: ID.channelPhase, index: input)))
                Toggle("High-Pass Filter", isOn: flag(Param(id: ID.channelHighPass, index: input)))
            }
            if case .stream(let stream) = model.source {
                Toggle("Duck Under Other Sources", isOn: flag(Param(id: ID.duckerOn, index: stream)))
                Group {
                    Toggle("Input 1", isOn: flag(Param(id: ID.duckerSource, index: stream)))
                    Toggle("Input 2", isOn: flag(Param(id: ID.duckerSource + 1, index: stream)))
                    Toggle("Voice", isOn: flag(Param(id: ID.duckerSource + 2, index: stream)))
                }
                .padding(.leading, 18).disabled(mixer.value(Param(id: ID.duckerOn, index: stream)) == 0)
            }
        }
        .toggleStyle(.checkbox).font(.system(size: 11.5))
        .padding(16).frame(minWidth: 260, alignment: .leading)
        .preferredColorScheme(.dark)
    }
}

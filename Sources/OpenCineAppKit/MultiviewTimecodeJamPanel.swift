#if os(iOS)
    import MonitorUI
    import OpenCineMulticam
    import SwiftUI

    /// The Timecode Jam panel the stage's TC tool opens (#454): the run mode, the start (a preset
    /// or a manual `HH:MM:SS:FF`), each camera with its readiness or last outcome, and the jam.
    /// Kotlin twin: `MultiviewTimecodeJamPanel`.
    public struct MultiviewTimecodeJamPanel: View {
        @Bindable var jam: MultiviewTimecodeJam
        let close: () -> Void
        @FocusState private var entryFocused: Bool

        public init(jam: MultiviewTimecodeJam, close: @escaping () -> Void) {
            self.jam = jam
            self.close = close
        }

        public var body: some View {
            NavigationStack {
                Form {
                    Section {
                        Picker(
                            localized("Mode"),
                            selection: Binding(get: { jam.mode }, set: { jam.select(mode: $0) })
                        ) {
                            ForEach(TimecodeJamMode.allCases, id: \.self) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("multiview.timecode.mode")
                    } header: {
                        Text("Mode", bundle: .module)
                    } footer: {
                        Text("Rec Run counts only while recording. Free Run counts all the time.", bundle: .module)
                    }
                    Section(localized("Start")) {
                        ForEach(MultiviewTimecodeJam.presets, id: \.self) { preset in
                            Button {
                                entryFocused = false
                                jam.select(start: preset)
                            } label: {
                                HStack {
                                    Text(preset.label).monospacedDigit()
                                    Spacer()
                                    if jam.start == preset {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(MonitorTheme.accent)
                                    }
                                }
                            }
                            .foregroundStyle(MonitorTheme.text)
                            .accessibilityAddTraits(jam.start == preset ? .isSelected : [])
                            .accessibilityIdentifier("multiview.timecode.preset.\(preset.label)")
                        }
                        HStack {
                            TextField("HH:MM:SS:FF", text: $jam.manualEntry)
                                .monospacedDigit()
                                .keyboardType(.numbersAndPunctuation)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($entryFocused)
                                .onSubmit { jam.applyManualEntry() }
                                .accessibilityIdentifier("multiview.timecode.manual")
                            Button(localized("Set")) {
                                entryFocused = false
                                jam.applyManualEntry()
                            }
                            .disabled(!jam.manualEntryValid)
                        }
                    }
                    Section {
                        ForEach(jam.cameras, id: \.slot) { camera in
                            HStack {
                                Text(camera.name)
                                Spacer()
                                Text(jam.status(camera))
                                    .foregroundStyle(MonitorTheme.secondary)
                                    .multilineTextAlignment(.trailing)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        Text("Cameras", bundle: .module)
                    } footer: {
                        Text(
                            "Each camera counts from the start written to it, a few frames "
                                + "apart at most. Cameras that are recording or have Rec TC off "
                                + "are skipped.")
                    }
                    Section {
                        Button {
                            entryFocused = false
                            Task { await jam.jam() }
                        } label: {
                            Text(jam.jamTitle).frame(maxWidth: .infinity)
                        }
                        .disabled(!jam.canJam)
                        .accessibilityIdentifier("multiview.timecode.jam")
                        if let report = jam.report {
                            Text(report.summary)
                                .foregroundStyle(MonitorTheme.secondary)
                                .accessibilityIdentifier("multiview.timecode.summary")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(MonitorTheme.background)
                .navigationTitle(localized("Timecode Jam"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(localized("Done"), action: close)
                            .accessibilityIdentifier("multiview.timecode.done")
                    }
                }
                .task { await jam.refresh() }
            }
            .preferredColorScheme(.dark)
        }
    }
#endif

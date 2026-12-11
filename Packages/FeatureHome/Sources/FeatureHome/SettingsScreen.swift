#if canImport(UIKit)
import CirclesCore
import CirclesModel
import CirclesPlatform
import SwiftUI

/// Every preference, bound straight to `AppSettings` so each change is saved at once.
public struct SettingsScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                Section("Sound") {
                    Toggle("Sound", isOn: $settings.soundEnabled)
                    Slider(value: $settings.soundVolume, in: 0...1) {
                        Text("Volume")
                    } minimumValueLabel: {
                        Image(systemName: "speaker.fill").accessibilityHidden(true)
                    } maximumValueLabel: {
                        Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
                    }
                    .disabled(!settings.soundEnabled)
                }

                Section("Haptics") {
                    Toggle("Haptics", isOn: $settings.hapticsEnabled)
                }

                Section {
                    Toggle("Animation", isOn: $settings.animationsEnabled)
                } header: {
                    Text("Animation")
                } footer: {
                    Text("The system Reduce Motion setting is always respected.")
                }

                Section("Play") {
                    Picker("Reveal order", selection: $settings.revealOrder) {
                        ForEach(RevealOrder.allCases) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                    }
                    SliderRow(title: "Automatic reveal length",
                              valueText: "\(Int(settings.autoRevealSeconds.rounded())) seconds",
                              value: $settings.autoRevealSeconds, range: 2...30, step: 1)
                    SliderRow(title: "Finish for me at",
                              valueText: settings.finishThreshold.formatted(.percent.precision(.fractionLength(0))),
                              value: $settings.finishThreshold, range: 0.3...1, step: 0.05)
                    Toggle("Auto-advance in journeys", isOn: $settings.autoAdvance)
                    Toggle("Show suggestions", isOn: $settings.showSuggestions)
                    Toggle("Reveal on pointer hover (Mac and iPad pointers)", isOn: $settings.hoverReveals)
                    Toggle("Match photo proportions", isOn: $settings.matchPhotoAspect)
                }

                Section("Sharing defaults") {
                    Toggle("Circles mark", isOn: $settings.exportWatermark)
                    Toggle("Sound", isOn: $settings.exportSound)
                    Toggle("End on the photo", isOn: $settings.exportEndsWithPhoto)
                    Toggle("Caption", isOn: $settings.exportCaption)
                }

                Section("Your photos") {
                    Text("Photos are processed on this device. Circles has no account, ads or analytics. Pasting or sharing a web link downloads that picture from its website.")
                    Link("Privacy policy", destination: URL(string: "https://nathanfennel.com/circles-to-the-max/privacy.html")!)
                    Link("Support", destination: URL(string: "https://nathanfennel.com/contact")!)
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown")
                    Text("Original photo-to-circle canvas by Nathan Fennel.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if case .settings = router.sheet { router.sheet = nil }
                        dismiss()
                    }
                }
            }
        }
    }
}

/// A titled slider that shows its value in words above the track, so nothing is cut off.
private struct SliderRow: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingXS) {
            Text(title)
            Text(valueText).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            Slider(value: $value, in: range, step: step) { Text(title) }
                .accessibilityValue(valueText)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif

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
                Section(String(localized: "Appearance")) {
                    let choices = Picker(String(localized: "Appearance"), selection: $settings.appearance) {
                        ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    ViewThatFits(in: .horizontal) {
                        choices.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                        choices.pickerStyle(.inline)
                    }
                }

                Section(String(localized: "Sound")) {
                    Toggle(String(localized: "Sound"), isOn: $settings.soundEnabled)
                    Slider(value: $settings.soundVolume, in: 0...1) {
                        Text(String(localized: "Volume"))
                    } minimumValueLabel: {
                        Image(systemName: "speaker.fill").accessibilityHidden(true)
                    } maximumValueLabel: {
                        Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
                    }
                    .disabled(!settings.soundEnabled)
                }

                Section(String(localized: "Haptics")) {
                    Toggle(String(localized: "Haptics"), isOn: $settings.hapticsEnabled)
                }

                Section {
                    Toggle(String(localized: "Animation"), isOn: $settings.animationsEnabled)
                } header: {
                    Text(String(localized: "Animation"))
                } footer: {
                    Text(String(localized: "The system Reduce Motion setting is always respected."))
                }

                Section(String(localized: "Play")) {
                    Picker(String(localized: "Reveal order"), selection: $settings.revealOrder) {
                        ForEach(RevealOrder.allCases) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                    }
                    SliderRow(title: String(localized: "Automatic reveal length"),
                              valueText: CirclesText.seconds(settings.autoRevealSeconds),
                              value: $settings.autoRevealSeconds, range: 2...30, step: 1)
                    SliderRow(title: String(localized: "Finish for me at"),
                              valueText: settings.finishThreshold.formatted(.percent.precision(.fractionLength(0))),
                              value: $settings.finishThreshold, range: 0.3...1, step: 0.05)
                    Toggle(String(localized: "Auto-advance in journeys"), isOn: $settings.autoAdvance)
                    Toggle(String(localized: "Show suggestions"), isOn: $settings.showSuggestions)
                    Toggle(String(localized: "Reveal on pointer hover (Mac and iPad pointers)"), isOn: $settings.hoverReveals)
                    Toggle(String(localized: "Match photo proportions"), isOn: $settings.matchPhotoAspect)
                }

                Section(String(localized: "Sharing defaults")) {
                    Toggle(String(localized: "Circles mark"), isOn: $settings.exportWatermark)
                    Toggle(String(localized: "Sound"), isOn: $settings.exportSound)
                    Toggle(String(localized: "End on the photo"), isOn: $settings.exportEndsWithPhoto)
                    Toggle(String(localized: "Caption"), isOn: $settings.exportCaption)
                }

                Section(String(localized: "Your photos")) {
                    Text(String(localized: "Photos are processed on this device. Circles has no account, ads or analytics.") + " " +
                         String(localized: "Circles gets the picture from the linked website, which receives the request. Your photos are not uploaded."))
                    Link(String(localized: "Privacy policy"), destination: URL(string: "https://nathanfennel.com/circles-to-the-max/privacy.html")!)
                    Link(String(localized: "Support"), destination: URL(string: "https://nathanfennel.com/contact")!)
                }

                Section(String(localized: "About")) {
                    LabeledContent(String(localized: "Version"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? String(localized: "Unknown"))
                    Text(String(localized: "Original photo-to-circle canvas by Nathan Fennel."))
                }
            }
            .navigationTitle(String(localized: "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) {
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

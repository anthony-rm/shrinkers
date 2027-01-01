import ShrinkersCore
import SwiftUI

/// Power-user controls. Average users never need this sheet: presets drive
/// everything until an override is switched on here.
struct CompressionSettingsView: View {
    @ObservedObject var model: ShrinkersFlow

    private var defaultVideoBPP: Double {
        SavingsEstimator.videoBitsPerPixelPerFrame[model.preset] ?? 0.028
    }

    private var defaultPhotoQuality: Double {
        EncodingTargets.photoQuality(preset: model.preset)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Compression settings")
                .font(.title3.weight(.semibold))

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("Photo format")
                    .frame(width: 168, alignment: .leading)
                Picker("Photo format", selection: $model.photoFormat) {
                    Text(localized("HEIC")).tag(PhotoOutputFormat.heic)
                    Text(localized("JPEG")).tag(PhotoOutputFormat.jpeg)
                    Text(localized("Original format")).tag(PhotoOutputFormat.matchOriginal)
                }
                .labelsHidden()
                .frame(width: 180)
                Spacer()
            }
            .help(localized("Format of the compressed photo copy."))

            HStack(spacing: 12) {
                Text("Comparison")
                    .frame(width: 168, alignment: .leading)
                Picker("Comparison", selection: $model.comparisonStyle) {
                    Text(localized("Moving bar")).tag(ComparisonStyle.wipe)
                    Text(localized("Side by side")).tag(ComparisonStyle.sideBySide)
                }
                .labelsHidden()
                .frame(width: 180)
                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle(localized("Fast mode"), isOn: Binding(
                    get: { model.fastMode },
                    set: { on in
                        if on {
                            model.requestEnableFastMode()
                        } else {
                            model.fastMode = false
                        }
                    }
                ))
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(localized("Fast mode keeps compressing when you select another item, can compress every remaining item at once, and replaces all compressed originals in one go without checking each copy. Copies are still verified automatically and edited items are still disclosed first."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nativeGlassCard(cornerRadius: GlassCorners.inset)
            }

            Text("Video")
                .font(.headline)
            HStack(spacing: 12) {
                Text("Codec")
                    .frame(width: 168, alignment: .leading)
                Picker("Codec", selection: Binding(
                    get: { model.encodingOverrides.videoCodec },
                    set: { model.encodingOverrides.videoCodec = $0 }
                )) {
                    Text("HEVC").tag(VideoCodec.hevc)
                    Text("H.264").tag(VideoCodec.h264)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
                Spacer()
            }

            Toggle("Downscale 4K to 1080p", isOn: Binding(
                get: { model.encodingOverrides.downscale4KTo1080p },
                set: { model.encodingOverrides.downscale4KTo1080p = $0 }
            ))
            .disabled(model.preset != .max)
            .help("Smallest files only. Videos 4K and larger are encoded at 1080p; other presets keep the original pixel dimensions.")

            OverrideSlider(
                title: localized("Video bitrate"),
                enabled: Binding(
                    get: { model.encodingOverrides.videoBitsPerPixelPerFrame != nil },
                    set: { on in
                        model.encodingOverrides.videoBitsPerPixelPerFrame = on ? defaultVideoBPP : nil
                    }
                ),
                value: Binding(
                    get: { model.encodingOverrides.videoBitsPerPixelPerFrame ?? defaultVideoBPP },
                    set: { model.encodingOverrides.videoBitsPerPixelPerFrame = $0 }
                ),
                range: 0.006...0.12,
                display: { localized("%.3f bits/px/frame", $0) }
            )

            OverrideSlider(
                title: localized("Keyframe interval"),
                enabled: Binding(
                    get: { model.encodingOverrides.keyFrameIntervalSeconds != nil },
                    set: { on in
                        model.encodingOverrides.keyFrameIntervalSeconds = on ? 2.0 : nil
                    }
                ),
                value: Binding(
                    get: { model.encodingOverrides.keyFrameIntervalSeconds ?? 2.0 },
                    set: { model.encodingOverrides.keyFrameIntervalSeconds = $0 }
                ),
                range: 0.5...10,
                display: { localized("%.1f s", $0) }
            )

            HStack(spacing: 12) {
                Text("Audio bitrate")
                    .frame(width: 168, alignment: .leading)
                Picker("Audio bitrate", selection: Binding(
                    get: { model.encodingOverrides.audioBitrate },
                    set: { model.encodingOverrides.audioBitrate = $0 }
                )) {
                    Text("Preset default").tag(Int?.none)
                    Text("96 kbps").tag(Int?.some(96_000))
                    Text("128 kbps").tag(Int?.some(128_000))
                    Text("192 kbps").tag(Int?.some(192_000))
                    Text("256 kbps").tag(Int?.some(256_000))
                }
                .labelsHidden()
                .frame(width: 180)
                Spacer()
            }

            Divider()

            Text("Photos")
                .font(.headline)
            OverrideSlider(
                title: localized("Photo quality"),
                enabled: Binding(
                    get: { model.encodingOverrides.photoQuality != nil },
                    set: { on in
                        model.encodingOverrides.photoQuality = on ? defaultPhotoQuality : nil
                    }
                ),
                value: Binding(
                    get: { model.encodingOverrides.photoQuality ?? defaultPhotoQuality },
                    set: { model.encodingOverrides.photoQuality = $0 }
                ),
                range: 0.3...1.0,
                display: { String(format: "%.2f", $0) }
            )

            Toggle("Downscale photos to 12 MP", isOn: Binding(
                get: { model.encodingOverrides.downscalePhotosTo12MP },
                set: { model.encodingOverrides.downscalePhotosTo12MP = $0 }
            ))
            .disabled(model.preset != .max)
            .help("Smallest files only. Photos above 12 MP are encoded at 12 MP; Live Photos keep their full resolution.")
                }
            }
            .frame(height: 440)

            HStack {
                Button("Reset to Presets") {
                    model.resetCompressionSettings()
                }
                .nativeButton()
                .disabled(model.encodingOverrides.isDefault && model.photoFormat == .matchOriginal)
                Spacer()
                Button("Done") {
                    model.settingsPresented = false
                }
                .nativeProminentButton()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 540)
        .onExitCommand { model.settingsPresented = false }
        .alert(
            localized("Enable Fast mode?"),
            isPresented: Binding(
                get: { model.fastModeConfirmationPresented },
                set: { if !$0 { model.cancelEnableFastMode() } }
            )
        ) {
            Button(localized("Enable Fast mode"), role: .destructive) {
                model.confirmEnableFastMode()
            }
            Button(localized("Cancel"), role: .cancel) {
                model.cancelEnableFastMode()
            }
        } message: {
            Text(localized("Fast mode keeps compressing when you select another item, can compress every remaining item at once, and replaces all compressed originals in one go without checking each copy. Copies are still verified automatically and edited items are still disclosed first."))
        }
    }
}

private struct OverrideSlider: View {
    let title: String
    @Binding var enabled: Bool
    @Binding var value: Double
    let range: ClosedRange<Double>
    let display: (Double) -> String

    var body: some View {
        HStack(spacing: 12) {
            Toggle(title, isOn: $enabled)
                .frame(width: 168, alignment: .leading)
            Slider(value: $value, in: range)
                .disabled(!enabled)
            Text(display(value))
                .font(.caption.monospacedDigit())
                .foregroundStyle(enabled ? .secondary : .tertiary)
                .frame(width: 128, alignment: .trailing)
        }
    }
}

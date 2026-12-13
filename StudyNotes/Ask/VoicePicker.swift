import SwiftUI

/// Choose the study pal's speaking voice. Tap a voice to hear her say a
/// line in it; the one you tapped last is the one she uses. Each sample is
/// a small request to OpenAI.
struct VoicePicker: View {
    @AppStorage(StudyPalSpeaker.voiceKey) private var chosen = StudyPalSpeaker.defaultVoice
    @State private var sampler = StudyPalSpeaker()

    @State private var persian = PalSpeechStyle.prefersPersian || Locale.preferredLanguages.contains { $0.hasPrefix("fa") }
    private static let persianSample = "فرض کن یه توپ رو از ارتفاع بیست متری رها می‌کنیم. چون سرعت اولیه‌ش صفره، فقط دو ثانیه طول می‌کشه تا به زمین برسه."
    private static let sample = "Hi! I'm your study pal. Tap me and ask me anything about your notes."

    var body: some View {
        List {
            Section("Preview Language") {
                Picker("Preview Language", selection: $persian) {
                    Text("English").tag(false)
                    Text("فارسی").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: persian) { sampler.stop() }
            }
            Section {
                ForEach(StudyPalSpeaker.voices, id: \.self) { voice in
                    Button {
                        chosen = voice
                        if OpenAIKeyStore.hasKey {
                            sampler.voiceOverride = voice
                            sampler.preview(persian ? Self.persianSample : Self.sample)
                        }
                    } label: {
                        HStack {
                            Text(voice.capitalized)
                                .foregroundStyle(.primary)
                            if StudyPalSpeaker.recommendedVoices.contains(voice) {
                                Text("Recommended")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if chosen == voice {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("Chosen")
                            }
                        }
                    }
                }
            } footer: {
                if !OpenAIKeyStore.hasKey {
                    Text("Your choice applies to the next live call. Previews need an OpenAI key on this iPad.")
                } else if let problem = sampler.problem {
                    Text(problem)
                } else {
                    Text("Tap a voice to select it and hear a sample. The preview language only changes the sample.")
                }
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { sampler.stop() }
    }
}

import SwiftUI

struct TranscriptionSettings: View {
    @AppStorage(PalHearing.key) private var mode: PalHearing = .automatic
    @State private var english = false
    @State private var multilingual = PalWhisper.installed
    @State private var installing: PalHearing?
    @State private var message: String?
    @State private var confirmRemoval = false

    var body: some View {
        Form {
            Section("Voice Messages") {
                ForEach(PalHearing.allCases, id: \.self) { choice in
                    Button {
                        if (choice == .english && !english) || (choice == .multilingual && !multilingual) {
                            install(choice)
                        } else { mode = choice; message = nil }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(choice.title).foregroundStyle(.primary)
                                Text(detail(choice)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if installing == choice { ProgressView() }
                            else if mode == choice { Image(systemName: "checkmark") }
                            else if (choice == .english && !english) || (choice == .multilingual && !multilingual) {
                                Image(systemName: "arrow.down.circle")
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .disabled(installing != nil)
                    .accessibilityAddTraits(mode == choice ? .isSelected : [])
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            Section {
                Text("Local modes keep recorded audio on this iPad. Your question and page context still go to your chosen tutor. Live calls always stream audio through your live server to OpenAI.")
                Text("For questions that mix Persian and English, choose OpenAI. Automatic uses your iPad’s language preferences and can fall back to OpenAI if local speech recognition fails.")
            }
            if multilingual {
                Button("Remove Whisper Download", role: .destructive) { confirmRemoval = true }
                    .disabled(installing != nil || mode == .multilingual)
                    .confirmationDialog("Remove the local Whisper model?", isPresented: $confirmRemoval) {
                        Button("Remove Download", role: .destructive) {
                            Task {
                                do { try await PalWhisper.shared.remove(); multilingual = false }
                                catch { message = "Couldn’t remove the download." }
                            }
                        }
                    }
            }
        }
        .navigationTitle("Transcription")
        .task { english = await PalLocalSpeech.englishLocale(installedOnly: true) != nil }
    }

    private func detail(_ choice: PalHearing) -> String {
        switch choice {
        case .automatic: "Use installed English speech when English is primary, Persian isn’t a preferred language and Explain in Persian is off. Otherwise use OpenAI."
        case .english: english ? "Fast, on-device English with study vocabulary." : "Set up Apple’s English speech model if supported."
        case .multilingual: multilingual ? "Offline dictation after you finish. Persian may mishear numbers and technical terms." : "Download Whisper Small from Hugging Face for offline dictation, including Persian. Several hundred MB."
        case .cloud: "Stream to OpenAI with vocabulary from your notes. Requires an OpenAI key."
        }
    }

    private func install(_ choice: PalHearing) {
        installing = choice
        message = nil
        Task {
            defer { installing = nil }
            do {
                if choice == .english { try await PalLocalSpeech.installEnglish(); english = true }
                else { try await PalWhisper.shared.prepare(install: true); multilingual = true }
                mode = choice
            } catch {
                message = "Couldn’t prepare this model. Check your device support, storage and connection."
            }
        }
    }
}

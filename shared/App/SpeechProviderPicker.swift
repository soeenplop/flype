import FlypeCore
import SwiftUI

/// Lets the user choose between Apple Speech (in-keyboard on iOS), Cloud Speech (OpenAI gpt-4o-transcribe
/// with explicit consent and account, in-keyboard on iOS), and Parakeet (local on device; opens Flype on iOS).
struct SpeechProviderPicker: View {
    @ObservedObject var account: AccountController
    @ObservedObject var speechSetup: SpeechSetupController
    var locked: Bool
    var noteFont: Font = .footnote
    @AppStorage("speechProvider", store: FlypePreferences.defaults) private var provider = SpeechProvider
        .platformDefault.rawValue
    @AppStorage(CloudSpeech.consentKey, store: FlypePreferences.defaults) private var cloudConsent = false
    @State private var confirmingCloud = false
    @State private var needsAccount = false

    private var selected: SpeechProvider {
        SpeechProvider(rawValue: provider) ?? .platformDefault
    }

    private var activeSelection: SpeechProvider {
        if selected == .cloud && (!cloudConsent || account.session == nil) {
            if speechSetup.appleAvailable { return .apple }
            if speechSetup.parakeetInstalled { return .parakeet }
        }
        return selected
    }

    private var selectableProviders: [SpeechProvider] {
        SpeechProvider.allCases.filter { candidate in
            switch candidate {
            case .apple:
                return activeSelection == .apple || speechSetup.appleAvailable
            case .cloud:
                return true
            case .parakeet:
                return activeSelection == .parakeet || speechSetup.parakeetInstalled
            }
        }
    }

    var body: some View {
        Picker(
            L10n.text("Spracherkennung"),
            selection: Binding(
                get: { activeSelection },
                set: { chosen in
                    if chosen == .cloud {
                        if account.session == nil {
                            needsAccount = true
                        } else if cloudConsent {
                            provider = SpeechProvider.cloud.rawValue
                        } else {
                            confirmingCloud = true
                        }
                    } else {
                        provider = chosen.rawValue
                        cloudConsent = false
                    }
                })
        ) {
            ForEach(selectableProviders, id: \.rawValue) { value in
                Text(L10n.text(value.title)).tag(value)
            }
        }
        .disabled(locked)
        .confirmationDialog(
            L10n.text("Aufnahmen an OpenAI senden?"), isPresented: $confirmingCloud, titleVisibility: .visible
        ) {
            Button(L10n.text("Einschalten")) {
                cloudConsent = true
                provider = SpeechProvider.cloud.rawValue
            }
            Button(L10n.text("Abbrechen"), role: .cancel) {}
        } message: {
            Text(
                L10n.text(
                    "Jede Sprachaufnahme wird über unseren Dienstleister Supabase an OpenAI (gpt-4o-transcribe) übertragen und dort in Text umgewandelt. Flype speichert die Aufnahme nicht. Du kannst jederzeit wieder auf lokale Erkennung wechseln."
                ))
        }
        .alert(L10n.text("Flype-Konto nötig"), isPresented: $needsAccount) {
        } message: {
            Text(L10n.text("Für die Cloud-Spracherkennung brauchst du ein Flype-Konto. Melde dich zuerst an."))
        }

        #if os(iOS)
            Text(
                L10n.text(
                    "Apple arbeitet lokal direkt in der Tastatur. Cloud sendet Aufnahmen nach deiner Zustimmung direkt aus der Tastatur an OpenAI. Parakeet arbeitet lokal auf deinem Gerät und öffnet dafür kurz Flype."
                )
            )
            .font(noteFont).foregroundStyle(.secondary)
        #else
            Text(
                L10n.text(
                    "Apple und Parakeet arbeiten lokal auf deinem Gerät. Cloud sendet Aufnahmen nach deiner Zustimmung über Supabase an OpenAI."
                )
            )
            .font(noteFont).foregroundStyle(.secondary)
        #endif
    }
}

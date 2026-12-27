import SwiftUI
import VersaillesCore
import VersaillesRuntime

struct ConfirmationSettingsView: View {
    private typealias Strings = ConfirmationPreferencesStrings
    let locale: OnboardingLocale
    @State private var model: ConfirmationSettingsModel
    @Environment(\.colorSchemeContrast) private var contrast

    init(locale: OnboardingLocale, store: any ConfirmationPreferencesStore = UserDefaultsConfirmationPreferencesStore()) {
        self.locale = locale
        _model = State(initialValue: ConfirmationSettingsModel(store: store))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(Strings.sectionTitle(locale: locale)).font(.headline)
                    Spacer()
                    Button(Strings.restore(locale: locale)) { model.restore() }
                        .buttonStyle(SetupButtonStyle())
                        .disabled(model.preferences == .default)
                }
                ForEach(model.lines, id: \.self) { line in
                    switch line {
                    case let .category(category):
                        let detail = category == .sendOrPublish
                            ? Strings.sendDetails(asksBeforeEverySend: model.coversWithoutShortcut, locale: locale)
                            : Strings.example(category, locale: locale)
                        row(Strings.title(category, locale: locale), detail, Binding(
                            get: { isOn(for: category) },
                            set: { model.set($0, for: category) }
                        ))
                    }
                }
                Text(Strings.sectionFooter(locale: locale)).font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Label(Strings.blockedTitle(locale: locale), systemImage: "lock.fill").font(.headline)
                Text(Strings.blockedDetails(locale: locale)).font(.callout)
                Text(Strings.blockedFooter(locale: locale)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { model.load() }
    }

    private func isOn(for category: ConfirmationCategory) -> Bool {
        category == .sendOrPublish ? model.preferences.asksWhenSaidWithoutShortcut : model.preferences.asks(before: category)
    }

    private func row(_ title: String, _ example: String, _ isOn: Binding<Bool>) -> some View {
        let selected = isOn.wrappedValue
        let ask = Strings.ask(locale: locale)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(example).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
            Spacer(minLength: 10)
            Toggle(ask, isOn: isOn)
            .toggleStyle(SetupSwitch())
            .fixedSize()
            .accessibilityLabel("\(title), \(ask)")
            .accessibilityHint(Text(example))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.primary.opacity(selected ? 0.075 : 0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12).strokeBorder(
                selected ? Color.setupAccent : .primary.opacity(contrast == .increased ? 0.5 : 0.09),
                lineWidth: selected ? 2 : 1
            )
        )
    }
}

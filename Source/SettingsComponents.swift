import SwiftUI
import AppKit

// Shared metrics keep rows aligned when a picker, switch or progress view changes.
struct SettingsGroup<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let title: String?
    let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let title {
                Text(tr(title)).font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 10).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11)
                .background {
                    let rect = RoundedRectangle(cornerRadius: 12, style: .continuous)
                    rect.fill(scheme == .dark ? Color.white.opacity(0.036) : .white.opacity(0.75))
                        .overlay { rect.strokeBorder(.primary.opacity(contrast == .increased ? 0.28 : (scheme == .dark ? 0.02 : 0.075)), lineWidth: 0.7) }
                }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsRule: View {
    var body: some View { Divider().opacity(0.55) }
}

struct SettingsRow<Content: View>: View {
    let title: String
    let detail: String?
    let symbol: String?
    let content: Content

    init(_ title: String, detail: String? = nil, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 9) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(tr(title))
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            content
        }
        .padding(.vertical, 7)
        .frame(minHeight: 38)
    }
}

struct SettingsSwitch: View {
    let title: String
    let value: Binding<Bool>
    let detail: String?
    init(_ title: String, _ value: Binding<Bool>, detail: String? = nil) {
        self.title = title
        self.value = value
        self.detail = detail
    }
    var body: some View {
        SettingsRow(title, detail: detail) {
            Toggle(tr(title), isOn: value).toggleStyle(.switch).labelsHidden()
                .accessibilityLabel(tr(title))
        }
    }
}

struct SettingsChoice: View {
    let value: String
    var body: some View {
        HStack(spacing: 9) {
            Text(value).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .background(.primary.opacity(0.075), in: Circle())
        }
        .contentShape(Rectangle())
    }
}

struct SettingsMenu<Choice: Hashable>: View {
    let title: String
    let value: Binding<Choice>
    let choices: [Choice]
    let name: (Choice) -> String

    init(_ title: String, _ value: Binding<Choice>, _ choices: [Choice], name: @escaping (Choice) -> String) {
        self.title = title
        self.value = value
        self.choices = choices
        self.name = name
    }

    var body: some View {
        SettingsRow(title) {
            Menu {
                Picker(tr(title), selection: value) {
                    ForEach(choices, id: \.self) { item in Text(name(item)).tag(item) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: { SettingsChoice(value: name(value.wrappedValue)) }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(tr(title))
            .accessibilityValue(name(value.wrappedValue))
        }
    }
}

struct SettingsSlider: View {
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    let scale: Double

    init(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double = 1,
         unit: String = "overlay.points", scale: Double = 1) {
        self.title = title
        self.value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.scale = scale
    }
    var body: some View {
        SettingsRow(title) {
            HStack(spacing: 9) {
                Slider(value: value, in: range, step: step)
                    .accessibilityLabel(tr(title))
                Text("\(Int((value.wrappedValue * scale).rounded()))" + (unit == "%" ? "%" : " " + tr(unit)))
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
            .frame(minWidth: 145, idealWidth: 224, maxWidth: 244)
        }
    }
}

struct SettingsSearch: View {
    let title: String
    @Binding var query: String
    var submit: () -> Void = {}
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(tr(title), text: $query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand { query = ""; focused = false }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("search.clear"))
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(.primary.opacity(0.075), in: Capsule())
        .overlay { Capsule().strokeBorder(focused ? Color.accentColor : .primary.opacity(0.1), lineWidth: focused ? 2 : 0.7) }
    }
}

extension View {
    func settingsSegments() -> some View {
        self.pickerStyle(.segmented).labelsHidden()
            .frame(maxWidth: .infinity).frame(height: 24)
    }
    func settingsNote() -> some View {
        self.font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
    }
}

struct SettingsIcon: View {
    let name: String
    let color: Color
    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Image(systemName: name)
            .font(.system(size: 12, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(color.gradient, in: tile)
            .overlay { tile.strokeBorder(.white.opacity(0.24), lineWidth: 0.6) }
            .shadow(color: .black.opacity(0.13), radius: 1, y: 1)
            .accessibilityHidden(true)
    }
}

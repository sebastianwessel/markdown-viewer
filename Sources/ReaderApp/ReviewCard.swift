import ReaderRendering
import SwiftUI

/// Skip finished entries in display order, then wrap once. Reaching the
/// last open entry leaves its controls available for changing the decision.
func nextReviewItem<Order: Collection>(
    in order: Order, after index: Int, isOpen: (Int) -> Bool
) -> Int? where Order.Element == Int {
    guard let position = order.firstIndex(of: index) else { return nil }
    return order[order.index(after: position)...].first(where: isOpen) ?? order[..<position].first(where: isOpen)
}

/// The cards contain selectable text. Keep them on a quiet content surface
/// and reserve the window's glass for navigation and the floating composer.
private struct ReviewCardSurface: ViewModifier {
    @Environment(\.colorScheme) private var appearance
    @Environment(\.colorSchemeContrast) private var contrast
    let selected: Bool
    var inset = true

    func body(content: Content) -> some View {
        let surface = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let dark = appearance == .dark
        let strong = contrast == .increased
        let edge = selected ? Color.accentColor : Color.primary
        return
            content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset ? ReaderChrome.inset : 0)
            .padding(.vertical, inset ? 10 : 0)
            .background(surface.fill(Color.white.opacity(dark ? 0.065 : 0.86)))
            .overlay {
                surface.strokeBorder(
                    edge.opacity(strong ? 0.76 : selected ? 0.48 : 0.09),
                    lineWidth: selected ? (strong ? 2 : 1.25) : (strong ? 1 : 0.5)
                )
                .allowsHitTesting(false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ReviewHover: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false
    let radius: CGFloat

    func body(content: Content) -> some View {
        let active = enabled && hovering
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let control =
            content
            .background {
                shape.fill(Color.accentColor.opacity(active ? 0.1 : 0))
                    .animation(reducedMotion ? nil : .easeOut(duration: 0.12), value: active)
                    .allowsHitTesting(false)
            }
            .overlay {
                if active && contrast == .increased {
                    shape.strokeBorder(Color.primary, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .onHover { hovering = $0 }
        control.pointerStyle(enabled ? .link : nil)
    }
}

/// Show where Back leads. On a narrow page the label stays available to
/// VoiceOver while the chevron keeps its full hit area.
struct ReviewBackButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: "chevron.backward").fixedSize()
                Image(systemName: "chevron.backward")
            }
            .padding(.horizontal, 5)
            .frame(minWidth: ReaderChrome.actionSize, minHeight: ReaderChrome.actionSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .reviewHover()
        .accessibilityLabel(localized("Back") + " · " + title)
    }
}

/// Put the hit area inside the button so its keyboard ring, pointer and
/// pressed state describe the same target, even for a small chevron.
struct ReviewIconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .reviewHover(radius: ReaderChrome.actionSize / 2)
        .help(title).accessibilityLabel(title)
    }
}

extension View {
    func reviewHover(radius: CGFloat = 9) -> some View { modifier(ReviewHover(radius: radius)) }

    func reviewCard(selected: Bool) -> some View {
        modifier(ReviewCardSurface(selected: selected))
    }
}

/// Keep decisions about the review visually separate from actions which
/// change the document, such as completing a Markdown task.
struct ReviewEntryControls<Actions: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    let context: String
    @Binding var checked: Bool
    let dismissed: Bool
    let toggleDismissal: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        if dismissed {
            Button(overviewString("reopen"), action: toggleDismissal)
                .accessibilityLabel(overviewString("reopen") + " · " + context)
        } else {
            let action = overviewString(checked ? "unreview" : "review")
            Button {
                checked.toggle()
            } label: {
                Label {
                    Text(verbatim: action).font(.body)
                } icon: {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .contentTransition(reducedMotion ? .identity : .symbolEffect(.replace))
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                        .animation(reducedMotion ? nil : .snappy(duration: 0.2), value: checked)
                }
                .frame(minWidth: ReaderChrome.actionSize, minHeight: ReaderChrome.actionSize)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).reviewHover()
                .accessibilityLabel(action + " · " + context)
                .accessibilityValue(checked ? summaryString("checked") : "")
                .accessibilityHint(summaryString("scope"))
                .help(checked ? action : action + "\n" + summaryString("scope"))
            Menu {
                actions()
                Button(overviewString("dismiss"), systemImage: "minus.circle", action: toggleDismissal)
                    .accessibilityHint(summaryString("scope"))
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.medium))
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).labelStyle(.titleAndIcon).fixedSize()
                .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                .contentShape(Rectangle())
                .reviewHover()
                .accessibilityLabel(overviewString("actions") + " · " + context)
                .help(overviewString("actions"))
        }
    }
}

/// Match a collapsed review card's keyboard and pointer behavior even when
/// the source label is short. Leave the expanded quote selectable.
struct ReviewDisclosure<Content: View>: View {
    let title: String
    var isExpanded: Binding<Bool>? = nil
    var detail: String? = nil
    @ViewBuilder let content: () -> Content
    @State private var localExpansion = false

    var body: some View {
        let expanded = isExpanded ?? $localExpansion
        Button {
            expanded.wrappedValue.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.gap) {
                Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .frame(width: 14)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(.system(size: 14, weight: .medium))
                    if let detail {
                        Text(verbatim: detail).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: ReaderChrome.actionSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).reviewHover()
        .accessibilityValue(knowledgeString(expanded.wrappedValue ? "expanded" : "collapsed"))
        if expanded.wrappedValue { content() }
    }
}

struct ReviewCardActions<Actions: View>: View {
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: ReaderChrome.gap) { actions() }.fixedSize()
            HStack(spacing: ReaderChrome.gap) { actions() }.labelStyle(.titleOnly).fixedSize()
            VStack(alignment: .leading, spacing: ReaderChrome.gap) { actions() }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }
}

/// Keep the entire heading for reading or disclosure. Source and editing
/// actions lead the footer, and personal review status stays at its end.
struct ReviewCardFooter<Actions: View, Status: View>: View {
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let status: () -> Status

    var body: some View {
        let controls = HStack(spacing: 4) { status() }.fixedSize()
        ViewThatFits(in: .horizontal) {
            row(controls.labelStyle(.titleAndIcon))
            row(controls.labelStyle(.iconOnly))
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                ReviewCardActions { actions() }
                ViewThatFits(in: .horizontal) {
                    controls
                    controls.labelStyle(.iconOnly)
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ controls: some View) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: ReaderChrome.gap) { actions() }
                .buttonStyle(.bordered).controlSize(.regular).fixedSize()
            Spacer(minLength: ReaderChrome.gap)
            controls
        }
    }
}

/// Fit short excerpts without pushing actions out of reach for long ones.
/// A revision picker can reserve the viewport to hold its position.
struct ReaderPopoverScroll<Content: View>: View {
    let limit: CGFloat
    var reserveHeight = false
    @ViewBuilder var content: () -> Content
    @State private var measuredHeight: CGFloat?

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    ceil($0.size.height)
                } action: {
                    measuredHeight = $0
                }
        }
        .frame(height: reserveHeight ? limit : min(limit, measuredHeight ?? limit))
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Scope and validation warnings need a visible symbol even without color.
struct ReviewWarning: View {
    let message: String

    var body: some View {
        Label {
            Text(verbatim: message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Signs and spoken labels distinguish the two versions even without color.
struct ReviewPassage: View {
    let text: String
    let added: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.gap) {
            Image(systemName: added ? "plus" : "minus")
                .font(.caption.weight(.bold)).foregroundStyle(added ? Color.green : Color.red)
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .font(.system(size: 15)).lineSpacing(3).foregroundStyle(.primary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(summaryString(added ? "after" : "before") + " " + text))
    }
}

/// A single, keyboard-reachable target for the other entries. Only the
/// selected item needs a complete set of review controls.
struct ReviewCardButton: View {
    let title: Text
    let context: String
    let symbol: String
    var tint: Color = .secondary
    var outcome: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(tint)
                    .accessibilityLabel(context)
                VStack(alignment: .leading, spacing: 3) {
                    if let outcome {
                        Text(verbatim: outcome).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    }
                    title.font(.system(size: 15)).lineSpacing(3).lineLimit(2).multilineTextAlignment(.leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: ReaderChrome.actionSize)
            .padding(.horizontal, ReaderChrome.inset)
            .padding(.vertical, 10)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain).reviewHover(radius: 14)
        .help(context)
        .modifier(ReviewCardSurface(selected: false, inset: false))
    }
}

/// Keep each label alongside its own quote in either reading direction.
struct ComparedInstructions: View, Equatable {
    let firstLabel: String
    let first: String
    let secondLabel: String
    let second: String

    var body: some View {
        let a = AttributedString(first)
        let b = AttributedString(second)
        let original = passage(firstLabel, emphasizing(a, against: b))
        let counterpart = passage(secondLabel, emphasizing(b, against: a))
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: ReaderChrome.inset) {
                original
                counterpart
            }
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                original
                counterpart
            }
        }
    }

    private func passage(_ title: String, _ quote: AttributedString) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(title)
            Text(quote).fixedSize(horizontal: false, vertical: true)
        }
        .frame(idealWidth: 240, maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func emphasizing(_ line: AttributedString, against other: AttributedString) -> AttributedString {
        guard let span = line.differingSpan(from: other) else { return line }
        var result = line
        result[span].inlinePresentationIntent = .stronglyEmphasized
        return result
    }
}

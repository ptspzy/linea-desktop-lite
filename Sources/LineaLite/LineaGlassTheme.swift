import AppKit
import SwiftUI

// MARK: - Canonical Linea Palette (mirrors linea/DESIGN.md & insights-current.png)

struct LineaTheme: Sendable {
  let scheme: ColorScheme

  var isDark: Bool { scheme == .dark }

  // Quiet architectural surfaces — zero fake gradients
  var canvas: Color { isDark ? Color(hex: 0x161513) : Color(hex: 0xFFFFFF) }
  var subtleSurface: Color { isDark ? Color(hex: 0x1E1D1A) : Color(hex: 0xF9F8F5) }
  var softSurface: Color { isDark ? Color(hex: 0x26241F) : Color(hex: 0xF1EFEA) }
  var hoverSurface: Color { isDark ? Color(hex: 0x2B2924) : Color(hex: 0xEDEBE5) }
  var controlFill: Color { isDark ? Color(hex: 0x22211D) : Color(hex: 0xFFFFFF) }

  // Crisp editorial ink hierarchy (`faint` is strictly decorative, never readable copy)
  var text: Color { isDark ? Color(hex: 0xF3F0E8) : Color(hex: 0x1D1C1A) }
  var muted: Color { isDark ? Color(hex: 0xAAA59A) : Color(hex: 0x6E6C66) }
  var faint: Color { isDark ? Color(hex: 0x777268) : Color(hex: 0xA8A59D) }

  // 1px precision hairlines
  var border: Color { isDark ? Color(hex: 0x2F2D28) : Color(hex: 0xE7E3DA) }
  var borderStrong: Color { isDark ? Color(hex: 0x413D35) : Color(hex: 0xD8D2C6) }

  // Ink-black primary action
  var action: Color { isDark ? Color(hex: 0xF3F0E8) : Color(hex: 0x1D1C1A) }
  var actionHover: Color { isDark ? Color(hex: 0xFFFFFF) : Color(hex: 0x000000) }
  var actionContrast: Color { isDark ? Color(hex: 0x141310) : Color(hex: 0xFFFFFF) }

  // Semantic accents — strictly for live state only
  var success: Color { isDark ? Color(hex: 0x72C6AD) : Color(hex: 0x1D7A66) }
  var successSoft: Color { isDark ? Color(hex: 0x142821) : Color(hex: 0xEDF9F4) }
  var warning: Color { isDark ? Color(hex: 0xE4B15E) : Color(hex: 0xA45D08) }
  var warningSoft: Color { isDark ? Color(hex: 0x322712) : Color(hex: 0xFFF7E8) }
  var danger: Color { isDark ? Color(hex: 0xEE7F78) : Color(hex: 0xC53B35) }
  var dangerSoft: Color { isDark ? Color(hex: 0x331C1A) : Color(hex: 0xFFF1F0) }

  func heatmapColor(level: Int) -> Color {
    switch level {
    case 0: isDark ? Color(hex: 0x272521) : Color(hex: 0xECEAE3)
    case 1: isDark ? Color(hex: 0x4E4B43) : Color(hex: 0xC8C4BA)
    case 2: isDark ? Color(hex: 0x7E7A70) : Color(hex: 0x918D84)
    case 3: isDark ? Color(hex: 0xB8B3A7) : Color(hex: 0x57554F)
    default: isDark ? Color(hex: 0xF3F0E8) : Color(hex: 0x1D1C1A)
    }
  }
}

extension Color {
  init(hex: UInt32, opacity: Double = 1.0) {
    let r = Double((hex >> 16) & 0xFF) / 255.0
    let g = Double((hex >> 8) & 0xFF) / 255.0
    let b = Double(hex & 0xFF) / 255.0
    self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
  }
}

// MARK: - Authentic Linea Vector Brand Mark (from linea/apps/desktop/src/LineaLogoMark.tsx)

struct LineaMarkPath: Shape {
  func path(in rect: CGRect) -> Path {
    let sx = rect.width / 24.0
    let sy = rect.height / 24.0
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
    }
    var p = Path()
    p.move(to: pt(4.5, 4.75))
    p.addLine(to: pt(4.5, 19.25))
    p.addLine(to: pt(10.75, 19.25))
    p.move(to: pt(14.5, 10.25))
    p.addLine(to: pt(14.5, 15.75))
    p.move(to: pt(18.25, 6.75))
    p.addLine(to: pt(18.25, 17.25))
    p.move(to: pt(21.5, 11.25))
    p.addLine(to: pt(21.5, 15.75))
    return p
  }
}

struct LineaLogoBadge: View {
  @Environment(\.colorScheme) private var colorScheme
  var size: CGFloat = 22

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        .fill(theme.action)
      LineaMarkPath()
        .stroke(
          theme.actionContrast,
          style: StrokeStyle(lineWidth: max(1.6, size * 0.095), lineCap: .round, lineJoin: .round)
        )
        .frame(width: size * 0.64, height: size * 0.64)
    }
    .frame(width: size, height: size)
  }
}

// MARK: - Native macOS 26 Liquid Glass Primitives (floating chrome & hero controls only)

struct LineaFloatingGlassCapsule<Content: View>: View {
  @Environment(\.colorScheme) private var colorScheme
  var interactive: Bool = false
  var tint: Color? = nil
  let content: Content

  init(
    interactive: Bool = false,
    tint: Color? = nil,
    @ViewBuilder content: () -> Content
  ) {
    self.interactive = interactive
    self.tint = tint
    self.content = content()
  }

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    #if compiler(>=6.2)
    if #available(macOS 26.0, *) {
      GlassEffectContainer {
        let baseGlass: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
        content
          .glassEffect(interactive ? baseGlass.interactive() : baseGlass, in: Capsule())
      }
    } else {
      fallbackCapsule(theme: theme)
    }
    #else
    fallbackCapsule(theme: theme)
    #endif
  }

  private func fallbackCapsule(theme: LineaTheme) -> some View {
    content
      .background(.ultraThinMaterial, in: Capsule())
      .background {
        if let tint {
          Capsule().fill(tint)
        }
      }
      .overlay(Capsule().stroke(tint == nil ? theme.border : theme.borderStrong, lineWidth: 0.8))
  }
}

struct LineaSoftScrollEdgeModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if compiler(>=6.2)
    if #available(macOS 26.0, *) {
      content.scrollEdgeEffectStyle(.soft, for: .top)
    } else {
      content
    }
    #else
    content
    #endif
  }
}

extension View {
  func lineaSoftScrollEdge() -> some View {
    modifier(LineaSoftScrollEdgeModifier())
  }
}

// MARK: - Tactile Native-Grade Button Styles

struct LineaInkButtonStyle: ButtonStyle {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled
  var compact: Bool = false
  var danger: Bool = false
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    let theme = LineaTheme(scheme: colorScheme)
    let bg = danger ? theme.danger : (hovered ? theme.actionHover : theme.action)
    // In Dark Mode, theme.danger (#EE7F78) needs dark ink (#141310, 7.4:1 AAA) instead of white (2.64:1 fail).
    let fg = danger ? (colorScheme == .dark ? theme.actionContrast : Color.white) : theme.actionContrast

    configuration.label
      .font(.system(size: compact ? 12 : 12.5, weight: .medium))
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
      .foregroundColor(fg)
      .padding(.horizontal, compact ? 10 : 14)
      .frame(height: compact ? 26 : 30)
      .background(
        bg,
        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
      )
      .opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1.0) : 0.45)
      .animation(.easeOut(duration: 0.12), value: hovered)
      .onHover { hovered = $0 }
  }
}

struct LineaQuietButtonStyle: ButtonStyle {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled
  var compact: Bool = false
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    let theme = LineaTheme(scheme: colorScheme)
    let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    configuration.label
      .font(.system(size: compact ? 12 : 12.5, weight: .medium))
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
      .foregroundColor(theme.text)
      .padding(.horizontal, compact ? 10 : 12)
      .frame(height: compact ? 26 : 30)
      .background(
        hovered ? theme.hoverSurface : theme.controlFill,
        in: shape
      )
      .overlay(
        shape.stroke(hovered ? theme.borderStrong : theme.border, lineWidth: 1)
      )
      .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1.0) : 0.45)
      .animation(.easeOut(duration: 0.12), value: hovered)
      .onHover { hovered = $0 }
  }
}

// MARK: - Clean Native Hairline Input Field

struct LineaInputFieldModifier: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme
  var compact: Bool = false

  func body(content: Content) -> some View {
    let theme = LineaTheme(scheme: colorScheme)
    let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
    content
      .textFieldStyle(.plain)
      .font(.system(size: compact ? 12.5 : 13))
      .foregroundColor(theme.text)
      .padding(.horizontal, 10)
      .frame(height: compact ? 28 : 32)
      .background(theme.controlFill, in: shape)
      .overlay(shape.stroke(theme.borderStrong, lineWidth: 1))
  }
}

extension View {
  func lineaInputField(compact: Bool = false) -> some View {
    modifier(LineaInputFieldModifier(compact: compact))
  }
}

// MARK: - Editorial Layout Primitives (Shared across Shell, Capture, Insights, Engine & Settings)

struct HairlineDivider: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Rectangle()
      .fill(LineaTheme(scheme: colorScheme).border)
      .frame(height: 1)
  }
}

struct SectionTitleBar: View {
  @Environment(\.colorScheme) private var colorScheme
  let title: String
  var trailing: String? = nil

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(title)
        .font(.system(size: 13.5, weight: .semibold))
        .foregroundColor(theme.text)
      Spacer(minLength: 8)
      if let trailing, !trailing.isEmpty {
        Text(trailing)
          .font(.system(size: 12).monospacedDigit())
          .foregroundColor(theme.muted)
          .lineLimit(1)
      }
    }
  }
}

struct LineaGroupedSurface<Content: View>: View {
  @Environment(\.colorScheme) private var colorScheme
  let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    VStack(alignment: .leading, spacing: 0) {
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.subtleSurface, in: shape)
    .clipShape(shape)
    .overlay(shape.stroke(theme.border, lineWidth: 1))
  }
}

struct LineaSettingsRow<Trailing: View>: View {
  @Environment(\.colorScheme) private var colorScheme
  let title: String
  var caption: String? = nil
  let trailing: Trailing

  init(_ title: String, caption: String? = nil, @ViewBuilder trailing: () -> Trailing) {
    self.title = title
    self.caption = caption
    self.trailing = trailing()
  }

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    HStack(alignment: .center, spacing: 0) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.system(size: 13))
          .foregroundColor(theme.text)
        if let caption, !caption.isEmpty {
          Text(caption)
            .font(.system(size: 11.5))
            .foregroundColor(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 16)
      trailing
    }
    .padding(.horizontal, 16)
    .padding(.vertical, caption == nil ? 10 : 12)
  }
}

struct SettingKeyValueRow<Control: View>: View {
  @Environment(\.colorScheme) private var colorScheme
  let label: String
  var caption: String? = nil
  var inset: Bool = true
  let control: Control

  init(
    _ label: String,
    caption: String? = nil,
    inset: Bool = true,
    @ViewBuilder control: () -> Control
  ) {
    self.label = label
    self.caption = caption
    self.inset = inset
    self.control = control()
  }

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    HStack(alignment: caption == nil ? .center : .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 2) {
        Text(label)
          .font(.system(size: 13))
          .foregroundColor(theme.text)
        if let caption, !caption.isEmpty {
          Text(caption)
            .font(.system(size: 11.5))
            .foregroundColor(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(width: 128, alignment: .leading)

      control
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, inset ? 16 : 0)
    .padding(.vertical, inset ? (caption == nil ? 10 : 12) : 0)
  }
}

struct LineaUnderlineTabItem<ID: Hashable>: Identifiable {
  let id: ID
  let title: String
  var badge: String?
  var showDot: Bool

  init(id: ID, title: String, badge: String? = nil, showDot: Bool = false) {
    self.id = id
    self.title = title
    self.badge = badge
    self.showDot = showDot
  }
}

struct LineaUnderlineTabBar<ID: Hashable>: View {
  @Environment(\.colorScheme) private var colorScheme
  let items: [LineaUnderlineTabItem<ID>]
  @Binding var selection: ID

  init(items: [LineaUnderlineTabItem<ID>], selection: Binding<ID>) {
    self.items = items
    self._selection = selection
  }

  init(items: [(id: ID, title: String, badge: String?, showDot: Bool)], selection: Binding<ID>) {
    self.items = items.map {
      LineaUnderlineTabItem(id: $0.id, title: $0.title, badge: $0.badge, showDot: $0.showDot)
    }
    self._selection = selection
  }

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    VStack(spacing: 0) {
      HStack(spacing: 24) {
        ForEach(items) { item in
          LineaUnderlineTabButton(
            title: item.title,
            badge: item.badge,
            showDot: item.showDot,
            isSelected: selection == item.id,
            theme: theme
          ) {
            selection = item.id
          }
        }
        Spacer(minLength: 0)
      }
      .overlay(alignment: .bottom) {
        HairlineDivider()
      }
    }
  }
}

private struct LineaUnderlineTabButton: View {
  let title: String
  let badge: String?
  let showDot: Bool
  let isSelected: Bool
  let theme: LineaTheme
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Text(title)
          .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
          .foregroundColor(isSelected || hovered ? theme.text : theme.muted)
        if let badge, !badge.isEmpty {
          Text(badge)
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundColor(theme.muted)
        }
        if showDot {
          Circle()
            .fill(theme.action)
            .frame(width: 5, height: 5)
        }
      }
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
      .frame(height: 34)
      .overlay(alignment: .bottom) {
        Capsule()
          .fill(isSelected ? theme.action : Color.clear)
          .frame(height: 2)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .onHover { hovered = $0 }
    .animation(.easeOut(duration: 0.12), value: hovered)
  }
}

enum LineaStatusNoticeTone: Sendable {
  case info
  case warning
  case danger
}

struct LineaStatusNotice<Actions: View>: View {
  @Environment(\.colorScheme) private var colorScheme
  let tone: LineaStatusNoticeTone
  let message: String
  var icon: String?
  let actions: Actions

  init(
    tone: LineaStatusNoticeTone,
    message: String,
    icon: String? = nil,
    @ViewBuilder actions: () -> Actions
  ) {
    self.tone = tone
    self.message = message
    self.icon = icon
    self.actions = actions()
  }

  var body: some View {
    let theme = LineaTheme(scheme: colorScheme)
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    let fill: Color = switch tone {
    case .info: theme.softSurface
    case .warning: theme.warningSoft
    case .danger: theme.dangerSoft
    }
    let stroke: Color = switch tone {
    case .info: theme.border
    case .warning: theme.warning.opacity(theme.isDark ? 0.35 : 0.25)
    case .danger: theme.danger.opacity(theme.isDark ? 0.35 : 0.25)
    }
    let iconColor: Color = switch tone {
    case .info: theme.text
    case .warning: theme.warning
    case .danger: theme.danger
    }
    let symbolName: String = icon ?? {
      switch tone {
      case .info: "info.circle"
      case .warning: "exclamationmark.circle"
      case .danger: "exclamationmark.triangle"
      }
    }()

    HStack(spacing: 10) {
      Image(systemName: symbolName)
        .font(.system(size: 13))
        .foregroundColor(iconColor)
      Text(message)
        .font(.system(size: 12.5))
        .foregroundColor(theme.text)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 12)
      actions
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(fill, in: shape)
    .overlay(shape.stroke(stroke, lineWidth: 1))
  }
}

extension LineaStatusNotice where Actions == EmptyView {
  init(tone: LineaStatusNoticeTone, message: String, icon: String? = nil) {
    self.init(tone: tone, message: message, icon: icon) {
      EmptyView()
    }
  }
}

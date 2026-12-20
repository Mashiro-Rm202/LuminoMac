import Foundation
import AppKit
import SwiftUI

struct FontOption: Identifiable, Hashable {
    var id: String { familyName }
    let familyName: String
    let displayName: String
}

enum FontCatalog {
    /// Popular CJK-friendly macOS fonts surfaced at the top if installed on the user's Mac
    private static let recommendedFamilies: [(family: String, label: String)] = [
        ("PingFang SC", "苹方-简 (PingFang SC)"),
        ("PingFang TC", "苹方-繁 (PingFang TC)"),
        ("Hiragino Sans GB", "冬青黑体 (Hiragino Sans GB)"),
        ("Heiti SC", "黑体-简 (Heiti SC)"),
        ("Songti SC", "宋体-简 (Songti SC)"),
        ("Kaiti SC", "楷体-简 (Kaiti SC)"),
        ("Yuanti SC", "圆体-简 (Yuanti SC)"),
        ("STHeiti", "华文黑体 (STHeiti)"),
        ("STKaiti", "华文楷体 (STKaiti)"),
        ("STSong", "华文宋体 (STSong)"),
        ("LXGW WenKai", "霞鹜文楷 (LXGW WenKai)"),
        ("LXGW WenKai Screen", "霞鹜文楷屏幕阅读版"),
        ("Source Han Sans SC", "思源黑体 (Source Han Sans SC)"),
        ("Source Han Serif SC", "思源宋体 (Source Han Serif SC)"),
        ("Noto Sans SC", "Noto Sans SC"),
        ("Noto Serif SC", "Noto Serif SC"),
        ("HarmonyOS Sans SC", "鸿蒙黑体 (HarmonyOS Sans SC)"),
        ("MiSans", "小米兰亭 MiSans"),
        ("SF Pro", "SF Pro"),
        ("Helvetica Neue", "Helvetica Neue")
    ]

    static let availableOptions: [FontOption] = {
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        var options: [FontOption] = [
            FontOption(familyName: "", displayName: "系统默认")
        ]
        var added: Set<String> = [""]

        // 1. Recommended CJK / clean UI fonts that exist on this Mac
        for item in recommendedFamilies where installed.contains(item.family) {
            options.append(FontOption(familyName: item.family, displayName: item.label))
            added.insert(item.family)
        }

        // 2. Remaining installed system & user fonts (skip internal dot-prefixed hidden fonts)
        let others = installed
            .filter { !$0.hasPrefix(".") && !added.contains($0) }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        for family in others {
            let localized = NSFontManager.shared.localizedName(forFamily: family, face: nil)
            let label = localized == family ? family : "\(localized) (\(family))"
            options.append(FontOption(familyName: family, displayName: label))
        }

        return options
    }()

    private static let fontCacheLock = NSLock()
    private static var fontCache: [String: Font] = [:]
    private static var nsFontCache: [String: NSFont] = [:]

    /// Resolves a family name + weight + size into a cached NSFont (for CoreText / sprite rasterization)
    static func nsFont(familyName: String, size: CGFloat, weight: DanmakuFontWeight) -> NSFont {
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let roundedSize = (size * 2).rounded() / 2
        let key = "\(trimmed)|\(roundedSize)|\(weight.rawValue)"

        if let cached = fontCacheLock.withLock({ nsFontCache[key] }) {
            return cached
        }

        let resolved: NSFont
        if trimmed.isEmpty {
            resolved = NSFont.systemFont(ofSize: roundedSize, weight: weight.nsFontWeight)
        } else if let familyFont = NSFontManager.shared.font(
            withFamily: trimmed,
            traits: [],
            weight: weight.appKitWeight,
            size: roundedSize
        ) {
            resolved = familyFont
        } else if let direct = NSFont(name: trimmed, size: roundedSize) {
            resolved = direct
        } else {
            resolved = NSFont.systemFont(ofSize: roundedSize, weight: weight.nsFontWeight)
        }

        fontCacheLock.withLock {
            if nsFontCache.count > 128 {
                nsFontCache.removeAll(keepingCapacity: true)
            }
            nsFontCache[key] = resolved
        }
        return resolved
    }

    /// Resolves a family name + weight + size into a cached SwiftUI Font (safely falling back to system font)
    static func swiftUIFont(familyName: String, size: CGFloat, weight: DanmakuFontWeight) -> Font {
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let roundedSize = (size * 2).rounded() / 2
        let key = "\(trimmed)|\(roundedSize)|\(weight.rawValue)"

        if let cached = fontCacheLock.withLock({ fontCache[key] }) {
            return cached
        }

        let resolved: Font
        if trimmed.isEmpty {
            resolved = .system(size: roundedSize, weight: weight.swiftUIWeight)
        } else if let nsFont = NSFontManager.shared.font(
            withFamily: trimmed,
            traits: [],
            weight: weight.appKitWeight,
            size: roundedSize
        ) {
            resolved = Font(nsFont)
        } else {
            resolved = Font.custom(trimmed, size: roundedSize).weight(weight.swiftUIWeight)
        }

        fontCacheLock.withLock {
            if fontCache.count > 128 {
                fontCache.removeAll(keepingCapacity: true)
            }
            fontCache[key] = resolved
        }
        return resolved
    }
}

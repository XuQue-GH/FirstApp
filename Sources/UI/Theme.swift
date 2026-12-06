import SwiftUI

/// 计算器外壳的配色。外壳必须跟随系统深浅色，否则在浅色手机上会露馅。
struct Palette {
    let background: Color
    let keyNumber: Color
    let keyFunction: Color
    let keyLabel: Color
    let functionLabel: Color
    let operatorFill: Color
    let text: Color
    let textDim: Color
    let panel: Color
    /// 按键按下时叠在上面的一层，跟系统计算器一样只改亮度
    let keyHighlight: Color

    static let dark = Palette(
        background: .black,
        keyNumber: Color(white: 0.20),
        keyFunction: Color(white: 0.62),
        keyLabel: .white,
        functionLabel: .black,
        operatorFill: Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255),
        text: .white,
        textDim: Color(white: 0.55),
        panel: Color(white: 0.13),
        keyHighlight: Color.white.opacity(0.12)
    )

    static let light = Palette(
        background: .white,
        keyNumber: Color(white: 0.84),
        keyFunction: Color(white: 0.70),
        keyLabel: .black,
        functionLabel: .black,
        operatorFill: Color(red: 0 / 255, green: 122 / 255, blue: 255 / 255),
        text: .black,
        textDim: Color(white: 0.42),
        panel: Color(white: 0.92),
        keyHighlight: Color.black.opacity(0.08)
    )

    static func of(_ scheme: ColorScheme) -> Palette {
        scheme == .dark ? .dark : .light
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.dark
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

extension View {
    /// 把配色注入子树
    func palette(_ scheme: ColorScheme) -> some View {
        environment(\.palette, Palette.of(scheme))
    }
}

enum Theme {
    static let blue = Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255)
    static let keyNumber = Color(white: 0.20)
    static let keyFunction = Color(white: 0.62)
    static let keyDark = Color(white: 0.13)
    static let panel = Color(white: 0.09)
    static let textDim = Color(white: 0.55)
}

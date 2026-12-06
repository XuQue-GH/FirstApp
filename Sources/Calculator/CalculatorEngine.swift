import Foundation

enum CalcOp: String {
    case add = "+"
    case sub = "−"
    case mul = "×"
    case div = "÷"
}

final class CalculatorEngine: ObservableObject {
    @Published private(set) var entry: String = "0"
    @Published private(set) var expressionLine: String = ""
    @Published private(set) var liveLine: String = "0"

    private var lhs: Decimal?
    private var op: CalcOp?
    private var replaceOnNextDigit = true
    private var errorState = false
    private var justEvaluated = false

    // MARK: 给外壳用的状态

    /// 屏幕清空（可以长按 = 3 秒进初始化）
    var setupReady: Bool {
        !errorState && op == nil && lhs == nil && replaceOnNextDigit
            && entry == "0" && expressionLine.isEmpty
    }

    /// 当前输入正好是 6 位数字（可以长按 = 试密码）
    var sixDigitCode: String? {
        guard !errorState, op == nil, lhs == nil, entry.count == 6,
              entry.allSatisfy({ $0.isNumber }) else { return nil }
        return entry
    }

    var entryDisplay: String { formatEntry(entry) }

    // MARK: 输入

    func tapDigit(_ d: String) {
        if errorState { clearAll() }
        if justEvaluated { clearAll() }

        if replaceOnNextDigit {
            entry = (d == ".") ? "0." : d
            replaceOnNextDigit = false
        } else if d == "." {
            if entry.contains(".") { return }
            entry += "."
        } else {
            let digitCount = entry.filter { $0.isNumber }.count
            if digitCount >= 9 { return }
            if entry == "0" {
                entry = d
            } else if entry == "-0" {
                entry = "-" + d
            } else {
                entry += d
            }
        }
        refresh()
    }

    func toggleSign() {
        if errorState { return }
        if entry.hasPrefix("-") {
            entry.removeFirst()
        } else if entry != "0" {
            entry = "-" + entry
        }
        refresh()
    }

    func percent() {
        if errorState { return }
        let value = decimal(entry)
        var result: Decimal
        if let l = lhs, let o = op, (o == .add || o == .sub), !replaceOnNextDigit {
            result = l * value / 100
        } else {
            result = value / 100
        }
        entry = plain(result)
        replaceOnNextDigit = false
        refresh()
    }

    func setOp(_ newOp: CalcOp) {
        if errorState { return }
        justEvaluated = false

        if let l = lhs, let currentOp = op, !replaceOnNextDigit {
            let r = evaluate(l, currentOp, decimal(entry))
            if r.isNaN { setError(); return }
            lhs = r
            entry = plain(r)
        } else if lhs == nil {
            lhs = decimal(entry)
        }
        op = newOp
        replaceOnNextDigit = true
        refresh()
    }

    @discardableResult
    func equals() -> (expression: String, result: String)? {
        if errorState { return nil }
        guard let l = lhs, let o = op else { return nil }

        let rhsText = replaceOnNextDigit ? plain(l) : entry
        let r = evaluate(l, o, decimal(rhsText))
        let expr = "\(formatValue(l))\(o.rawValue)\(formatEntry(rhsText))"

        if r.isNaN {
            setError()
            expressionLine = expr
            return nil
        }

        let resultText = formatValue(r)
        expressionLine = expr + "="
        liveLine = resultText
        entry = plain(r)
        lhs = nil
        op = nil
        replaceOnNextDigit = true
        justEvaluated = true
        return (expr, resultText)
    }

    func backspace() {
        if errorState { clearAll(); return }
        if justEvaluated { clearAll(); return }
        if replaceOnNextDigit { return }
        if !entry.isEmpty { entry.removeLast() }
        if entry.isEmpty || entry == "-" {
            entry = "0"
            replaceOnNextDigit = true
        }
        refresh()
    }

    func clearAll() {
        entry = "0"
        expressionLine = ""
        liveLine = "0"
        lhs = nil
        op = nil
        replaceOnNextDigit = true
        errorState = false
        justEvaluated = false
    }

    // MARK: 内部

    private func setError() {
        errorState = true
        entry = "错误"
        expressionLine = ""
        liveLine = "错误"
        lhs = nil
        op = nil
        replaceOnNextDigit = true
        justEvaluated = false
    }

    private func refresh() {
        if errorState { return }
        if let l = lhs, let o = op {
            let rhs = replaceOnNextDigit ? "" : entry
            expressionLine = "\(formatValue(l))\(o.rawValue)\(rhs.isEmpty ? "" : formatEntry(rhs))"
            if rhs.isEmpty {
                liveLine = formatValue(l)
            } else {
                let r = evaluate(l, o, decimal(rhs))
                liveLine = r.isNaN ? "错误" : formatValue(r)
            }
        } else {
            expressionLine = ""
            liveLine = formatEntry(entry)
        }
    }

    private func evaluate(_ a: Decimal, _ o: CalcOp, _ b: Decimal) -> Decimal {
        switch o {
        case .add: return a + b
        case .sub: return a - b
        case .mul: return a * b
        case .div:
            if b == 0 { return Decimal.nan }
            return a / b
        }
    }

    private func decimal(_ s: String) -> Decimal {
        Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")) ?? 0
    }

    /// 内部用的原始数字串（无千分位，最多 9 位有效数字）
    private func plain(_ d: Decimal) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.decimalSeparator = "."
        f.maximumSignificantDigits = 9
        return f.string(from: d as NSDecimalNumber) ?? "0"
    }

    /// 显示用：带千分位、保留正在输入的小数点
    func formatEntry(_ s: String) -> String {
        if s.isEmpty || s == "错误" { return s }
        let negative = s.hasPrefix("-")
        var body = negative ? String(s.dropFirst()) : s
        var frac = ""
        var hasDot = false
        if let dot = body.firstIndex(of: ".") {
            hasDot = true
            frac = String(body[body.index(after: dot)...])
            body = String(body[..<dot])
        }
        var out = (negative ? "-" : "") + groupInteger(body)
        if hasDot { out += "." + frac }
        return out
    }

    func formatValue(_ d: Decimal) -> String {
        let magnitude = abs(d)
        let big = Decimal(string: "1000000000000")!
        let tiny = Decimal(string: "0.00000001")!
        if magnitude != 0 && (magnitude >= big || magnitude < tiny) {
            let dv = NSDecimalNumber(decimal: d).doubleValue
            return String(format: "%.6g", dv)
        }
        return formatEntry(plain(d))
    }

    private func groupInteger(_ digits: String) -> String {
        if digits.isEmpty { return "0" }
        var out = ""
        let chars = Array(digits)
        for (i, c) in chars.enumerated() {
            if i > 0 && (chars.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return out
    }
}

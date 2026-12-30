import Foundation

/// モデル出力に含まれる LaTeX 数式（$...$, $$...$$, \(...\), \[...\]）を
/// 読みやすい Unicode テキストに変換する簡易フォーマッタ。
/// 外部ライブラリを使わず、オフラインで動作する。
enum LaTeXFormatter {

    /// テキスト中の数式部分だけを変換して返す
    static func format(_ text: String) -> String {
        var result = text
        // 長い区切りから順に処理する（$$ を $ より先に）
        result = result.replacing(#/\$\$([\s\S]+?)\$\$/#) { "\n" + convertMath(String($0.1)) + "\n" }
        result = result.replacing(#/\\\[([\s\S]+?)\\\]/#) { "\n" + convertMath(String($0.1)) + "\n" }
        result = result.replacing(#/\\\(([\s\S]+?)\\\)/#) { convertMath(String($0.1)) }
        result = result.replacing(#/\$([^\$\n]+?)\$/#) { convertMath(String($0.1)) }
        return result
    }

    /// 数式の中身（区切り記号なし）を Unicode テキストに変換する
    static func convertMath(_ latex: String) -> String {
        let chars = Array(latex)
        var index = 0
        let output = parse(chars, &index, until: nil)
        // 連続した空白を 1 つにまとめる
        return output
            .replacing(#/[ \t]{2,}/#) { _ in " " }
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Parser

    /// untilの文字が来るまで（または末尾まで）を変換する
    private static func parse(_ chars: [Character], _ i: inout Int, until stop: Character?) -> String {
        var out = ""
        while i < chars.count {
            let c = chars[i]
            if let stop, c == stop {
                i += 1
                return out
            }
            switch c {
            case "\\":
                out += parseCommand(chars, &i)
            case "^":
                i += 1
                out += script(readArgument(chars, &i), map: superscripts, fallbackPrefix: "^")
            case "_":
                i += 1
                out += script(readArgument(chars, &i), map: subscripts, fallbackPrefix: "_")
            case "{":
                i += 1
                out += parse(chars, &i, until: "}")
            case "}", "&":
                i += 1
            case "~":
                out += " "
                i += 1
            default:
                out.append(c)
                i += 1
            }
        }
        return out
    }

    /// \commandを 1 つ読んで変換する（i は \の位置）
    private static func parseCommand(_ chars: [Character], _ i: inout Int) -> String {
        i += 1 // skip "\"
        guard i < chars.count else { return "" }

        // 英字以外の 1 文字コマンド（\, \{ \% \\ など）
        guard chars[i].isLetter else {
            let c = chars[i]
            i += 1
            switch c {
            case ",", ";", ":", " ", ">": return " "
            case "!": return ""
            case "\\": return "\n"
            default: return String(c)
            }
        }

        var name = ""
        while i < chars.count, chars[i].isLetter {
            name.append(chars[i])
            i += 1
        }

        switch name {
        case "text", "textrm", "mbox", "mathrm", "textit", "textbf", "mathbf", "mathit",
             "mathsf", "mathtt", "operatorname", "boldsymbol", "bm", "mathcal", "mathbb":
            // \text{...} の中身は数式としてではなくそのまま扱う
            if name.hasPrefix("text") || name == "mbox" {
                return readRawGroup(chars, &i)
            }
            return readArgument(chars, &i)
        case "frac", "dfrac", "tfrac":
            let numerator = readArgument(chars, &i)
            let denominator = readArgument(chars, &i)
            return wrap(numerator) + "/" + wrap(denominator)
        case "sqrt":
            var degree = ""
            skipSpaces(chars, &i)
            if i < chars.count, chars[i] == "[" {
                i += 1
                degree = parse(chars, &i, until: "]")
            }
            let radicand = readArgument(chars, &i)
            let root = switch degree {
            case "3": "∛"
            case "4": "∜"
            case "": "√"
            default: script(degree, map: superscripts, fallbackPrefix: "") + "√"
            }
            return root + wrap(radicand)
        case "left", "right", "big", "Big", "bigg", "Bigg", "displaystyle", "textstyle":
            // サイズ指定は無視。\left. のような空区切りも消す
            if i < chars.count, chars[i] == "." { i += 1 }
            return ""
        case "quad": return "  "
        case "qquad": return "    "
        default:
            guard let symbol = symbols[name] else { return name }
            // LaTeX ではコマンド直後の空白は無視される（\Delta S → ΔS）。
            // ギリシャ文字などの直後に英字が続くときだけ詰める
            if symbol.count == 1, symbol.first?.isLetter == true {
                var j = i
                skipSpaces(chars, &j)
                if j < chars.count, chars[j].isLetter { i = j }
            }
            return symbol
        }
    }

    /// {...}・\command・1 文字のいずれかを引数として読み、変換して返す
    private static func readArgument(_ chars: [Character], _ i: inout Int) -> String {
        skipSpaces(chars, &i)
        guard i < chars.count else { return "" }
        switch chars[i] {
        case "{":
            i += 1
            return parse(chars, &i, until: "}")
        case "\\":
            return parseCommand(chars, &i)
        default:
            let c = chars[i]
            i += 1
            return String(c)
        }
    }

    /// {...}の中身を変換せずにそのまま返す（\text 用）
    private static func readRawGroup(_ chars: [Character], _ i: inout Int) -> String {
        skipSpaces(chars, &i)
        guard i < chars.count, chars[i] == "{" else { return "" }
        i += 1
        var depth = 1
        var out = ""
        while i < chars.count {
            let c = chars[i]
            i += 1
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 { break }
            }
            if c == "\\", i < chars.count, "{}%$&#_".contains(chars[i]) {
                out.append(chars[i])
                i += 1
                continue
            }
            out.append(c)
        }
        return out
    }

    private static func skipSpaces(_ chars: [Character], _ i: inout Int) {
        while i < chars.count, chars[i] == " " { i += 1 }
    }

    /// 複数文字の項を分数・根号で使うときは括弧で囲む
    private static func wrap(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        let needsParens = trimmed.count > 1 && !trimmed.allSatisfy(\.isNumber)
        return needsParens ? "(\(trimmed))" : trimmed
    }

    /// 上付き・下付き文字に変換。変換できない文字があれば ^(...) 形式にする
    private static func script(_ s: String, map: [Character: Character], fallbackPrefix: String) -> String {
        if s == "∘" || s == "\\circ" { return "°" }   // ^\circ → 度
        if s == "′" { return "′" }                     // ^\prime
        let mapped = s.compactMap { map[$0] }
        if mapped.count == s.count, !s.isEmpty {
            return String(mapped)
        }
        return s.count == 1 ? fallbackPrefix + s : fallbackPrefix + "(" + s + ")"
    }

    // MARK: - Tables

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ", "f": "ᶠ", "g": "ᵍ", "h": "ʰ", "i": "ⁱ",
        "j": "ʲ", "k": "ᵏ", "l": "ˡ", "m": "ᵐ", "n": "ⁿ", "o": "ᵒ", "p": "ᵖ", "r": "ʳ", "s": "ˢ",
        "t": "ᵗ", "u": "ᵘ", "v": "ᵛ", "w": "ʷ", "x": "ˣ", "y": "ʸ", "z": "ᶻ",
        "T": "ᵀ", "*": "*", "′": "′"
    ]

    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎",
        "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ", "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ",
        "o": "ₒ", "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ", "v": "ᵥ", "x": "ₓ"
    ]

    private static let symbols: [String: String] = [
        // 演算子・関係
        "times": "×", "cdot": "·", "div": "÷", "pm": "±", "mp": "∓", "ast": "∗",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠",
        "approx": "≈", "simeq": "≃", "sim": "∼", "equiv": "≡", "propto": "∝",
        "ll": "≪", "gg": "≫", "lt": "<", "gt": ">",
        // 矢印
        "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔",
        "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔", "iff": "⇔", "implies": "⇒",
        "mapsto": "↦", "uparrow": "↑", "downarrow": "↓",
        // 大型演算子・解析
        "sum": "∑", "prod": "∏", "int": "∫", "iint": "∬", "oint": "∮",
        "partial": "∂", "nabla": "∇", "infty": "∞", "lim": "lim",
        "sin": "sin", "cos": "cos", "tan": "tan", "log": "log", "ln": "ln", "exp": "exp",
        "max": "max", "min": "min",
        // 集合・論理
        "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "supset": "⊃",
        "cup": "∪", "cap": "∩", "emptyset": "∅", "varnothing": "∅",
        "forall": "∀", "exists": "∃", "neg": "¬", "land": "∧", "lor": "∨",
        "mathbb": "", "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ",
        // 記号
        "circ": "∘", "degree": "°", "prime": "′", "angle": "∠", "perp": "⊥", "parallel": "∥",
        "triangle": "△", "therefore": "∴", "because": "∵",
        "ldots": "…", "cdots": "⋯", "dots": "…", "vdots": "⋮",
        "hbar": "ℏ", "ell": "ℓ", "langle": "⟨", "rangle": "⟩",
        "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
        "vert": "|", "mid": "|", "lvert": "|", "rvert": "|", "|": "‖",
        "percent": "%",
        // ギリシャ文字（小文字）
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ",
        "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        // ギリシャ文字（大文字）
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω"
    ]
}

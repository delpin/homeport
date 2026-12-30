import Foundation

/// Одна команда из строки оболочки: слова без кавычек, переменные перед ней и папка, в которой она выполнится.
struct ShellStep: Equatable {
    var words: [String]
    var env: [String: String] = [:]
    /// nil — папку по тексту не узнать, например после `cd $DIR`.
    var folder: String?
    var name: String { words.first.map { ($0 as NSString).lastPathComponent } ?? "" }
}

/// Разбирает строку настолько, чтобы отличить запуск программы от упоминания в кавычках. Ничего не выполняет.
enum ShellText {
    private enum Token: Equatable { case word(String), op(String) }

    static func steps(_ text: String, in folder: String?, depth: Int = 0) -> [ShellStep] {
        guard depth < 4 else { return [] }
        var nested: [String] = []
        var out: [ShellStep] = []
        var here = folder
        var outer: [String?] = []
        var words: [String] = []

        func finish() {
            defer { words = [] }
            guard let step = clean(words, folder: here) else { return }
            if step.name == "cd" || step.name == "pushd" {
                here = step.words.dropFirst().first { !$0.hasPrefix("-") }.flatMap { path($0, in: here) }
            } else if let inner = script(of: step) {
                out += steps(inner, in: step.folder, depth: depth + 1)
            } else {
                out.append(step)
            }
        }
        for token in tokens(text, nested: &nested) {
            switch token {
            case .word(let word): words.append(word)
            case .op("("): finish(); outer.append(here)
            case .op(")"): finish(); if let back = outer.popLast() { here = back }
            case .op: finish()
            }
        }
        finish()
        return nested.flatMap { steps($0, in: folder, depth: depth + 1) } + out
    }

    /// Абсолютный путь; nil, если в нём переменная.
    static func path(_ text: String, in folder: String?) -> String? {
        if text.contains("$") || text.contains("`") { return nil }
        let full = (text as NSString).expandingTildeInPath
        if full.hasPrefix("/") { return (full as NSString).standardizingPath }
        return folder.map { (($0 as NSString).appendingPathComponent(full) as NSString).standardizingPath }
    }

    /// `bash -lc '…'` и `eval '…'` — это тоже команды.
    private static func script(of step: ShellStep) -> String? {
        if step.name == "eval" { return step.words.dropFirst().joined(separator: " ") }
        guard ["sh", "bash", "zsh"].contains(step.name),
              let flag = step.words.firstIndex(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.hasSuffix("c") }),
              flag + 1 < step.words.count else { return nil }
        return step.words[flag + 1]
    }

    /// Убирает ключевые слова, переменные и обёртки вроде nohup: остаётся сама программа.
    private static func clean(_ source: [String], folder: String?) -> ShellStep? {
        var words = source[...]
        var env: [String: String] = [:]
        func takeOptions(withValue: Set<String> = []) {
            while let next = words.first, next.hasPrefix("-") {
                words.removeFirst()
                if withValue.contains(next) { _ = words.popFirst() }
            }
        }
        while let word = words.first {
            if let equals = word.firstIndex(of: "="), word[..<equals].range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil {
                env[String(word[..<equals])] = String(word[word.index(after: equals)...])
                words.removeFirst()
                continue
            }
            switch (word as NSString).lastPathComponent {
            case "if", "then", "else", "elif", "do", "while", "until", "!", "{", "nohup", "exec", "command", "setsid", "time", "builtin":
                words.removeFirst(); takeOptions()
            case "env": words.removeFirst(); takeOptions(withValue: ["-u"])
            case "sudo": words.removeFirst(); takeOptions(withValue: ["-u", "-g"])
            case "nice": words.removeFirst(); takeOptions(withValue: ["-n"])
            case "caffeinate": words.removeFirst(); takeOptions(withValue: ["-t", "-w"])
            case "stdbuf": words.removeFirst(); takeOptions(withValue: ["-i", "-o", "-e"])
            case "timeout", "gtimeout": words.removeFirst(); takeOptions(withValue: ["-s", "-k"]); _ = words.popFirst()
            default: return ShellStep(words: Array(words), env: env, folder: folder)
            }
        }
        return nil
    }

    private static func tokens(_ text: String, nested: inout [String]) -> [Token] {
        let chars = Array(text)
        var out: [Token] = []
        var word = "", inWord = false
        var heredocs: [String] = []
        var i = 0
        func peek(_ offset: Int = 1) -> Character? { i + offset < chars.count ? chars[i + offset] : nil }
        func flush() { if inWord { out.append(.word(word)) }; word = ""; inWord = false }
        /// Содержимое скобок с учётом вложенных; i встаёт за закрывающую.
        func bracketed() -> String {
            var depth = 1, inner = ""
            while i < chars.count {
                if chars[i] == "(" { depth += 1 } else if chars[i] == ")" { depth -= 1 }
                i += 1
                if depth == 0 { break }
                inner.append(chars[i - 1])
            }
            return inner
        }
        func substitution() -> Bool {
            if chars[i] == "$", peek() == "(" {
                i += 2
                let inner = bracketed()
                nested.append(inner); word += "$(\(inner))"; inWord = true
                return true
            }
            if chars[i] == "`" {
                i += 1
                var inner = ""
                while i < chars.count, chars[i] != "`" { inner.append(chars[i]); i += 1 }
                i += 1
                nested.append(inner); word += "$(\(inner))"; inWord = true
                return true
            }
            return false
        }
        func skipBlanks() { while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 } }

        while i < chars.count {
            let c = chars[i]
            if substitution() { continue }
            switch c {
            case "\\":
                if let next = peek(), next != "\n" { word.append(next); inWord = true }
                i += 2
            case "'":
                inWord = true; i += 1
                while i < chars.count, chars[i] != "'" { word.append(chars[i]); i += 1 }
                i += 1
            case "\"":
                inWord = true; i += 1
                while i < chars.count, chars[i] != "\"" {
                    if chars[i] == "\\", let next = peek() { word.append(next); i += 2; continue }
                    if substitution() { continue }
                    word.append(chars[i]); i += 1
                }
                i += 1
            case " ", "\t": flush(); i += 1
            case "#" where !inWord:
                while i < chars.count, chars[i] != "\n" { i += 1 }
            case "\n", "\r\n":
                flush(); out.append(.op("\n")); i += 1
                for end in heredocs { // текст до метки — данные, а не команды
                    while i < chars.count {
                        var line = ""
                        while i < chars.count, !chars[i].isNewline { line.append(chars[i]); i += 1 }
                        i += 1
                        if line.drop(while: { $0 == "\t" }) == end { break }
                    }
                }
                heredocs = []
            case ">", "<":
                if word.allSatisfy(\.isNumber) { word = ""; inWord = false } // номер потока: 2>
                flush()
                if peek() == "(" { // <(команда)
                    i += 2
                    nested.append(bracketed())
                    continue
                }
                let isHeredoc = c == "<" && peek() == "<" && peek(2) != "<"
                while i < chars.count, "<>&|-".contains(chars[i]) { i += 1 }
                skipBlanks()
                var target = ""
                while i < chars.count, !" \t;|&()<>".contains(chars[i]), !chars[i].isNewline {
                    if !"'\"\\".contains(chars[i]) { target.append(chars[i]) }
                    i += 1
                }
                if isHeredoc, !target.isEmpty { heredocs.append(target) }
            case "&" where peek() == ">": flush(); i += 1 // &> разберёт следующий шаг
            case ";", "|", "&", "(", ")": flush(); out.append(.op(String(c))); i += 1
            default: word.append(c); inWord = true; i += 1
            }
        }
        flush()
        return out
    }
}

import Foundation

/// Local, deterministic cleanup of the spoken portion only. No translation or rewriting prompt.
enum DictationText {
    private static let protected = try! NSRegularExpression(
        pattern: #"“[^”]*”|「[^」]*」|『[^』]*』|"[^"]*"|[a-zA-Z]+://[^\s，。！？]+|[a-zA-Z0-9_.+-]+@[a-zA-Z0-9_.-]+\.[a-zA-Z]+"#)

    static let defaultASRContext = "流式识别, 流式语音输入, 源码, 业务逻辑, 返回值, 剪贴板, SubPulse, GitHub, OpenAI, API, ADB, Swift, MLX"

    private static let clausePattern = try! NSRegularExpression(
        pattern: #"[^。！？；，,!?;\n”」』》]+[。！？；，,!?;\n”」』》]*|[。！？；，,!?;\n”」』》]+"#)

    private static func splitClauses(_ text: String) -> [String] {
        let ns = text as NSString
        return clausePattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
    }

    static func canCorrect(_ text: String) -> Bool {
        guard text.count >= 2, text.range(of: #"[一-鿿]"#, options: .regularExpression) != nil else {
            return false
        }
        if text.count <= 90 { return true }
        return splitClauses(text).contains { clause in
            (2...90).contains(clause.count) && clause.range(of: #"[一-鿿]"#, options: .regularExpression) != nil
        }
    }

    private static func validateClause(_ candidate: String, for text: String) -> String {
        guard candidate != text, text.count == candidate.count, text.count <= 90 else { return text }
        let protectedChars = "零一二三四五六七八九十百千万亿两〇不没别无非未勿"
        var first: Int?
        for (i, pair) in zip(text, candidate).enumerated() where pair.0 != pair.1 {
            if first == nil { first = i }
            guard let first, i - first <= 1 else { return text }
            for c in [pair.0, pair.1] {
                guard c.unicodeScalars.count == 1, let u = c.unicodeScalars.first,
                      (0x4e00...0x9fff).contains(u.value), !protectedChars.contains(c) else { return text }
            }
        }
        return candidate
    }

    // Treat a worker response as bounded per-clause edits, never as an arbitrary replacement.
    static func validated(_ candidate: String?, for text: String) -> String {
        guard let candidate, candidate != text, text.count == candidate.count else { return text }
        if text.count <= 90 {
            return validateClause(candidate, for: text)
        }
        let origClauses = splitClauses(text)
        guard origClauses.count > 1 else { return text }
        var idx = candidate.startIndex
        var out = ""
        for orig in origClauses {
            guard let end = candidate.index(idx, offsetBy: orig.count, limitedBy: candidate.endIndex) else {
                return text
            }
            let cand = String(candidate[idx..<end])
            out += validateClause(cand, for: orig)
            idx = end
        }
        return idx == candidate.endIndex ? out : text
    }

    static func technicalSpacing(_ text: String) -> String {
        guard text.contains("Git Hub") || text.contains("Open AI"),
              text.range(of: #"保持|不改|别改|不要|空格|原样|两个|分开|字段|引号|我说|名称|文件|变量|命令|字母|https?://|@|[“”「」_"]"#,
                         options: .regularExpression) == nil else { return text }
        var result = text
        if text.range(of: "仓库|代码|项目|推到|提交|README", options: .regularExpression) != nil {
            result = result.replacingOccurrences(of: #"(?<![A-Za-z0-9])Git Hub(?![A-Za-z0-9])"#,
                                                 with: "GitHub", options: .regularExpression)
        }
        if text.range(of: "模型|接口|API", options: .regularExpression) != nil {
            result = result.replacingOccurrences(of: #"(?<![A-Za-z0-9])Open AI(?![A-Za-z0-9])"#,
                                                 with: "OpenAI", options: .regularExpression)
        }
        return result
    }

    static func prepare(_ raw: String, numbers: Bool, fillers: Bool, plain: Bool = false) -> String {
        guard numbers || fillers else { return raw }
        let source = raw as NSString
        var offset = 0, result = ""
        func clean(_ span: String) -> String {
            var text = span
            if fillers {
                // Only isolated hesitations followed by more speech. Keep responses like “嗯。”
                text = text.replacingOccurrences(
                    of: #"(^|[，,。！？；\s])(?:[嗯呃额]+[，,、\s]+|那个[，,、\s]+(?=那个[，,、\s]+))+(?=[\p{L}\p{N}])"#,
                    with: "$1", options: .regularExpression)
                // Consume the whole run in one match. Adjacent fillers share a boundary.
                text = text.replacingOccurrences(
                    of: #"(^|[，,。！；\s])(?:[呃额]+[。.‥…]+\s*)+(?=[\p{L}\p{N}])"#,
                    with: "$1", options: .regularExpression)
                text = text.replacingOccurrences(
                    of: #"(^|[，,。！？；\s])那个[，,、\s]+(?=我|你|咱们|请|能不能|可以|麻烦)"#,
                    with: "$1", options: .regularExpression)
            }
            return numbers ? formatNumbers(text, plain: plain) : text
        }
        for match in protected.matches(in: raw, range: NSRange(location: 0, length: source.length)) {
            result += clean(source.substring(with: NSRange(location: offset, length: match.range.location - offset)))
            result += source.substring(with: match.range)
            offset = NSMaxRange(match.range)
        }
        return result + clean(source.substring(from: offset))
    }

    private static let numerals = "零〇一二两三四五六七八九十百千万亿"
    private static let numberPattern: NSRegularExpression = {
        let n = "[\(numerals)]{1,20}"
        let d = "[零〇一二三四五六七八九]"
        let date = "(?:\(d){4}年)?\(n)月\(n)[日号]|\(d){4}年"
        let time = "\(n)点(?:半|[一三]刻|\(n)分(?!钟))"
        let amount = "(?:百分之)?\(n)(?:点\(d)+)?"
        return try! NSRegularExpression(pattern: "(?<![0-9\(numerals)])(?:\(date)|\(time)|\(amount))(?![\(numerals)])")
    }()

    private static func digits(_ s: Substring) -> String? {
        var result = ""
        for c in s {
            guard let n = c.wholeNumberValue, (0...9).contains(n) else { return nil }
            result.append(String(n))
        }
        return result.isEmpty ? nil : result
    }

    private static func formatNumbers(_ raw: String, plain: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.numberStyle = .spellOut
        func normalize(_ s: String) -> String {
            s.replacingOccurrences(of: "两", with: "二").replacingOccurrences(of: "〇", with: "零")
        }
        func integer(_ s: Substring) -> String? {
            if s.count == 1 && s != "十" { return digits(s) ?? (s == "两" ? "2" : nil) }
            let input = normalize(String(s))
            // Reject ambiguous spoken shortcuts such as 一千二 rather than guessing 1002.
            guard let n = formatter.number(from: input), let check = formatter.string(from: n),
                  normalize(check) == input else { return nil }
            return n.stringValue
        }
        func convert(_ token: Substring, left: Substring, right: Substring) -> String? {
            if token.contains("年") || token.contains("月") {
                var rest = token, result = ""
                if let i = rest.firstIndex(of: "年") {
                    guard let year = digits(rest[..<i]) else { return nil }
                    result = year + "年"
                    rest = rest[rest.index(after: i)...]
                }
                if rest.isEmpty { return result }
                guard let i = rest.firstIndex(of: "月"), let m = integer(rest[..<i]),
                      let d = integer(rest[rest.index(after: i)...].dropLast()),
                      (1...12).contains(Int(m) ?? 0), (1...31).contains(Int(d) ?? 0) else { return nil }
                return result + m + "月" + d + String(rest.suffix(1))
            }
            let percent = token.hasPrefix("百分之")
            let body = percent ? token.dropFirst(3) : token
            let parts = body.split(separator: "点")
            guard let first = parts.first else { return nil }
            let prefix = String(left.suffix(6))
            let suffix = String(right.prefix(5))
            if parts.count == 2 && (body.hasSuffix("半") || body.hasSuffix("分") || body.hasSuffix("刻")) {
                let minutes = parts[1].dropLast()
                let special = ["半":30, "一刻":15, "三刻":45]
                guard let h = Int(integer(first) ?? ""), (0...23).contains(h),
                      let m = special[String(parts[1])] ?? Int(integer(minutes) ?? digits(minutes) ?? ""),
                      (0...59).contains(m) else { return nil }
                return "\(h):" + String(format: "%02d", m)
            }
            if ["星期","礼拜","周","农历","正月"].contains(where: prefix.hasSuffix) { return nil }
            if ["几","来","多","左右"].contains(where: suffix.hasPrefix) && first.count < 2 { return nil }
            if first.count >= 3, let sequence = digits(first),
               ["电话","号码","尾号","编号","验证码","邮编","工号","房间号"].contains(where: prefix.hasSuffix) {
                return sequence
            }
            guard var value = integer(first) else { return nil }
            if parts.count == 2 {
                if plain, token == "一点一", suffix.hasPrefix("点") || suffix.hasPrefix("滴") || suffix.hasPrefix("下") {
                    return nil
                }
                guard !suffix.hasPrefix("刻"), !suffix.hasPrefix("分钟"),
                      let decimals = digits(parts[1]) else { return nil }
                value += "." + decimals
            }
            if percent { return value + "%" }
            if prefix.hasSuffix("第") && first.count == 1 { return nil }
            if first.count == 1 && ["两","一"].contains(String(first)) && ["个人","个","次","份"].contains(where: suffix.hasPrefix) { return nil }
            let measured = ["元","块钱","万元","美元","人民币","公里","米","公斤","千克","分钟","小时","秒","岁","毫升","个","次","台","件","份","张","页","人","点钟","折","毫秒","号","天"].contains(where: suffix.hasPrefix)
            let explicit = ["金额","预算","价格","共计","合计","一共","总共","等于","数量","收入","支出"].contains(where: prefix.hasSuffix)
            let bare = left.trimmingCharacters(in: .whitespaces).isEmpty &&
                right.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty
            if !measured && !explicit && !bare && parts.count == 1 { return nil }
            if first.count == 1 && parts.count == 1 && !explicit && (first == "一" || first == "两") &&
                !["元","美元","分钟","小时","秒","岁","点钟"].contains(where: suffix.hasPrefix) { return nil }
            return value
        }

        var result = "", last = raw.startIndex
        for match in numberPattern.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
            guard let r = Range(match.range, in: raw),
                  let converted = convert(raw[r], left: raw[..<r.lowerBound], right: raw[r.upperBound...]) else { continue }
            result += raw[last..<r.lowerBound] + converted
            last = r.upperBound
        }
        return result + raw[last...]
    }
}

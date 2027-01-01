// Generate at build time with macOS Foundation. No dictionaries or network at runtime.
import Foundation

let simplify = StringTransform("Traditional-Simplified")
for code in 0x4E00...0x9FFF {
    let char = String(UnicodeScalar(code)!)
    guard let latin = char.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false),
          latin != char, !latin.isEmpty else { continue }
    let variant = char.applyingTransform(simplify, reverse: false) != char
    print(char, latin, variant ? 1 : 0)
}

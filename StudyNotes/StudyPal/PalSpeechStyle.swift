import Foundation

/// Speech-only rendering. The original formula remains in notes and chat.
enum PalSpeechStyle {
    static let preferenceKey = "studyPal.preferPersian"
    static var prefersPersian: Bool { UserDefaults.standard.bool(forKey: preferenceKey) }
    static let readPersian = "متن زیر رو عیناً یک بار به فارسی خودمونی با لهجه‌ی تهران بخون. بین جمله‌ها مکث کوتاه داشته باش."

    static let persian = """
        متن فارسی رو مثل یه معلم صمیمی، با فارسی محاوره‌ای ایران و لهجه‌ی طبیعی تهران بخون. لحن گرم و آروم باشه، انگار کنار شاگردت نشستی. بین جمله‌ها یه مکث کوتاه کن. واژه‌های تخصصی انگلیسی رو انگلیسی تلفظ کن و بلافاصله برگرد به همون لحن فارسی. عددها و واحدها رو فارسی بخون. «تی به توان دو» و «متر بر مجذور ثانیه» نمونه‌ی تلفظن. فقط متن داده‌شده رو یک بار بخون. چیزی بهش اضافه نکن، چیزی ازش کم نکن و به سؤال‌ها جواب نده.
        """
    static let live = """
        When the supplied answer is in Persian, follow these pronunciation instructions even where it contains Latin letters or scientific terminology.
        \(persian)
        """
    static let tutor = """
        Match the student's requested language, including when the page is in another language. In Persian use natural conversational Iranian Persian for speech. Write the spoken sentence first in each teach step. Keep notation in ink, and say the mathematical meaning, including signs, exponents, fractions and units, in words.
        برای توضیح فارسی، با لحن طبیعی و خودمونی تهران حرف بزن. جمله‌ها کوتاه و به هم پیوسته باشن. مثلاً بگو «چون توپ رو رها کردیم، سرعت اولیه‌ش صفره.» به جای خوندن علامت‌ها، توی بخش گفتاری بگو «بیست می‌شه پنج ضرب در تی به توان دو». روی کاغذ خود فرمول رو بنویس. اصطلاح انگلیسی کتاب رو اگر لازمه حفظ کن.
        """

    static func isPersian(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
        let count = letters.filter { (0x0600...0x06ff).contains($0.value) || (0xfb50...0xfdff).contains($0.value) }.count
        return count > 0 && (count * 2 > letters.count || (count >= 4 && count * 4 >= letters.count))
    }

    static func spoken(_ text: String) -> String {
        guard isPersian(text) else { return text }
        var s = text
        func replace(_ pattern: String, _ value: String) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: value)
        }
        replace(#"(?<![A-Za-z])m/s(?:²|\^2)(?![A-Za-z0-9])"#, " متر بر مجذور ثانیه ")
        replace(#"(?<![A-Za-z])m/s(?![A-Za-z0-9^])"#, " متر بر ثانیه ")
        replace(#"(?<=[0-9۰-۹])\s*kg\b"#, " کیلوگرم")
        replace(#"(?<=[0-9۰-۹])\s*m\b"#, " متر")
        replace(#"(?<=[0-9۰-۹])\s*s\b"#, " ثانیه")
        replace(#"(?<![a-zA-Z])t(?=²|\^2\b)"#, " تی")
        replace(#"(?<![a-zA-Z])x(?=²|\^2\b)"#, " ایکس")
        replace(#"²|\^2\b"#, " به توان دو ")
        replace(#"³|\^3\b"#, " به توان سه ")
        replace("×", " ضرب در ")
        replace("÷", " تقسیم بر ")
        replace("=", " مساویِ ")
        replace(#"([0-9۰-۹a-zA-Z²³)])\s*[-−]\s*(?=[0-9۰-۹])"#, "$1 منهای ")
        replace(#"[-−](?=\s*[0-9۰-۹])"#, " منفی ")
        replace("−", " منهای ")
        replace(#"\s+"#, " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

import AlkuCore
import TDClient
import XCTest

final class LanguagesTests: XCTestCase {
    func testTellsLanguagesApart() {
        let texts = [
            "en": "The window opens and the menus are next", "ru": "Окно открывается, дальше будут меню", "uk": "Вікно відкривається, далі будуть меню",
            "be": "Акно адчыняецца, далей будуць меню ў праграме", "de": "Das Fenster ist offen und die Menüs sind noch nicht fertig",
            "fr": "La fenêtre est ouverte et les menus sont pour demain", "es": "La ventana está abierta pero los menús no están listos",
            "it": "La finestra è aperta ma il menu non è ancora pronto", "pl": "Okno jest otwarte, ale menu nie jest jeszcze gotowe",
            "tr": "Pencere açıldı ama menü daha hazır değil", "ja": "ウィンドウが開きました", "zh": "窗口已经打开了", "ko": "창이 열렸습니다",
            "ar": "النافذة مفتوحة الآن", "fa": "پنجره باز است و گزینه‌ها", "he": "החלון פתוח עכשיו", "el": "Το παράθυρο είναι ανοιχτό",
        ]
        for (code, text) in texts { XCTAssertEqual(Language.detect(text), code, text) }
        for unsure in ["", "OK", "12:30", "👍👍", "Telegram"] { XCTAssertNil(Language.detect(unsure), unsure) }
    }

    func testCodesAndNames() {
        XCTAssertEqual(Language.find("zh")?.key, "Translate.Language.Chinese_Simplified")
        XCTAssertEqual(Language.find("pt-BR")?.name, "Portuguese (Portugal, Brazil)")
        XCTAssertEqual(Language.normalize("nb"), "no")
        XCTAssertTrue(Language.same("zh", "zh-CN"))
        XCTAssertFalse(Language.same("ru", "uk"))
    }

    func testAMessageDrawnWithItsTranslationKeepsTheRest() {
        let caption: [String: Any] = ["@type": "formattedText", "text": "Sunset"]
        let message = HistoryMessage(TDObject("message", ["id": 1, "chat_id": 2, "content": ["@type": "messagePhoto", "caption": caption] as [String: Any]]))
        let shown = message.withText(TDObject("formattedText", ["text": "Закат"]))
        XCTAssertEqual(shown.text, "Закат")
        XCTAssertEqual(shown.caption, "Закат")
        XCTAssertEqual(shown.contentType, "messagePhoto")
        XCTAssertEqual(message.caption, "Sunset")
    }
}

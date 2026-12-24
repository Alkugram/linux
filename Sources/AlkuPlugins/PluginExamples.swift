import AlkuPluginKit

/// The examples of Settings ▸ AlkuGram ▸ Plugins, the Mac's alkuGramPluginExamples.
extension PluginManager {
    public var examples: [(title: String, source: String)] {
        [(said("Команды", "Commands"), #"""
            // @name Команды
            // @id commands
            // @version 1.0
            // @description .shrug, .calc 2+2, .upper текст, .rev текст в поле ввода
            // @author AlkuGram

            AlkuGram.onOutgoing(function (text) {
              if (text === ".shrug") return "¯\\_(ツ)_/¯";
              if (text.startsWith(".calc ")) {
                var expr = text.slice(6);
                if (!/^[0-9+\-*/(). ,%]+$/.test(expr)) return text;
                try { return expr + " = " + Function("return (" + expr + ")")(); } catch (e) { return text; }
              }
              if (text.startsWith(".upper ")) return text.slice(7).toUpperCase();
              if (text.startsWith(".rev ")) return text.slice(5).split("").reverse().join("");
              return text;
            });
            """#),
         (said("Ключевые слова", "Keywords"), #"""
            // @name Ключевые слова
            // @id keywords
            // @version 1.0
            // @description Уведомление, если во входящем есть «срочно»; пункт «Сколько символов»
            // @author AlkuGram

            var words = ["срочно", "urgent"];

            AlkuGram.onIncoming(function (m) {
              var text = (m.text || "").toLowerCase();
              for (var i = 0; i < words.length; i++) {
                if (text.indexOf(words[i]) !== -1) {
                  AlkuGram.notify("⚡️ " + (m.chatTitle || "Сообщение"), (m.fromName ? m.fromName + ": " : "") + m.text);
                  return;
                }
              }
            });

            AlkuGram.addMessageAction("Сколько символов", function (m) {
              var text = m.text || "";
              var words = text.trim() ? text.trim().split(/\s+/).length : 0;
              AlkuGram.toast(text.length + " символов, " + words + " слов");
            });
            """#)]
    }
}

// @name Помощник
// @id helper
// @version 1.2
// @description Подпись к сообщениям, повтор и перевод выбранного
// @author AlkuGram

AlkuGram.settings([
  { type: "header", text: "Подпись" },
  { type: "switch", key: "sign", text: "Подписывать сообщения", subtext: "Добавляет подпись к каждому тексту", default: true },
  { type: "input", key: "name", text: "Подпись", default: "— Алькурий" },
  { type: "selector", key: "place", text: "Где", items: ["В конце", "В начале"], default: 0 },
  { type: "divider", text: "Подпись видна всем в чате." },
  { type: "text", text: "Спросить имя", onClick: function () {
    AlkuGram.ui.prompt("Имя", "Как вас зовут?", "").then(function (v) { if (v) { AlkuGram.setSetting("name", "— " + v); AlkuGram.toast("Привет, " + v + "!"); } });
  } }
]);

AlkuGram.onOutgoing(function (text) {
  if (text === "slow") return new Promise(function () {});
  if (!AlkuGram.getSetting("sign", true)) return text;
  var name = AlkuGram.getSetting("name", "— Алькурий");
  return AlkuGram.getSetting("place", 0) === 1 ? name + "\n" + text : text + "\n" + name;
}, { timeout: 3000 });

AlkuGram.addMessageAction("Повторить", function (m) { AlkuGram.sendMessage(m.chatId, m.text, m.id); });
AlkuGram.addMessageAction("Узнать погоду", function () {
  fetch("https://weather.invalid/now").then(function (r) { return r.text(); }).then(AlkuGram.toast, function (e) { AlkuGram.toast(e.message); });
});

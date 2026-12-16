(function (global) {
  "use strict";
  if (global.__GALNEXUS_BRIDGE_INSTALLED__) {
    return;
  }
  global.__GALNEXUS_BRIDGE_INSTALLED__ = true;

  var boot = global.__GALNEXUS_BOOT__ || {};
  var textHookEnabled = Boolean(boot.textHookEnabled);
  var lsMirror = {};
  var idbMirror = (boot.indexedDBSnapshot && typeof boot.indexedDBSnapshot === "object")
    ? boot.indexedDBSnapshot
    : {};

  function postNative(payload) {
    try {
      if (
        global.webkit &&
        global.webkit.messageHandlers &&
        global.webkit.messageHandlers.galnexus
      ) {
        global.webkit.messageHandlers.galnexus.postMessage(payload);
      }
    } catch (_) {}
  }

  function sendBeaconStorage(op, extra) {
    try {
      var body = JSON.stringify(Object.assign({ op: op }, extra || {}));
      if (global.navigator && typeof global.navigator.sendBeacon === "function") {
        global.navigator.sendBeacon("/__galnexus__/api/storage", body);
      } else if (typeof global.XMLHttpRequest === "function") {
        var xhr = new global.XMLHttpRequest();
        xhr.open("POST", "/__galnexus__/api/storage", false);
        xhr.setRequestHeader("Content-Type", "application/json");
        xhr.send(body);
      }
    } catch (_) {}
  }

  /* ---- 1. Durable localStorage Mirror & Hydration ---- */
  function setupLocalStorageBridge() {
    if (!global.localStorage || !global.Storage) {
      return;
    }
    var proto = global.Storage.prototype;
    var origSetItem = proto.setItem;
    var origRemoveItem = proto.removeItem;
    var origClear = proto.clear;

    var initial = boot.localStorageSnapshot || {};
    var keys = Object.keys(initial);
    for (var i = 0; i < keys.length; i++) {
      var k = keys[i];
      var v = String(initial[k]);
      lsMirror[k] = v;
      try {
        origSetItem.call(global.localStorage, k, v);
      } catch (_) {}
    }

    proto.setItem = function (key, value) {
      var sKey = String(key);
      var sVal = String(value);
      origSetItem.call(this, sKey, sVal);
      if (this === global.localStorage) {
        lsMirror[sKey] = sVal;
        postNative({ type: "ls_set", key: sKey, value: sVal });
      }
    };

    proto.removeItem = function (key) {
      var sKey = String(key);
      origRemoveItem.call(this, sKey);
      if (this === global.localStorage) {
        delete lsMirror[sKey];
        postNative({ type: "ls_remove", key: sKey });
      }
    };

    proto.clear = function () {
      origClear.call(this);
      if (this === global.localStorage) {
        lsMirror = {};
        postNative({ type: "ls_clear" });
      }
    };
  }

  function flushAllLocalStorage() {
    if (!global.localStorage) return;
    var snapshot = {};
    try {
      for (var i = 0; i < global.localStorage.length; i++) {
        var k = global.localStorage.key(i);
        if (k !== null) {
          snapshot[k] = global.localStorage.getItem(k);
        }
      }
      lsMirror = snapshot;
      sendBeaconStorage("ls_replace_all", { items: snapshot });
    } catch (_) {}
  }

  /* ---- 2. IndexedDB Mirror & Hydration ---- */
  function setupIndexedDBBridge() {
    if (!global.indexedDB || !global.IDBObjectStore) {
      return;
    }
    var storeProto = global.IDBObjectStore.prototype;
    var origPut = storeProto.put;
    var origAdd = storeProto.add;
    var origDelete = storeProto.delete;
    var origClear = storeProto.clear;

    function recordIDBMutation(storeObj, op, keyArg, valueArg) {
      try {
        var dbName = (storeObj.transaction && storeObj.transaction.db && storeObj.transaction.db.name) || "default";
        var storeName = storeObj.name || "default";
        var resolvedKey = keyArg;
        if (resolvedKey === undefined && valueArg && storeObj.keyPath && typeof storeObj.keyPath === "string") {
          resolvedKey = valueArg[storeObj.keyPath];
        }
        if (op === "clear") {
          if (idbMirror[dbName]) {
            idbMirror[dbName][storeName] = {};
          }
          postNative({ type: "idb_clear", db: dbName, store: storeName });
        } else if (op === "delete" && resolvedKey !== undefined) {
          var delKey = String(resolvedKey);
          if (idbMirror[dbName] && idbMirror[dbName][storeName]) {
            delete idbMirror[dbName][storeName][delKey];
          }
          postNative({ type: "idb_delete", db: dbName, store: storeName, key: delKey });
        } else if ((op === "put" || op === "add") && resolvedKey !== undefined) {
          var putKey = String(resolvedKey);
          if (!idbMirror[dbName]) idbMirror[dbName] = {};
          if (!idbMirror[dbName][storeName]) idbMirror[dbName][storeName] = {};
          idbMirror[dbName][storeName][putKey] = valueArg;
          postNative({ type: "idb_put", db: dbName, store: storeName, key: putKey, value: valueArg });
        }
      } catch (_) {}
    }

    storeProto.put = function (value, key) {
      var req = origPut.apply(this, arguments);
      recordIDBMutation(this, "put", key, value);
      return req;
    };

    storeProto.add = function (value, key) {
      var req = origAdd.apply(this, arguments);
      recordIDBMutation(this, "add", key, value);
      return req;
    };

    storeProto.delete = function (key) {
      var req = origDelete.apply(this, arguments);
      recordIDBMutation(this, "delete", key, undefined);
      return req;
    };

    storeProto.clear = function () {
      var req = origClear.apply(this, arguments);
      recordIDBMutation(this, "clear", undefined, undefined);
      return req;
    };

    var origOpen = global.indexedDB.open.bind(global.indexedDB);
    global.indexedDB.open = function (name, version) {
      var req = origOpen.apply(global.indexedDB, arguments);
      var dbName = String(name || "default");
      req.addEventListener("success", function () {
        try {
          var db = req.result;
          var savedStores = idbMirror[dbName];
          if (!savedStores || !db || !db.objectStoreNames) return;
          var storeNames = [];
          for (var i = 0; i < db.objectStoreNames.length; i++) {
            var sName = db.objectStoreNames[i];
            if (savedStores[sName] && Object.keys(savedStores[sName]).length > 0) {
              storeNames.push(sName);
            }
          }
          if (storeNames.length === 0) return;
          var tx = db.transaction(storeNames, "readwrite");
          for (var j = 0; j < storeNames.length; j++) {
            var nameItem = storeNames[j];
            var st = tx.objectStore(nameItem);
            var entries = savedStores[nameItem];
            var eKeys = Object.keys(entries);
            for (var k = 0; k < eKeys.length; k++) {
              var entryKey = eKeys[k];
              if (st.keyPath) {
                origPut.call(st, entries[entryKey]);
              } else {
                origPut.call(st, entries[entryKey], entryKey);
              }
            }
          }
        } catch (_) {}
      });
      return req;
    };
  }

  /* ---- 3. iOS AudioContext Auto-Unlock ---- */
  var trackedAudioContexts = [];
  function setupAudioUnlock() {
    var AudioCtx = global.AudioContext || global.webkitAudioContext;
    if (typeof AudioCtx === "function" && !AudioCtx.__galnexusWrapped) {
      var OrigAudioCtx = AudioCtx;
      var WrappedAudioCtx = function () {
        var ctx = new OrigAudioCtx();
        trackedAudioContexts.push(ctx);
        return ctx;
      };
      WrappedAudioCtx.prototype = OrigAudioCtx.prototype;
      WrappedAudioCtx.__galnexusWrapped = true;
      if (global.AudioContext) global.AudioContext = WrappedAudioCtx;
      if (global.webkitAudioContext) global.webkitAudioContext = WrappedAudioCtx;
    }

    function resumeAllAudio() {
      for (var i = 0; i < trackedAudioContexts.length; i++) {
        var ctx = trackedAudioContexts[i];
        if (ctx && ctx.state === "suspended" && typeof ctx.resume === "function") {
          try {
            ctx.resume().catch(function () {});
          } catch (_) {}
        }
      }
      if (global.document) {
        var media = global.document.querySelectorAll("audio, video");
        for (var j = 0; j < media.length; j++) {
          if (media[j] && media[j].muted) {
            media[j].muted = false;
          }
        }
      }
    }

    global.__galnexusResumeAudio = resumeAllAudio;
    if (global.addEventListener) {
      ["touchstart", "pointerdown", "mousedown", "keydown"].forEach(function (evt) {
        global.addEventListener(evt, resumeAllAudio, { capture: true, passive: true });
      });
    }
  }

  /* ---- 4. CSS Style & Custom Font Injection ---- */
  function injectStyles() {
    if (!global.document || !global.document.documentElement) return;
    var styleId = "galnexus-injected-styles";
    if (global.document.getElementById(styleId)) return;
    var style = global.document.createElement("style");
    style.id = styleId;
    var css = [
      "html, body, canvas { -webkit-touch-callout: none !important; -webkit-user-select: none !important; user-select: none !important; }",
      "input, textarea { -webkit-user-select: text !important; user-select: text !important; }",
      boot.fontCSS || ""
    ].join("\n");
    style.textContent = css;
    (global.document.head || global.document.documentElement).appendChild(style);
  }

  /* ---- 5. Unified Action & Keyboard Dispatch ---- */
  function dispatchSyntheticKey(type, key, code, keyCode) {
    if (!global.document) return;
    var target = global.document.activeElement || global.document.body || global.document.documentElement || global;
    var EventCtor = global.KeyboardEvent || global.Event;
    if (!EventCtor) return;
    var ev = new EventCtor(type, {
      key: key,
      code: code,
      keyCode: keyCode,
      which: keyCode,
      bubbles: true,
      cancelable: true
    });
    if (ev.keyCode === undefined) {
      try {
        Object.defineProperty(ev, "keyCode", { value: keyCode });
        Object.defineProperty(ev, "which", { value: keyCode });
      } catch (_) {}
    }
    target.dispatchEvent(ev);
    if (global !== target && typeof global.dispatchEvent === "function") {
      global.dispatchEvent(ev);
    }
  }

  function forceSkipAllVideos() {
    var skipped = 0;
    if (!global.document) return skipped;
    var videos = global.document.querySelectorAll("video");
    for (var i = 0; i < videos.length; i++) {
      var v = videos[i];
      try {
        v.pause();
        if (typeof v.duration === "number" && isFinite(v.duration) && v.duration > 0) {
          v.currentTime = v.duration;
        }
        var EvCtor = global.Event;
        if (EvCtor) {
          v.dispatchEvent(new EvCtor("ended", { bubbles: true }));
        }
        skipped++;
      } catch (_) {}
    }
    dispatchSyntheticKey("keydown", "Escape", "Escape", 27);
    dispatchSyntheticKey("keyup", "Escape", "Escape", 27);
    return skipped;
  }

  global.__galnexusDispatchAction = function (action, payload) {
    switch (action) {
      case "confirm":
        dispatchSyntheticKey("keydown", "Enter", "Enter", 13);
        dispatchSyntheticKey("keyup", "Enter", "Enter", 13);
        return true;

      case "cancel":
        dispatchSyntheticKey("keydown", "Escape", "Escape", 27);
        dispatchSyntheticKey("keyup", "Escape", "Escape", 27);
        if (global.document && global.MouseEvent) {
          var target = global.document.querySelector("canvas") || global.document.body || global.document.documentElement;
          if (target) {
            target.dispatchEvent(new global.MouseEvent("contextmenu", { bubbles: true, cancelable: true, button: 2 }));
          }
        }
        return true;

      case "skip_hold_start":
        dispatchSyntheticKey("keydown", "Control", "ControlLeft", 17);
        return true;

      case "skip_hold_end":
        dispatchSyntheticKey("keyup", "Control", "ControlLeft", 17);
        return true;

      case "auto_toggle":
        dispatchSyntheticKey("keydown", "a", "KeyA", 65);
        dispatchSyntheticKey("keyup", "a", "KeyA", 65);
        return true;

      case "backlog":
        dispatchSyntheticKey("keydown", "PageUp", "PageUp", 33);
        dispatchSyntheticKey("keyup", "PageUp", "PageUp", 33);
        return true;

      case "hide_ui":
        dispatchSyntheticKey("keydown", " ", "Space", 32);
        dispatchSyntheticKey("keyup", " ", "Space", 32);
        return true;

      case "force_skip_video":
        return forceSkipAllVideos();

      case "key_down":
        if (payload) {
          dispatchSyntheticKey("keydown", payload.key || "", payload.code || "", payload.keyCode || 0);
        }
        return true;

      case "key_up":
        if (payload) {
          dispatchSyntheticKey("keyup", payload.key || "", payload.code || "", payload.keyCode || 0);
        }
        return true;

      case "flush_storage":
        flushAllLocalStorage();
        return true;

      default:
        return false;
    }
  };

  /* ---- 6. Dialogue Text Hook (MutationObserver) ---- */
  var lastHookSpeaker = "";
  var lastHookText = "";
  var hookTimer = null;

  function extractCurrentDialogue() {
    if (!global.document) return null;
    var speakerSelectors = [
      ".chara_name_area",
      ".TextBox_nameElement",
      "[data-component='character-name']",
      ".speaker"
    ];
    var textSelectors = [
      ".message_inner",
      ".TextBox_textElement",
      "[data-component='text-box'] p",
      "tw-passage",
      ".dialogue-text"
    ];

    var speaker = "";
    for (var i = 0; i < speakerSelectors.length; i++) {
      var sNode = global.document.querySelector(speakerSelectors[i]);
      if (sNode && sNode.textContent) {
        speaker = sNode.textContent.trim();
        if (speaker) break;
      }
    }

    var text = "";
    for (var j = 0; j < textSelectors.length; j++) {
      var tNode = global.document.querySelector(textSelectors[j]);
      if (tNode && tNode.textContent) {
        text = tNode.textContent.trim();
        if (text) break;
      }
    }
    return text ? { speaker: speaker, text: text } : null;
  }

  function setupTextHookObserver() {
    if (!textHookEnabled || !global.MutationObserver || !global.document) {
      return;
    }
    var target = global.document.body || global.document.documentElement;
    if (!target) return;
    var obs = new global.MutationObserver(function () {
      if (hookTimer) clearTimeout(hookTimer);
      hookTimer = setTimeout(function () {
        var found = extractCurrentDialogue();
        if (found && (found.text !== lastHookText || found.speaker !== lastHookSpeaker)) {
          lastHookSpeaker = found.speaker;
          lastHookText = found.text;
          postNative({ type: "text_hook", speaker: found.speaker, text: found.text });
        }
      }, 120);
    });
    obs.observe(target, { childList: true, subtree: true, characterData: true });
  }

  global.__galnexusSetTextHookEnabled = function (enabled) {
    textHookEnabled = Boolean(enabled);
    if (textHookEnabled) {
      setupTextHookObserver();
    }
  };

  /* ---- Bootstrap ---- */
  setupLocalStorageBridge();
  setupIndexedDBBridge();
  setupAudioUnlock();

  if (global.addEventListener) {
    global.addEventListener("pagehide", flushAllLocalStorage);
    global.addEventListener("visibilitychange", function () {
      if (global.document && global.document.visibilityState === "hidden") {
        flushAllLocalStorage();
      }
    });
  }

  if (global.document) {
    if (global.document.readyState === "loading") {
      global.document.addEventListener("DOMContentLoaded", function () {
        injectStyles();
        setupTextHookObserver();
      });
    } else {
      injectStyles();
      setupTextHookObserver();
    }
  }
})(typeof window !== "undefined" ? window : globalThis);

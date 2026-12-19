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

  /* ---- 3. iOS AudioContext Auto-Unlock & Master Gain Hook ---- */
  var trackedAudioContexts = [];
  function setupAudioUnlock() {
    var AudioCtx = global.AudioContext || global.webkitAudioContext;
    if (typeof AudioCtx === "function" && !AudioCtx.__galnexusWrapped) {
      var OrigAudioCtx = AudioCtx;
      var WrappedAudioCtx = function () {
        var ctx = new OrigAudioCtx();
        if (typeof ctx.createGain === "function" && ctx.destination) {
          try {
            var masterGain = ctx.createGain();
            masterGain.gain.value = masterMuted ? 0.0 : masterVolume;
            masterGain.connect(ctx.destination);
            ctx.__galnexusMasterGain = masterGain;
          } catch (_) {}
        }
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

      case "set_speed":
        var rate = (payload && typeof payload.speed === "number") ? payload.speed : 1.0;
        if (typeof global.__galnexusSetSpeed === "function") {
          global.__galnexusSetSpeed(rate);
        }
        return true;

      case "pause_toggle":
        var wantPaused = (payload && typeof payload.paused === "boolean") ? payload.paused : !isPaused;
        return setPausedState(wantPaused);

      case "set_volume":
        var vol = (payload && typeof payload.volume === "number") ? payload.volume : masterVolume;
        var muted = (payload && typeof payload.muted === "boolean") ? payload.muted : masterMuted;
        return applyMasterAudio(vol, muted);

      case "set_viewport":
        return applyViewportSettings(payload || {});

      case "set_color_filter":
        return applyColorFilter(payload || {});

      case "pointer_click":
        return dispatchNormalizedPointerClick(payload || {});

      case "eval_cheat":
        return evalCheatSnippet(payload && payload.code ? String(payload.code) : "");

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

  /* ---- 7. Tyranor-Grade NW.js / Node.js fs & path Shim + Inline Video ---- */
  function normalizeVirtualPath(inputPath) {
    var raw = String(inputPath || "").replace(/\\/g, "/");
    var isAbs = raw.charAt(0) === "/";
    var parts = raw.split("/");
    var stack = [];
    for (var i = 0; i < parts.length; i++) {
      var seg = parts[i];
      if (!seg || seg === ".") continue;
      if (seg === "..") {
        if (stack.length > 0) stack.pop();
      } else {
        stack.push(seg);
      }
    }
    var joined = stack.join("/");
    return isAbs ? ("/" + joined) : (joined || ".");
  }

  function toRelativeGamePath(inputPath) {
    var norm = normalizeVirtualPath(inputPath);
    if (norm.indexOf("/__galnexus_root__/") === 0) {
      return norm.slice("/__galnexus_root__/".length);
    }
    if (norm === "/__galnexus_root__") {
      return "";
    }
    return norm.charAt(0) === "/" ? norm.slice(1) : norm;
  }

  function syncFSRequest(op, payload) {
    try {
      if (typeof global.XMLHttpRequest !== "function") return null;
      var xhr = new global.XMLHttpRequest();
      xhr.open("POST", "/__galnexus__/api/fs", false);
      xhr.setRequestHeader("Content-Type", "application/json");
      xhr.send(JSON.stringify(Object.assign({ op: op }, payload || {})));
      if (xhr.status >= 200 && xhr.status < 300 && xhr.responseText) {
        return JSON.parse(xhr.responseText);
      }
    } catch (_) {}
    return null;
  }

  function setupNWJSShim() {
    var pathShim = {
      sep: "/",
      delimiter: ":",
      normalize: normalizeVirtualPath,
      join: function () {
        var parts = [];
        for (var i = 0; i < arguments.length; i++) {
          if (arguments[i] !== undefined && arguments[i] !== null && String(arguments[i]) !== "") {
            parts.push(String(arguments[i]));
          }
        }
        return normalizeVirtualPath(parts.join("/"));
      },
      resolve: function () {
        var base = "/__galnexus_root__";
        for (var i = 0; i < arguments.length; i++) {
          var p = String(arguments[i] || "");
          if (!p) continue;
          if (p.charAt(0) === "/") {
            base = p;
          } else {
            base = base + "/" + p;
          }
        }
        return normalizeVirtualPath(base);
      },
      dirname: function (p) {
        var n = normalizeVirtualPath(p);
        var idx = n.lastIndexOf("/");
        if (idx <= 0) return idx === 0 ? "/" : ".";
        return n.slice(0, idx);
      },
      basename: function (p, ext) {
        var n = normalizeVirtualPath(p);
        var idx = n.lastIndexOf("/");
        var base = idx >= 0 ? n.slice(idx + 1) : n;
        if (ext && base.slice(-ext.length) === ext) {
          base = base.slice(0, base.length - ext.length);
        }
        return base;
      },
      extname: function (p) {
        var base = pathShim.basename(p);
        var dot = base.lastIndexOf(".");
        return dot > 0 ? base.slice(dot) : "";
      }
    };

    var fsShim = {
      existsSync: function (targetPath) {
        var res = syncFSRequest("exists", { path: toRelativeGamePath(targetPath) });
        return Boolean(res && res.exists);
      },
      mkdirSync: function (targetPath) {
        syncFSRequest("mkdir", { path: toRelativeGamePath(targetPath) });
      },
      readdirSync: function (targetPath) {
        var res = syncFSRequest("readdir", { path: toRelativeGamePath(targetPath) });
        return (res && Array.isArray(res.entries)) ? res.entries : [];
      },
      statSync: function (targetPath) {
        var res = syncFSRequest("stat", { path: toRelativeGamePath(targetPath) });
        var isDir = Boolean(res && res.isDirectory);
        var sz = (res && typeof res.size === "number") ? res.size : 0;
        return {
          size: sz,
          isFile: function () { return !isDir; },
          isDirectory: function () { return isDir; }
        };
      },
      readFileSync: function (targetPath, options) {
        var enc = (typeof options === "string") ? options : (options && options.encoding) || "";
        var wantsUTF8 = enc.toLowerCase().indexOf("utf") >= 0;
        var res = syncFSRequest("readFile", {
          path: toRelativeGamePath(targetPath),
          encoding: wantsUTF8 ? "utf8" : "base64"
        });
        if (!res || !res.ok) {
          throw new Error("ENOENT: no such file or directory, open '" + targetPath + "'");
        }
        if (wantsUTF8) {
          return String(res.data || "");
        }
        if (typeof global.atob === "function") {
          var bin = global.atob(String(res.data || ""));
          var bytes = new Uint8Array(bin.length);
          for (var i = 0; i < bin.length; i++) {
            bytes[i] = bin.charCodeAt(i);
          }
          return bytes;
        }
        return String(res.data || "");
      },
      writeFileSync: function (targetPath, data, options) {
        var enc = (typeof options === "string") ? options : (options && options.encoding) || "";
        var payload = data;
        var mode = "utf8";
        if (payload && typeof payload !== "string" && typeof global.btoa === "function") {
          var arr = new Uint8Array(payload);
          var raw = "";
          for (var i = 0; i < arr.length; i++) {
            raw += String.fromCharCode(arr[i]);
          }
          payload = global.btoa(raw);
          mode = "base64";
        } else {
          payload = String(payload === undefined ? "" : payload);
          mode = (enc && enc.toLowerCase() === "base64") ? "base64" : "utf8";
        }
        var res = syncFSRequest("writeFile", {
          path: toRelativeGamePath(targetPath),
          data: payload,
          encoding: mode
        });
        if (!res || !res.ok) {
          throw new Error("EIO: failed writing '" + targetPath + "'");
        }
      },
      unlinkSync: function (targetPath) {
        syncFSRequest("unlink", { path: toRelativeGamePath(targetPath) });
      },
      rmdirSync: function (targetPath) {
        syncFSRequest("rmdir", { path: toRelativeGamePath(targetPath) });
      },
      rmSync: function (targetPath) {
        syncFSRequest("rmdir", { path: toRelativeGamePath(targetPath) });
      },
      renameSync: function (oldPath, newPath) {
        var res = syncFSRequest("rename", {
          path: toRelativeGamePath(oldPath),
          destPath: toRelativeGamePath(newPath)
        });
        if (!res || !res.ok) {
          throw new Error("EIO: failed renaming '" + oldPath + "' -> '" + newPath + "'");
        }
      },
      copyFileSync: function (srcPath, destPath) {
        var res = syncFSRequest("copyFile", {
          path: toRelativeGamePath(srcPath),
          destPath: toRelativeGamePath(destPath)
        });
        if (!res || !res.ok) {
          throw new Error("EIO: failed copying '" + srcPath + "' -> '" + destPath + "'");
        }
      },
      appendFileSync: function (targetPath, data, options) {
        var enc = (typeof options === "string") ? options : (options && options.encoding) || "";
        var payload = data;
        var mode = "utf8";
        if (payload && typeof payload !== "string" && typeof global.btoa === "function") {
          var arr = new Uint8Array(payload);
          var raw = "";
          for (var i = 0; i < arr.length; i++) {
            raw += String.fromCharCode(arr[i]);
          }
          payload = global.btoa(raw);
          mode = "base64";
        } else {
          payload = String(payload === undefined ? "" : payload);
          mode = (enc && enc.toLowerCase() === "base64") ? "base64" : "utf8";
        }
        var res = syncFSRequest("appendFile", {
          path: toRelativeGamePath(targetPath),
          data: payload,
          encoding: mode
        });
        if (!res || !res.ok) {
          throw new Error("EIO: failed appending '" + targetPath + "'");
        }
      }
    };

    if (!global.process) {
      global.process = {
        platform: "win32",
        versions: { node: "18.0.0", nw: "0.72.0" },
        mainModule: { filename: "/__galnexus_root__/index.html" },
        cwd: function () { return "/__galnexus_root__"; }
      };
    }
    if (!global.nw) {
      global.nw = {
        App: {
          dataPath: "/__galnexus_root__/save",
          argv: [],
          quit: function () { postNative({ type: "exit_requested" }); }
        },
        Window: {
          get: function () {
            return {
              enterFullscreen: function () {},
              leaveFullscreen: function () {},
              resizeTo: function () {},
              focus: function () {},
              close: function () {}
            };
          }
        }
      };
    }
    if (typeof global.require !== "function") {
      global.require = function (modName) {
        switch (String(modName)) {
          case "fs": return fsShim;
          case "path": return pathShim;
          case "nw.gui": return global.nw;
          default: return {};
        }
      };
    }
    global.__galnexusNWShim = { fs: fsShim, path: pathShim };
  }

  function enforceInlineVideos() {
    if (!global.document || typeof global.document.querySelectorAll !== "function") return;
    var enforce = function () {
      var vids = global.document.querySelectorAll("video");
      for (var i = 0; i < vids.length; i++) {
        var v = vids[i];
        if (v && typeof v.setAttribute === "function") {
          v.setAttribute("playsinline", "");
          v.setAttribute("webkit-playsinline", "");
        }
        if (v) v.playsInline = true;
      }
    };
    enforce();
    if (global.MutationObserver && global.document.documentElement) {
      var vo = new global.MutationObserver(enforce);
      vo.observe(global.document.documentElement, { childList: true, subtree: true });
    }
  }

  /* ---- 7.5. Emulation Speed Multiplier, Audio Gain, Pause & Display Filters ---- */
  var currentSpeedMultiplier = 1.0;
  var isPaused = false;
  var masterVolume = 1.0;
  var masterMuted = false;
  var pausedRAFQueue = [];
  var origSetTimeout = typeof global.setTimeout === "function" ? global.setTimeout.bind(global) : null;
  var origSetInterval = typeof global.setInterval === "function" ? global.setInterval.bind(global) : null;
  var origRAF = typeof global.requestAnimationFrame === "function" ? global.requestAnimationFrame.bind(global) : null;

  function applyMediaPlaybackRate() {
    if (!global.document || typeof global.document.querySelectorAll !== "function") return;
    var els = global.document.querySelectorAll("audio, video");
    for (var i = 0; i < els.length; i++) {
      try {
        els[i].playbackRate = currentSpeedMultiplier;
        els[i].volume = masterVolume;
        els[i].muted = masterMuted;
      } catch (_) {}
    }
  }

  function applyMasterAudio(vol, muted) {
    var clampedVol = Number(vol);
    if (!isFinite(clampedVol)) clampedVol = 1.0;
    masterVolume = Math.max(0.0, Math.min(1.0, clampedVol));
    masterMuted = Boolean(muted);
    var gainVal = masterMuted ? 0.0 : masterVolume;
    for (var k = 0; k < trackedAudioContexts.length; k++) {
      var actx = trackedAudioContexts[k];
      if (actx && actx.__galnexusMasterGain && actx.__galnexusMasterGain.gain) {
        try {
          actx.__galnexusMasterGain.gain.value = gainVal;
        } catch (_) {}
      }
    }
    if (global.document && typeof global.document.querySelectorAll === "function") {
      var els = global.document.querySelectorAll("audio, video");
      for (var i = 0; i < els.length; i++) {
        try {
          els[i].volume = masterVolume;
          els[i].muted = masterMuted;
        } catch (_) {}
      }
    }
    return { volume: masterVolume, muted: masterMuted };
  }

  function setPausedState(wantPaused) {
    isPaused = Boolean(wantPaused);
    if (global.document && typeof global.document.querySelectorAll === "function") {
      var els = global.document.querySelectorAll("audio, video");
      for (var i = 0; i < els.length; i++) {
        try {
          if (isPaused) {
            if (typeof els[i].pause === "function") els[i].pause();
          } else if (typeof els[i].play === "function") {
            var pr = els[i].play();
            if (pr && typeof pr.catch === "function") pr.catch(function () {});
          }
        } catch (_) {}
      }
    }
    for (var j = 0; j < trackedAudioContexts.length; j++) {
      var ctx = trackedAudioContexts[j];
      if (!ctx) continue;
      try {
        if (isPaused && typeof ctx.suspend === "function") {
          ctx.suspend().catch(function () {});
        } else if (!isPaused && typeof ctx.resume === "function") {
          ctx.resume().catch(function () {});
        }
      } catch (_) {}
    }
    if (!isPaused && origRAF && pausedRAFQueue.length > 0) {
      var pending = pausedRAFQueue.slice();
      pausedRAFQueue = [];
      for (var k = 0; k < pending.length; k++) {
        origRAF(pending[k]);
      }
    }
    return isPaused;
  }

  function ensureStyleElement(id) {
    if (!global.document || typeof global.document.getElementById !== "function") return null;
    var existing = global.document.getElementById(id);
    if (existing) return existing;
    if (typeof global.document.createElement !== "function") return null;
    var el = global.document.createElement("style");
    el.id = id;
    var host = global.document.head || global.document.documentElement;
    if (host && typeof host.appendChild === "function") {
      host.appendChild(el);
    }
    return el;
  }

  function applyViewportSettings(payload) {
    var scale = Number(payload.scale);
    if (!isFinite(scale) || scale <= 0) scale = 1.0;
    scale = Math.max(0.5, Math.min(2.0, scale));
    var rendering = String(payload.rendering || "auto");
    var styleEl = ensureStyleElement("galnexus-viewport-style");
    if (styleEl) {
      var rules = [
        "canvas, img { image-rendering: " + rendering + " !important; }"
      ];
      if (Math.abs(scale - 1.0) > 0.01) {
        rules.push("html { zoom: " + scale.toFixed(2) + "; }");
      }
      styleEl.textContent = rules.join("\n");
    }
    return { scale: scale, rendering: rendering };
  }

  function applyColorFilter(payload) {
    var b = Number(payload.brightness);
    var c = Number(payload.contrast);
    var s = Number(payload.saturation);
    if (!isFinite(b)) b = 0.0;
    if (!isFinite(c)) c = 1.0;
    if (!isFinite(s)) s = 1.0;
    var brightCSS = Math.max(0.2, Math.min(2.0, 1.0 + b)).toFixed(2);
    var contrastCSS = Math.max(0.5, Math.min(2.0, c)).toFixed(2);
    var satCSS = Math.max(0.0, Math.min(2.5, s)).toFixed(2);
    var filterExpr = "brightness(" + brightCSS + ") contrast(" + contrastCSS + ") saturate(" + satCSS + ")";
    var styleEl = ensureStyleElement("galnexus-color-filter-style");
    if (styleEl) {
      styleEl.textContent = "html { filter: " + filterExpr + " !important; }";
    }
    return filterExpr;
  }

  function dispatchNormalizedPointerClick(payload) {
    if (!global.document) return false;
    var nx = Math.max(0, Math.min(1, Number(payload.nx) || 0.5));
    var ny = Math.max(0, Math.min(1, Number(payload.ny) || 0.5));
    var right = Boolean(payload.rightButton);
    var vw = Number(global.innerWidth) || 1280;
    var vh = Number(global.innerHeight) || 720;
    var cx = Math.round(nx * vw);
    var cy = Math.round(ny * vh);
    var target = (typeof global.document.elementFromPoint === "function" ? global.document.elementFromPoint(cx, cy) : null)
      || (typeof global.document.querySelector === "function" ? global.document.querySelector("canvas") : null)
      || global.document.body
      || global.document.documentElement;
    if (!target || typeof target.dispatchEvent !== "function") return false;
    var MouseCtor = global.MouseEvent || global.Event;
    if (!MouseCtor) return false;
    var btn = right ? 2 : 0;
    var evList = right ? ["mousemove", "mousedown", "mouseup", "contextmenu"] : ["mousemove", "mousedown", "mouseup", "click"];
    for (var i = 0; i < evList.length; i++) {
      target.dispatchEvent(new MouseCtor(evList[i], {
        clientX: cx,
        clientY: cy,
        button: btn,
        bubbles: true,
        cancelable: true
      }));
    }
    return { x: cx, y: cy, button: btn };
  }

  function evalCheatSnippet(code) {
    if (!code) return "";
    try {
      var result = (0, eval)(code);
      if (result === undefined) return "undefined";
      if (typeof result === "object" && result !== null) {
        try { return JSON.stringify(result); } catch (_) { return String(result); }
      }
      return String(result);
    } catch (err) {
      return "ERROR: " + (err && err.message ? err.message : String(err));
    }
  }

  global.__galnexusSetSpeed = function (multiplier) {
    var clamped = Number(multiplier);
    if (!isFinite(clamped) || clamped <= 0) clamped = 1.0;
    clamped = Math.max(0.25, Math.min(4.0, clamped));
    currentSpeedMultiplier = clamped;
    applyMediaPlaybackRate();
    return currentSpeedMultiplier;
  };

  if (origRAF) {
    global.requestAnimationFrame = function (cb) {
      if (isPaused) {
        pausedRAFQueue.push(cb);
        return -pausedRAFQueue.length;
      }
      return origRAF(cb);
    };
  }

  if (origSetTimeout && origSetInterval) {
    global.setTimeout = function (fn, delay) {
      var args = Array.prototype.slice.call(arguments, 2);
      var ms = typeof delay === "number" && delay > 0 ? Math.max(0, Math.round(delay / currentSpeedMultiplier)) : delay;
      if (isPaused) {
        return origSetTimeout(function () {
          if (!isPaused && typeof fn === "function") fn.apply(null, args);
        }, Math.max(ms || 0, 200));
      }
      return origSetTimeout.apply(null, [fn, ms].concat(args));
    };
    global.setInterval = function (fn, delay) {
      var args = Array.prototype.slice.call(arguments, 2);
      var ms = typeof delay === "number" && delay > 0 ? Math.max(4, Math.round(delay / currentSpeedMultiplier)) : delay;
      return origSetInterval(function () {
        if (!isPaused && typeof fn === "function") fn.apply(null, args);
      }, ms);
    };
  }

  /* ---- Bootstrap ---- */
  setupLocalStorageBridge();
  setupIndexedDBBridge();
  setupAudioUnlock();
  setupNWJSShim();

  if (global.addEventListener) {
    global.addEventListener("pagehide", flushAllLocalStorage);
    global.addEventListener("visibilitychange", function () {
      if (global.document && global.document.visibilityState === "hidden") {
        flushAllLocalStorage();
      } else if (global.document && global.document.visibilityState === "visible" && !isPaused) {
        if (typeof global.__galnexusResumeAudio === "function") {
          global.__galnexusResumeAudio();
        }
      }
    });
  }

  if (global.document) {
    if (global.document.readyState === "loading") {
      global.document.addEventListener("DOMContentLoaded", function () {
        injectStyles();
        setupTextHookObserver();
        enforceInlineVideos();
      });
    } else {
      injectStyles();
      setupTextHookObserver();
      enforceInlineVideos();
    }
  }
})(typeof window !== "undefined" ? window : globalThis);

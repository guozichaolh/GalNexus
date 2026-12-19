import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const bridgePath = path.resolve("Resources/WebBridge/galnexus_web_bridge.js");
const bridgeSource = fs.readFileSync(bridgePath, "utf8");

function createMockBrowserHarness(bootConfig) {
  const postedMessages = [];
  const beacons = [];
  const dispatchedEvents = [];

  class StorageMock {
    constructor() {
      this._map = new Map();
    }
    get length() {
      return this._map.size;
    }
    key(idx) {
      return Array.from(this._map.keys())[idx] ?? null;
    }
    getItem(k) {
      return this._map.has(String(k)) ? this._map.get(String(k)) : null;
    }
    setItem(k, v) {
      this._map.set(String(k), String(v));
    }
    removeItem(k) {
      this._map.delete(String(k));
    }
    clear() {
      this._map.clear();
    }
  }

  class IDBObjectStoreMock {
    constructor(name, dbName) {
      this.name = name;
      this.transaction = { db: { name: dbName } };
      this.records = new Map();
    }
    put(val, key) {
      this.records.set(String(key), val);
      return {};
    }
    add(val, key) {
      this.records.set(String(key), val);
      return {};
    }
    delete(key) {
      this.records.delete(String(key));
      return {};
    }
    clear() {
      this.records.clear();
      return {};
    }
  }

  const fakeVideo = {
    duration: 120,
    currentTime: 5,
    paused: false,
    muted: true,
    pause() {
      this.paused = true;
    },
    dispatchEvent(ev) {
      dispatchedEvents.push({ target: "video", type: ev.type });
    }
  };

  const listeners = new Map();
  const fakeWindow = {
    __GALNEXUS_BOOT__: bootConfig,
    Storage: StorageMock,
    localStorage: new StorageMock(),
    IDBObjectStore: IDBObjectStoreMock,
    indexedDB: {
      open() {
        return { addEventListener() {} };
      }
    },
    AudioContext: function FakeAudioCtx() {
      this.state = "suspended";
      this.resume = async () => {
        this.state = "running";
      };
    },
    Event: class FakeEvent {
      constructor(type, init = {}) {
        this.type = type;
        Object.assign(this, init);
      }
    },
    KeyboardEvent: class FakeKeyboardEvent {
      constructor(type, init = {}) {
        this.type = type;
        Object.assign(this, init);
      }
    },
    MouseEvent: class FakeMouseEvent {
      constructor(type, init = {}) {
        this.type = type;
        Object.assign(this, init);
      }
    },
    navigator: {
      sendBeacon(url, body) {
        beacons.push({ url, body: JSON.parse(body) });
        return true;
      }
    },
    webkit: {
      messageHandlers: {
        galnexus: {
          postMessage(msg) {
            postedMessages.push(msg);
          }
        }
      }
    },
    document: {
      readyState: "complete",
      head: { appendChild() {} },
      documentElement: {
        appendChild() {},
        dispatchEvent(ev) {
          dispatchedEvents.push({ target: "documentElement", type: ev.type, key: ev.key });
        }
      },
      body: {
        dispatchEvent(ev) {
          dispatchedEvents.push({ target: "body", type: ev.type, key: ev.key });
        }
      },
      activeElement: null,
      getElementById() {
        return null;
      },
      createElement() {
        return { id: "", textContent: "" };
      },
      querySelector(sel) {
        if (sel === "canvas") return fakeWindow.document.body;
        return null;
      },
      querySelectorAll(sel) {
        if (sel === "video" || sel === "audio, video") return [fakeVideo];
        return [];
      }
    },
    addEventListener(name, fn) {
      listeners.set(name, fn);
    },
    dispatchEvent(ev) {
      dispatchedEvents.push({ target: "window", type: ev.type, key: ev.key });
    }
  };
  fakeWindow.window = fakeWindow;

  vm.createContext(fakeWindow);
  vm.runInContext(bridgeSource, fakeWindow);

  return { fakeWindow, postedMessages, beacons, dispatchedEvents, fakeVideo, IDBObjectStoreMock };
}

test("hydrates localStorage and mirrors set/remove/clear + flush", () => {
  const { fakeWindow, postedMessages, beacons } = createMockBrowserHarness({
    localStorageSnapshot: { tyrano_save: "slot1_ok" },
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: true
  });

  assert.equal(fakeWindow.localStorage.getItem("tyrano_save"), "slot1_ok");
  assert.equal(postedMessages.length, 0);

  fakeWindow.localStorage.setItem("slot2", "data2");
  assert.equal(postedMessages.at(-1).type, "ls_set");
  assert.equal(postedMessages.at(-1).key, "slot2");
  assert.equal(postedMessages.at(-1).value, "data2");

  fakeWindow.__galnexusDispatchAction("flush_storage");
  assert.equal(beacons.length, 1);
  assert.equal(beacons[0].url, "/__galnexus__/api/storage");
  assert.equal(beacons[0].body.op, "ls_replace_all");
  assert.equal(beacons[0].body.items.slot2, "data2");

  fakeWindow.localStorage.removeItem("slot2");
  assert.equal(postedMessages.at(-1).type, "ls_remove");
});

test("mirrors IndexedDB put/delete/clear mutations", () => {
  const { postedMessages, IDBObjectStoreMock } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });

  const store = new IDBObjectStoreMock("savefiles", "rmmzsave");
  store.put({ gold: 999 }, "file1");
  assert.equal(postedMessages.at(-1).type, "idb_put");
  assert.equal(postedMessages.at(-1).db, "rmmzsave");
  assert.equal(postedMessages.at(-1).key, "file1");

  store.delete("file1");
  assert.equal(postedMessages.at(-1).type, "idb_delete");

  store.clear();
  assert.equal(postedMessages.at(-1).type, "idb_clear");
});

test("unlocks AudioContext and dispatches force_skip_video + cancel actions", () => {
  const { fakeWindow, dispatchedEvents, fakeVideo } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });

  const ctx = new fakeWindow.AudioContext();
  assert.equal(ctx.state, "suspended");
  fakeWindow.__galnexusResumeAudio();
  assert.equal(ctx.state, "running");
  assert.equal(fakeVideo.muted, false);

  const skippedCount = fakeWindow.__galnexusDispatchAction("force_skip_video");
  assert.equal(skippedCount, 1);
  assert.equal(fakeVideo.paused, true);
  assert.equal(fakeVideo.currentTime, 120);
  assert.ok(dispatchedEvents.some((e) => e.target === "video" && e.type === "ended"));

  fakeWindow.__galnexusDispatchAction("cancel");
  assert.ok(dispatchedEvents.some((e) => e.type === "contextmenu"));
  assert.ok(dispatchedEvents.some((e) => e.type === "keydown" && e.key === "Escape"));
});

test("exposes Tyranor-grade NW.js fs/path/process/nw shim over /__galnexus__/api/fs", () => {
  const { fakeWindow } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });

  const virtualFS = new Map([["www/save/config.rpgsave", "eyJ2b2x1bWUiOjcwfQ=="]]);
  fakeWindow.btoa = (s) => Buffer.from(s, "binary").toString("base64");
  fakeWindow.atob = (s) => Buffer.from(s, "base64").toString("binary");
  fakeWindow.XMLHttpRequest = class MockXHR {
    open(method, url) {
      this.method = method;
      this.url = url;
      this.status = 200;
    }
    setRequestHeader() {}
    send(bodyText) {
      assert.equal(this.url, "/__galnexus__/api/fs");
      const req = JSON.parse(bodyText);
      if (req.op === "exists") {
        this.responseText = JSON.stringify({ ok: true, exists: virtualFS.has(req.path) });
      } else if (req.op === "writeFile") {
        const stored = req.encoding === "utf8" ? Buffer.from(req.data, "utf8").toString("base64") : req.data;
        virtualFS.set(req.path, stored);
        this.responseText = JSON.stringify({ ok: true });
      } else if (req.op === "readFile") {
        const b64 = virtualFS.get(req.path);
        const out = req.encoding === "utf8" ? Buffer.from(b64, "base64").toString("utf8") : b64;
        this.responseText = JSON.stringify({ ok: true, data: out });
      } else {
        this.responseText = JSON.stringify({ ok: true, entries: ["config.rpgsave"] });
      }
    }
  };

  assert.equal(typeof fakeWindow.require, "function");
  const nodePath = fakeWindow.require("path");
  const nodeFS = fakeWindow.require("fs");
  assert.equal(nodePath.join("/__galnexus_root__", "www", "..", "save", "slot1.rpgsave"), "/__galnexus_root__/save/slot1.rpgsave");
  assert.equal(nodeFS.existsSync("/__galnexus_root__/www/save/config.rpgsave"), true);

  nodeFS.writeFileSync("/__galnexus_root__/www/save/file2.rpgsave", "{\"chapter\":5}", "utf8");
  assert.equal(nodeFS.readFileSync("/__galnexus_root__/www/save/file2.rpgsave", "utf8"), "{\"chapter\":5}");
  assert.equal(fakeWindow.process.cwd(), "/__galnexus_root__");
  assert.ok(fakeWindow.nw.App);
});

test("supports emulation speed multiplier via set_speed action", () => {
  const { fakeWindow, fakeVideo } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });
  assert.equal(fakeWindow.__galnexusDispatchAction("set_speed", { speed: 2.0 }), true);
  assert.equal(fakeVideo.playbackRate, 2.0);
  assert.equal(fakeWindow.__galnexusSetSpeed(0.5), 0.5);
  assert.equal(fakeVideo.playbackRate, 0.5);
  assert.equal(fakeWindow.__galnexusSetSpeed(10.0), 4.0);
  assert.equal(fakeVideo.playbackRate, 4.0);
});

test("supports set_volume and mute toggle via audio/video elements", () => {
  const { fakeWindow, fakeVideo } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });
  fakeVideo.volume = 1.0;
  const res = fakeWindow.__galnexusDispatchAction("set_volume", { volume: 0.4, muted: true });
  assert.equal(res.volume, 0.4);
  assert.equal(res.muted, true);
  assert.equal(fakeVideo.volume, 0.4);
  assert.equal(fakeVideo.muted, true);

  const res2 = fakeWindow.__galnexusDispatchAction("set_volume", { volume: 1.5, muted: false });
  assert.equal(res2.volume, 1.0);
  assert.equal(fakeVideo.muted, false);
});

test("supports pause_toggle and pointer_click dispatch", () => {
  const { fakeWindow, dispatchedEvents, fakeVideo } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });
  fakeVideo.paused = false;
  fakeVideo.play = () => { fakeVideo.paused = false; return Promise.resolve(); };
  assert.equal(fakeWindow.__galnexusDispatchAction("pause_toggle", { paused: true }), true);
  assert.equal(fakeVideo.paused, true);
  assert.equal(fakeWindow.__galnexusDispatchAction("pause_toggle", { paused: false }), false);
  assert.equal(fakeVideo.paused, false);

  const clickRes = fakeWindow.__galnexusDispatchAction("pointer_click", { nx: 0.5, ny: 0.25, rightButton: true });
  assert.equal(clickRes.button, 2);
  assert.ok(dispatchedEvents.some((e) => e.type === "contextmenu"));
});

test("supports set_viewport, set_color_filter, and safe eval_cheat", () => {
  const { fakeWindow } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });
  const createdStyles = new Map();
  fakeWindow.document.getElementById = (id) => createdStyles.get(id) ?? null;
  fakeWindow.document.createElement = () => {
    const el = { id: "", textContent: "" };
    return el;
  };
  fakeWindow.document.head.appendChild = (el) => createdStyles.set(el.id, el);

  const vp = fakeWindow.__galnexusDispatchAction("set_viewport", { scale: 0.75, rendering: "pixelated" });
  assert.equal(vp.scale, 0.75);
  assert.ok(createdStyles.get("galnexus-viewport-style").textContent.includes("pixelated"));

  const flt = fakeWindow.__galnexusDispatchAction("set_color_filter", { brightness: 0.1, contrast: 1.2, saturation: 1.1 });
  assert.ok(flt.includes("brightness(1.10)"));
  assert.ok(createdStyles.get("galnexus-color-filter-style").textContent.includes("contrast(1.20)"));

  assert.equal(fakeWindow.__galnexusDispatchAction("eval_cheat", { code: "21 * 2" }), "42");
  const errOut = fakeWindow.__galnexusDispatchAction("eval_cheat", { code: "throw new Error('boom')" });
  assert.ok(errOut.startsWith("ERROR:"));
});

test("supports extended NW.js fs renameSync, appendFileSync, copyFileSync, and rmSync", () => {
  const { fakeWindow } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });
  const ops = [];
  fakeWindow.XMLHttpRequest = class MockXHR {
    open() { this.status = 200; }
    setRequestHeader() {}
    send(bodyText) {
      const req = JSON.parse(bodyText);
      ops.push(req);
      this.responseText = JSON.stringify({ ok: true });
    }
  };
  const nodeFS = fakeWindow.require("fs");
  nodeFS.appendFileSync("/__galnexus_root__/save/log.txt", "line2", "utf8");
  nodeFS.copyFileSync("/__galnexus_root__/save/log.txt", "/__galnexus_root__/save/bak.txt");
  nodeFS.renameSync("/__galnexus_root__/save/bak.txt", "/__galnexus_root__/save/final.txt");
  nodeFS.rmSync("/__galnexus_root__/save");

  assert.equal(ops[0].op, "appendFile");
  assert.equal(ops[1].op, "copyFile");
  assert.equal(ops[1].destPath, "save/bak.txt");
  assert.equal(ops[2].op, "rename");
  assert.equal(ops[2].destPath, "save/final.txt");
  assert.equal(ops[3].op, "rmdir");
});

test("syncs Web Audio master GainNode with set_volume and mute toggle", () => {
  const { fakeWindow } = createMockBrowserHarness({
    localStorageSnapshot: {},
    indexedDBSnapshot: {},
    fontCSS: "",
    textHookEnabled: false
  });
  let connectedDest = false;
  const fakeGain = { gain: { value: 1.0 }, connect(dest) { connectedDest = Boolean(dest); } };
  fakeWindow.AudioContext = function RichAudioCtx() {
    this.state = "suspended";
    this.destination = { id: "dest" };
    this.createGain = () => fakeGain;
    this.resume = async () => { this.state = "running"; };
  };
  // Re-run bridge in clean context with createGain support
  const ctxEnv = {
    __GALNEXUS_BOOT__: { localStorageSnapshot: {}, indexedDBSnapshot: {}, fontCSS: "", textHookEnabled: false },
    AudioContext: fakeWindow.AudioContext,
    document: fakeWindow.document
  };
  ctxEnv.window = ctxEnv;
  vm.createContext(ctxEnv);
  vm.runInContext(bridgeSource, ctxEnv);

  const actx = new ctxEnv.AudioContext();
  assert.ok(actx.__galnexusMasterGain);
  assert.equal(connectedDest, true);
  ctxEnv.__galnexusDispatchAction("set_volume", { volume: 0.35, muted: false });
  assert.equal(fakeGain.gain.value, 0.35);
  ctxEnv.__galnexusDispatchAction("set_volume", { volume: 0.35, muted: true });
  assert.equal(fakeGain.gain.value, 0.0);
});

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

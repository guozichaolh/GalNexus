use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::PathBuf;

use reallive::engine::{Engine, EngineOptions};
use reallive::input::{Button, InputEvent, Key};
use reallive::surface::Surface;
use reallive::{Gameexe, Nls};

pub type TextHookFn = extern "C" fn(speaker: *const c_char, utf8_text: *const c_char, userdata: *mut std::ffi::c_void);
pub type LogHookFn = extern "C" fn(level: i32, msg: *const c_char, userdata: *mut std::ffi::c_void);

pub struct GalRealLiveHandle {
    engine: Option<Engine>,
    save_dir: PathBuf,
    cache_dir: PathBuf,
    nls: Option<Nls>,
    width: u32,
    height: u32,
    frame_rgba: Vec<u8>,
    frame_dirty: bool,
    last_text: String,
    last_speaker: String,
    last_error: CString,
    text_hook_enabled: bool,
    text_cb: Option<TextHookFn>,
    log_cb: Option<LogHookFn>,
    userdata: *mut std::ffi::c_void,
}

fn cstr_to_string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned()
}

fn parse_nls_opt(enc: &str) -> Option<Nls> {
    let low = enc.trim().to_ascii_lowercase();
    if low.is_empty() || low == "auto" {
        None
    } else if low.contains("gb") || low.contains("936") {
        Some(Nls::Gbk)
    } else if low.contains("big5") || low.contains("950") {
        Some(Nls::Big5)
    } else if low.contains("utf") {
        Some(Nls::Utf8)
    } else if low.contains("1252") || low.contains("west") {
        Some(Nls::Western)
    } else if low.contains("949") || low.contains("kor") {
        Some(Nls::Korean)
    } else {
        Some(Nls::Sjis)
    }
}

impl GalRealLiveHandle {
    fn emit_log(&self, level: i32, msg: &str) {
        if let Some(cb) = self.log_cb {
            if let Ok(cs) = CString::new(msg) {
                cb(level, cs.as_ptr(), self.userdata);
            }
        }
    }

    fn emit_text(&mut self, speaker: &str, text: &str) {
        let trimmed = text.trim();
        if !self.text_hook_enabled || trimmed.is_empty() {
            return;
        }
        if trimmed == self.last_text && speaker == self.last_speaker {
            return;
        }
        self.last_speaker = speaker.to_string();
        self.last_text = trimmed.to_string();
        if let Some(cb) = self.text_cb {
            if let (Ok(spk), Ok(txt)) = (CString::new(speaker), CString::new(trimmed)) {
                cb(spk.as_ptr(), txt.as_ptr(), self.userdata);
            }
        }
    }

    fn set_error(&mut self, msg: &str) {
        self.emit_log(3, msg);
        self.last_error = CString::new(msg).unwrap_or_else(|_| CString::new("RealLive error").unwrap());
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_create(
    save_dir: *const c_char,
    cache_dir: *const c_char,
    default_encoding: *const c_char,
    log_cb: Option<LogHookFn>,
    text_cb: Option<TextHookFn>,
    userdata: *mut std::ffi::c_void,
) -> *mut GalRealLiveHandle {
    let enc = cstr_to_string(default_encoding);
    let save_p = PathBuf::from({
        let s = cstr_to_string(save_dir);
        if s.is_empty() { "/tmp".to_string() } else { s }
    });
    let cache_p = PathBuf::from({
        let s = cstr_to_string(cache_dir);
        if s.is_empty() { "/tmp".to_string() } else { s }
    });
    let h = Box::new(GalRealLiveHandle {
        engine: None,
        save_dir: save_p,
        cache_dir: cache_p,
        nls: parse_nls_opt(&enc),
        width: 640,
        height: 480,
        frame_rgba: Vec::new(),
        frame_dirty: false,
        last_text: String::new(),
        last_speaker: String::new(),
        last_error: CString::new("").unwrap(),
        text_hook_enabled: true,
        text_cb,
        log_cb,
        userdata,
    });
    h.emit_log(1, "Initialized GalCoreRealLive (siglus_rs crates/reallive)");
    Box::into_raw(h)
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_load(
    ptr: *mut GalRealLiveHandle,
    game_root: *const c_char,
    entry_file: *const c_char,
    encoding_override: *const c_char,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let root = cstr_to_string(game_root);
    let entry = cstr_to_string(entry_file);
    let enc = cstr_to_string(encoding_override);
    if !enc.is_empty() && !enc.eq_ignore_ascii_case("auto") {
        h.nls = parse_nls_opt(&enc);
    }

    let is_selftest = root == "__selftest__" || entry.to_ascii_lowercase().contains("selftest");
    if is_selftest {
        let _ = std::fs::create_dir_all(&h.cache_dir);
        let ini_path = h.cache_dir.join("gal_reallive_selftest.ini");
        if let Err(err) = std::fs::write(&ini_path, "#CAPTION = \"GalNexusTest\"\n#SCREENSIZE_MOD = 0\n") {
            h.set_error(&format!("RealLive selftest write failed: {err}"));
            return -7;
        }
        let exe = match Gameexe::open(&ini_path, Nls::Utf8) {
            Ok(v) => v,
            Err(err) => {
                h.set_error(&format!("Gameexe::open selftest failed: {err:#}"));
                return -10;
            }
        };
        if exe.str("CAPTION") != Some("GalNexusTest") {
            h.set_error("Gameexe caption parse mismatch");
            return -10;
        }
        let surf = Surface::new(640, 480);
        h.width = surf.width as u32;
        h.height = surf.height as u32;
        h.frame_rgba = surf.rgba;
        h.frame_dirty = true;
        h.emit_text("RealLive", "RealLive Rust Core Ready");
        h.emit_log(1, "RealLive selftest OK (Gameexe + Surface)");
        return 0;
    }

    let mut opts = EngineOptions::new(&root);
    opts.nls = h.nls;
    opts.save_dir = Some(h.save_dir.clone());
    opts.persist = true;
    opts.audio = true;

    let engine = match Engine::open(opts.clone()) {
        Ok(eng) => eng,
        Err(first_err) => {
            h.emit_log(2, &format!("RealLive audio open fallback ({first_err:#}), retrying silent"));
            opts.audio = false;
            match Engine::open(opts) {
                Ok(eng) => eng,
                Err(err) => {
                    h.set_error(&format!("加载 RealLive 游戏失败: {err:#}"));
                    return -10;
                }
            }
        }
    };
    h.engine = Some(engine);
    if let Some(eng) = h.engine.as_mut() {
        eng.tick(16);
        let surf = eng.render();
        h.width = surf.width.max(1) as u32;
        h.height = surf.height.max(1) as u32;
        h.frame_rgba = surf.rgba;
        h.frame_dirty = true;
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_step(ptr: *mut GalRealLiveHandle, delta_ms: u64) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let text_opt = {
        let Some(eng) = h.engine.as_mut() else {
            return if h.frame_rgba.is_empty() { -2 } else { 0 };
        };
        if eng.finished() {
            return -9;
        }
        eng.tick(delta_ms.max(1));
        let surf = eng.render();
        h.width = surf.width.max(1) as u32;
        h.height = surf.height.max(1) as u32;
        h.frame_rgba = surf.rgba;
        h.frame_dirty = true;

        let cur = &eng.machine.sys.text.current_page;
        if !cur.lines.is_empty() {
            Some((cur.name.clone(), cur.lines.join("\n")))
        } else if let Some(last) = eng.machine.sys.text.backlog.last() {
            Some((last.name.clone(), last.lines.join("\n")))
        } else {
            None
        }
    };
    if let Some((spk, txt)) = text_opt {
        h.emit_text(&spk, &txt);
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_pointer(ptr: *mut GalRealLiveHandle, ev_type: i32, nx: f32, ny: f32, button_id: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(eng) = h.engine.as_mut() else {
        return 0;
    };
    let px = (nx.clamp(0.0, 1.0) * h.width.max(1) as f32) as i32;
    let py = (ny.clamp(0.0, 1.0) * h.height.max(1) as f32) as i32;
    eng.machine.sys.input.mouse = (px, py);
    let btn = if button_id == 2 { Button::Right } else { Button::Left };
    match ev_type {
        1 => eng.input(InputEvent::Press(btn)),
        3 => eng.input(InputEvent::Release(btn)),
        _ => {}
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_action(ptr: *mut GalRealLiveHandle, action: i32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(eng) = h.engine.as_mut() else {
        return 0;
    };
    match action {
        1 => {
            eng.input(InputEvent::KeyDown(Key::Enter));
            eng.input(InputEvent::KeyUp(Key::Enter));
        }
        2 => {
            eng.input(InputEvent::KeyDown(Key::Escape));
            eng.input(InputEvent::KeyUp(Key::Escape));
        }
        3 => eng.input(InputEvent::Press(Button::WheelUp)),
        4 => {
            eng.machine.sys.ctrl_key_skip = true;
            eng.input(InputEvent::KeyDown(Key::Ctrl));
        }
        5 => {
            eng.machine.sys.ctrl_key_skip = false;
            eng.input(InputEvent::KeyUp(Key::Ctrl));
        }
        9 => {
            let _ = reallive::save::save_slot(&mut eng.machine, 0);
        }
        10 => {
            let _ = reallive::save::load_slot(&mut eng.machine, 0);
        }
        11 => {
            eng.input(InputEvent::KeyDown(Key::Up));
            eng.input(InputEvent::KeyUp(Key::Up));
        }
        12 => {
            eng.input(InputEvent::KeyDown(Key::Down));
            eng.input(InputEvent::KeyUp(Key::Down));
        }
        13 => {
            eng.input(InputEvent::KeyDown(Key::Left));
            eng.input(InputEvent::KeyUp(Key::Left));
        }
        14 => {
            eng.input(InputEvent::KeyDown(Key::Right));
            eng.input(InputEvent::KeyUp(Key::Right));
        }
        _ => {}
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_get_frame(
    ptr: *mut GalRealLiveHandle,
    out_pixels: *mut *const u8,
    out_w: *mut u32,
    out_h: *mut u32,
    out_stride: *mut u32,
    out_dirty: *mut bool,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    if h.frame_rgba.is_empty() {
        if !out_dirty.is_null() {
            unsafe { *out_dirty = false; }
        }
        return 0;
    }
    unsafe {
        if !out_pixels.is_null() {
            *out_pixels = h.frame_rgba.as_ptr();
        }
        if !out_w.is_null() {
            *out_w = h.width;
        }
        if !out_h.is_null() {
            *out_h = h.height;
        }
        if !out_stride.is_null() {
            *out_stride = h.width * 4;
        }
        if !out_dirty.is_null() {
            *out_dirty = h.frame_dirty;
        }
    }
    h.frame_dirty = false;
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_save(ptr: *mut GalRealLiveHandle, slot: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    if let Some(eng) = h.engine.as_mut() {
        if let Err(err) = reallive::save::save_slot(&mut eng.machine, slot as i32) {
            h.set_error(&format!("RealLive save failed: {err:#}"));
            return -7;
        }
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_load_slot(ptr: *mut GalRealLiveHandle, slot: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    if let Some(eng) = h.engine.as_mut() {
        if let Err(err) = reallive::save::load_slot(&mut eng.machine, slot as i32) {
            h.set_error(&format!("RealLive load failed: {err:#}"));
            return -7;
        }
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_set_text_hook(ptr: *mut GalRealLiveHandle, enabled: bool) {
    if !ptr.is_null() {
        unsafe { (*ptr).text_hook_enabled = enabled; }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_set_encoding(ptr: *mut GalRealLiveHandle, encoding: *const c_char) {
    if ptr.is_null() {
        return;
    }
    let h = unsafe { &mut *ptr };
    let enc = cstr_to_string(encoding);
    if !enc.is_empty() && !enc.eq_ignore_ascii_case("auto") {
        h.nls = parse_nls_opt(&enc);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_last_error(ptr: *const GalRealLiveHandle) -> *const c_char {
    if ptr.is_null() {
        return std::ptr::null();
    }
    let h = unsafe { &*ptr };
    if h.last_error.as_bytes().is_empty() {
        std::ptr::null()
    } else {
        h.last_error.as_ptr()
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_reallive_rs_destroy(ptr: *mut GalRealLiveHandle) {
    if ptr.is_null() {
        return;
    }
    let mut boxed = unsafe { Box::from_raw(ptr) };
    boxed.engine.take();
}

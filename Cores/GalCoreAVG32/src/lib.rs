use std::ffi::{CStr, CString};
use std::os::raw::c_char;

use avg32::nls;
use avg32::{AVG32_HEIGHT, AVG32_WIDTH, Avg32Engine, EngineOptions, Key, Nls};

pub type TextHookFn = extern "C" fn(speaker: *const c_char, utf8_text: *const c_char, userdata: *mut std::ffi::c_void);
pub type LogHookFn = extern "C" fn(level: i32, msg: *const c_char, userdata: *mut std::ffi::c_void);

pub struct GalAvg32Handle {
    engine: Option<Avg32Engine>,
    nls: Nls,
    width: u32,
    height: u32,
    frame_rgba: Vec<u8>,
    frame_dirty: bool,
    last_text: String,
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

fn parse_nls(enc: &str) -> Nls {
    let low = enc.trim().to_ascii_lowercase();
    if low.contains("gb") || low.contains("936") {
        Nls::Gbk
    } else if low.contains("big5") || low.contains("950") {
        Nls::Big5
    } else if low.contains("utf") {
        Nls::Utf8
    } else {
        Nls::Sjis
    }
}

fn sanitize_dialog_bytes(nls_mode: Nls, raw: &[u8]) -> String {
    let cut = raw.iter().position(|&b| b == 0).unwrap_or(raw.len());
    let decoded = nls_mode.decode(&raw[..cut]);
    decoded
        .chars()
        .filter(|c| !c.is_control() || *c == '\n')
        .collect::<String>()
        .trim()
        .to_string()
}

impl GalAvg32Handle {
    fn emit_log(&self, level: i32, msg: &str) {
        if let Some(cb) = self.log_cb {
            if let Ok(cs) = CString::new(msg) {
                cb(level, cs.as_ptr(), self.userdata);
            }
        }
    }

    fn emit_text(&mut self, text: &str) {
        if !self.text_hook_enabled || text.is_empty() || text == self.last_text {
            return;
        }
        self.last_text = text.to_string();
        if let Some(cb) = self.text_cb {
            if let (Ok(spk), Ok(txt)) = (CString::new(""), CString::new(text)) {
                cb(spk.as_ptr(), txt.as_ptr(), self.userdata);
            }
        }
    }

    fn set_error(&mut self, msg: &str) {
        self.emit_log(3, msg);
        self.last_error = CString::new(msg).unwrap_or_else(|_| CString::new("AVG32 error").unwrap());
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_create(
    default_encoding: *const c_char,
    log_cb: Option<LogHookFn>,
    text_cb: Option<TextHookFn>,
    userdata: *mut std::ffi::c_void,
) -> *mut GalAvg32Handle {
    let enc = cstr_to_string(default_encoding);
    let nls_mode = parse_nls(&enc);
    let h = Box::new(GalAvg32Handle {
        engine: None,
        nls: nls_mode,
        width: AVG32_WIDTH,
        height: AVG32_HEIGHT,
        frame_rgba: Vec::new(),
        frame_dirty: false,
        last_text: String::new(),
        last_error: CString::new("").unwrap(),
        text_hook_enabled: true,
        text_cb,
        log_cb,
        userdata,
    });
    h.emit_log(1, "Initialized GalCoreAVG32 (siglus_rs crates/avg32)");
    Box::into_raw(h)
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_load(
    ptr: *mut GalAvg32Handle,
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
    let enc_str = cstr_to_string(encoding_override);
    if !enc_str.is_empty() && !enc_str.eq_ignore_ascii_case("auto") {
        h.nls = parse_nls(&enc_str);
    }

    let is_selftest = root == "__selftest__" || entry.to_ascii_lowercase().contains("selftest");
    if is_selftest {
        nls::set(Nls::Sjis);
        let decoded = nls::decode(&[0x83, 0x65, 0x83, 0x58, 0x83, 0x67]);
        if decoded != "テスト" {
            h.set_error(&format!("AVG32 Shift-JIS decode mismatch: {decoded}"));
            return -10;
        }
        let w = AVG32_WIDTH as usize;
        let ht = AVG32_HEIGHT as usize;
        let mut buf = vec![0u8; w * ht * 4];
        for px in buf.chunks_exact_mut(4) {
            px[0] = 24;
            px[1] = 20;
            px[2] = 36;
            px[3] = 255;
        }
        h.width = AVG32_WIDTH;
        h.height = AVG32_HEIGHT;
        h.frame_rgba = buf;
        h.frame_dirty = true;
        h.emit_text("AVG32 Rust Core Ready");
        h.emit_log(1, &format!("AVG32 selftest OK (Nls::Sjis='{}')", decoded));
        return 0;
    }

    let opts = EngineOptions {
        audio: true,
        virtual_clock: false,
        persist: true,
        nls: h.nls,
    };
    let engine = match Avg32Engine::open(&root, opts) {
        Ok(eng) => eng,
        Err(first_err) => {
            h.emit_log(2, &format!("AVG32 audio open fallback ({first_err:#}), retrying silent"));
            let silent = EngineOptions {
                audio: false,
                virtual_clock: false,
                persist: true,
                nls: h.nls,
            };
            match Avg32Engine::open(&root, silent) {
                Ok(eng) => eng,
                Err(err) => {
                    h.set_error(&format!("加载 AVG32 游戏失败: {err:#}"));
                    return -10;
                }
            }
        }
    };
    h.engine = Some(engine);
    if let Some(eng) = h.engine.as_mut() {
        eng.tick();
        h.frame_rgba = eng.frame_rgba();
        h.width = AVG32_WIDTH;
        h.height = AVG32_HEIGHT;
        h.frame_dirty = true;
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_step(ptr: *mut GalAvg32Handle, delta_ms: u64) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let text_opt = {
        let Some(eng) = h.engine.as_mut() else {
            return if h.frame_rgba.is_empty() { -2 } else { 0 };
        };
        if !eng.running() {
            return -9;
        }
        eng.advance_clock(delta_ms.max(1));
        eng.tick();
        h.frame_rgba = eng.frame_rgba();
        h.width = AVG32_WIDTH;
        h.height = AVG32_HEIGHT;
        h.frame_dirty = true;
        let mes = &eng.system().mes;
        if mes.shown && mes.ptr > 0 {
            let n = mes.ptr.min(mes.buf.len());
            Some(sanitize_dialog_bytes(h.nls, &mes.buf[..n]))
        } else {
            None
        }
    };
    if let Some(t) = text_opt {
        h.emit_text(&t);
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_pointer(ptr: *mut GalAvg32Handle, ev_type: i32, nx: f32, ny: f32, button_id: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(eng) = h.engine.as_mut() else {
        return 0;
    };
    let px = (nx.clamp(0.0, 1.0) * AVG32_WIDTH as f32) as i32;
    let py = (ny.clamp(0.0, 1.0) * AVG32_HEIGHT as f32) as i32;
    eng.mouse_move(px, py);
    if ev_type == 3 {
        eng.mouse_up(button_id == 2);
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_action(ptr: *mut GalAvg32Handle, action: i32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(eng) = h.engine.as_mut() else {
        return 0;
    };
    match action {
        1 => eng.key_down(Key::Enter),
        2 => eng.key_down(Key::Escape),
        3 => eng.wheel(true),
        4 => eng.set_skip(true),
        5 => eng.set_skip(false),
        6 => eng.key_down(Key::Space),
        9 => eng.save(0),
        10 => eng.load(0),
        11 => eng.key_down(Key::Up),
        12 => eng.key_down(Key::Down),
        13 => eng.key_down(Key::Left),
        14 => eng.key_down(Key::Right),
        _ => {}
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_get_frame(
    ptr: *mut GalAvg32Handle,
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
pub extern "C" fn gal_avg32_rs_save(ptr: *mut GalAvg32Handle, slot: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    if let Some(eng) = h.engine.as_mut() {
        eng.save(slot as i32);
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_load_slot(ptr: *mut GalAvg32Handle, slot: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    if let Some(eng) = h.engine.as_mut() {
        eng.load(slot as i32);
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_set_text_hook(ptr: *mut GalAvg32Handle, enabled: bool) {
    if !ptr.is_null() {
        unsafe { (*ptr).text_hook_enabled = enabled; }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_set_encoding(ptr: *mut GalAvg32Handle, encoding: *const c_char) {
    if ptr.is_null() {
        return;
    }
    let h = unsafe { &mut *ptr };
    let enc = cstr_to_string(encoding);
    if !enc.is_empty() && !enc.eq_ignore_ascii_case("auto") {
        h.nls = parse_nls(&enc);
        nls::set(h.nls);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_avg32_rs_last_error(ptr: *const GalAvg32Handle) -> *const c_char {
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
pub extern "C" fn gal_avg32_rs_destroy(ptr: *mut GalAvg32Handle) {
    if ptr.is_null() {
        return;
    }
    let mut boxed = unsafe { Box::from_raw(ptr) };
    if let Some(mut eng) = boxed.engine.take() {
        eng.shutdown();
    }
}

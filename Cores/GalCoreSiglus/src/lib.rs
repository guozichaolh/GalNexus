use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::PathBuf;

use siglus_scene_vm::formats::gameexe::GameexeConfig;
use siglus_scene_vm::host::{SiglusHost, SiglusHostConfig, default_frame_interval_ms};
use siglus_scene_vm::image_manager::ImageManager;
use siglus_scene_vm::render::Renderer;
use siglus_scene_vm::runtime::forms::syscom;
use siglus_scene_vm::runtime::input::{VmKey, VmMouseButton};

pub type TextHookFn = extern "C" fn(speaker: *const c_char, utf8_text: *const c_char, userdata: *mut std::ffi::c_void);
pub type LogHookFn = extern "C" fn(level: i32, msg: *const c_char, userdata: *mut std::ffi::c_void);

pub struct GalSiglusHandle {
    host: Option<SiglusHost>,
    frame_rgba: Vec<u8>,
    width: u32,
    height: u32,
    frame_dirty: bool,
    is_selftest: bool,
    last_speaker: String,
    last_text: String,
    last_error: CString,
    last_global_fp: Option<u64>,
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

fn clean_text(raw: &str) -> String {
    raw.chars()
        .filter(|c| !c.is_control() || *c == '\n')
        .collect::<String>()
        .trim()
        .to_string()
}

impl GalSiglusHandle {
    fn emit_log(&self, level: i32, msg: &str) {
        if let Some(cb) = self.log_cb {
            if let Ok(cs) = CString::new(msg) {
                cb(level, cs.as_ptr(), self.userdata);
            }
        }
    }

    fn emit_text(&mut self, speaker: &str, text: &str) {
        let spk_clean = clean_text(speaker);
        let txt_clean = clean_text(text);
        if !self.text_hook_enabled || txt_clean.is_empty() {
            return;
        }
        if spk_clean == self.last_speaker && txt_clean == self.last_text {
            return;
        }
        self.last_speaker = spk_clean.clone();
        self.last_text = txt_clean.clone();
        if let Some(cb) = self.text_cb {
            if let (Ok(spk), Ok(txt)) = (CString::new(spk_clean), CString::new(txt_clean)) {
                cb(spk.as_ptr(), txt.as_ptr(), self.userdata);
            }
        }
    }

    fn set_error(&mut self, msg: &str) {
        self.emit_log(3, msg);
        self.last_error = CString::new(msg).unwrap_or_else(|_| CString::new("SiglusEngine error").unwrap());
    }

    fn sync_headless_frame(&mut self) {
        let Some(host) = self.host.as_mut() else {
            return;
        };
        let mut renderer = host.renderer_mut();
        let (rgba, w, h, dirty) = renderer.take_headless_frame();
        if dirty && !rgba.is_empty() && w > 0 && h > 0 {
            self.frame_rgba.resize(rgba.len(), 0);
            self.frame_rgba.copy_from_slice(rgba);
            self.width = w;
            self.height = h;
            self.frame_dirty = true;
        }
    }

    fn poll_dialogue_text(&mut self) {
        let extracted = {
            let Some(host) = self.host.as_mut() else {
                return;
            };
            let globals = &host.vm_mut().ctx.globals;
            let mut found: Option<(String, String)> = None;

            for msgbk in globals.msgbk_forms.values() {
                if msgbk.history_cnt > 0 {
                    if let Some(entry) = msgbk.history.get(msgbk.history_last_pos) {
                        if !entry.msg_str.is_empty() {
                            let spk = if !entry.disp_name.is_empty() {
                                entry.disp_name.clone()
                            } else {
                                entry.original_name.clone()
                            };
                            found = Some((spk, entry.msg_str.clone()));
                            break;
                        }
                    }
                }
            }

            if found.is_none() {
                'outer: for stage in globals.stage_forms.values() {
                    for mwnds in stage.mwnd_lists.values() {
                        for mwnd in mwnds {
                            if mwnd.open && !mwnd.msg_text.is_empty() {
                                found = Some((mwnd.name_text.clone(), mwnd.msg_text.clone()));
                                break 'outer;
                            }
                        }
                    }
                }
            }

            found
        };

        if let Some((speaker, msg)) = extracted {
            self.emit_text(&speaker, &msg);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_create(
    default_encoding: *const c_char,
    log_cb: Option<LogHookFn>,
    text_cb: Option<TextHookFn>,
    userdata: *mut std::ffi::c_void,
) -> *mut GalSiglusHandle {
    let _enc = cstr_to_string(default_encoding);
    let h = Box::new(GalSiglusHandle {
        host: None,
        frame_rgba: Vec::new(),
        width: 1280,
        height: 720,
        frame_dirty: false,
        is_selftest: false,
        last_speaker: String::new(),
        last_text: String::new(),
        last_error: CString::new("").unwrap(),
        last_global_fp: None,
        text_hook_enabled: true,
        text_cb,
        log_cb,
        userdata,
    });
    h.emit_log(1, "Initialized GalCoreSiglus (siglus_rs crates/siglus_scene_vm + wgpu Metal)");
    Box::into_raw(h)
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_load(
    ptr: *mut GalSiglusHandle,
    game_root: *const c_char,
    entry_file: *const c_char,
    _encoding_override: *const c_char,
    viewport_width: u32,
    viewport_height: u32,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let root = cstr_to_string(game_root);
    let entry = cstr_to_string(entry_file);

    let is_selftest = root == "__selftest__" || entry.to_ascii_lowercase().contains("selftest");
    if is_selftest {
        let cfg = GameexeConfig::from_text("#SCREEN_SIZE = 1280, 720\n#GAME_NAME = \"GalNexus\"\n");
        let parsed_name = cfg.get_unquoted("GAME_NAME").unwrap_or("");
        if parsed_name != "GalNexus" {
            h.set_error("Siglus GameexeConfig selftest parse mismatch");
            return -10;
        }

        let mut renderer = match Renderer::new_headless_sync(640, 480, 1.0) {
            Ok(r) => r,
            Err(err) => {
                h.set_error(&format!("Siglus wgpu Metal headless init failed: {err:#}"));
                return -10;
            }
        };

        let adapter_name = renderer.adapter_name();
        let images = ImageManager::new(PathBuf::from("."));
        if let Err(err) = renderer.render_sprites(&images, &[]) {
            h.set_error(&format!("Siglus wgpu headless render failed: {err:#}"));
            return -10;
        }
        let (rgba, w, ht, _dirty) = renderer.take_headless_frame();
        if rgba.len() != (w as usize) * (ht as usize) * 4 {
            h.set_error(&format!("Siglus headless frame byte mismatch: {}", rgba.len()));
            return -10;
        }

        h.frame_rgba = rgba.to_vec();
        h.width = w;
        h.height = ht;
        h.frame_dirty = true;
        h.is_selftest = true;
        h.emit_text("", "SiglusEngine wgpu Metal Core Ready");
        h.emit_log(1, &format!("Siglus selftest OK (wgpu adapter='{adapter_name}', {w}x{ht})"));
        return 0;
    }

    let init_w = if viewport_width > 0 { viewport_width.min(1920) } else { 1280 };
    let init_h = if viewport_height > 0 { viewport_height.min(1080) } else { 720 };
    let renderer = match Renderer::new_headless_sync(init_w, init_h, 1.0) {
        Ok(r) => r,
        Err(err) => {
            h.set_error(&format!("Siglus wgpu Metal 初始化失败: {err:#}"));
            return -10;
        }
    };

    let config = SiglusHostConfig::new(PathBuf::from(&root));
    let mut host = match SiglusHost::new_with_renderer_sync(config, renderer) {
        Ok(host) => host,
        Err(err) => {
            h.set_error(&format!("加载 SiglusEngine 游戏失败: {err:#}"));
            return -10;
        }
    };

    let (lw, lh) = host.logical_size();
    let max_w = 1920u32;
    let max_h = 1080u32;
    let scale = ((max_w as f64) / (lw.max(1) as f64))
        .min((max_h as f64) / (lh.max(1) as f64))
        .min(1.0);
    let target_w = ((lw.max(1) as f64) * scale).round().max(1.0) as u32;
    let target_h = ((lh.max(1) as f64) * scale).round().max(1.0) as u32;
    host.resize_with_logical_viewport(target_w, target_h, 1.0, lw, lh, 0, 0, target_w, target_h);

    if let Err(err) = host.step(16) {
        h.emit_log(2, &format!("Siglus initial tick notice: {err:#}"));
    }
    let fp = host.persist_global_if_changed(None);
    h.last_global_fp = Some(fp);
    h.width = target_w;
    h.height = target_h;
    h.is_selftest = false;
    h.host = Some(host);
    h.sync_headless_frame();
    h.poll_dialogue_text();
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_step(ptr: *mut GalSiglusHandle, delta_ms: u64) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    if h.is_selftest {
        return 0;
    }
    let Some(host) = h.host.as_mut() else {
        return -2;
    };
    let dt = default_frame_interval_ms(delta_ms.min(u32::MAX as u64) as u32);
    match host.step(dt) {
        Ok(true) => -9,
        Ok(false) => {
            let next_fp = host.persist_global_if_changed(h.last_global_fp);
            h.last_global_fp = Some(next_fp);
            h.sync_headless_frame();
            h.poll_dialogue_text();
            0
        }
        Err(err) => {
            h.set_error(&format!("SiglusEngine 运行异常: {err:#}"));
            -11
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_pointer(
    ptr: *mut GalSiglusHandle,
    ev_type: i32,
    nx: f32,
    ny: f32,
    button_id: u32,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(host) = h.host.as_mut() else {
        return 0;
    };
    let (lw, lh) = host.logical_size();
    let x = (nx.clamp(0.0, 1.0) as f64) * (lw as f64);
    let y = (ny.clamp(0.0, 1.0) as f64) * (lh as f64);
    let btn = if button_id == 2 { VmMouseButton::Right } else { VmMouseButton::Left };
    match ev_type {
        1 => {
            host.mouse_move(x, y);
            host.mouse_down(btn);
        }
        2 => {
            host.mouse_move(x, y);
        }
        3 => {
            host.mouse_move(x, y);
            host.mouse_up(btn);
        }
        _ => {}
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_action(ptr: *mut GalSiglusHandle, action: i32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(host) = h.host.as_mut() else {
        return 0;
    };
    match action {
        1 => {
            host.key_down(VmKey::Enter);
            host.key_up(VmKey::Enter);
        }
        2 => {
            host.key_down(VmKey::Escape);
            host.key_up(VmKey::Escape);
        }
        3 => {
            host.mouse_wheel(1);
        }
        4 => {
            host.key_down(VmKey::Control);
        }
        5 => {
            host.key_up(VmKey::Control);
        }
        6 => {
            host.key_down(VmKey::Letter('A'));
            host.key_up(VmKey::Letter('A'));
        }
        7 => {
            host.key_down(VmKey::Space);
            host.key_up(VmKey::Space);
        }
        9 => {
            syscom::menu_save_slot(&mut host.vm_mut().ctx, true, 0);
            syscom::write_global_save(&host.vm_mut().ctx);
        }
        10 => {
            syscom::menu_load_slot(&mut host.vm_mut().ctx, true, 0);
        }
        11 => {
            host.key_down(VmKey::ArrowUp);
            host.key_up(VmKey::ArrowUp);
        }
        12 => {
            host.key_down(VmKey::ArrowDown);
            host.key_up(VmKey::ArrowDown);
        }
        13 => {
            host.key_down(VmKey::ArrowLeft);
            host.key_up(VmKey::ArrowLeft);
        }
        14 => {
            host.key_down(VmKey::ArrowRight);
            host.key_up(VmKey::ArrowRight);
        }
        _ => {}
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_key(ptr: *mut GalSiglusHandle, is_down: i32, key_code: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(host) = h.host.as_mut() else {
        return 0;
    };
    let vm_key = match key_code {
        13 => Some(VmKey::Enter),
        27 => Some(VmKey::Escape),
        32 => Some(VmKey::Space),
        0x40000050 => Some(VmKey::ArrowLeft),
        0x40000052 => Some(VmKey::ArrowUp),
        0x4000004F => Some(VmKey::ArrowRight),
        0x40000051 => Some(VmKey::ArrowDown),
        0x400000E1 => Some(VmKey::Shift),
        _ => None,
    };
    if let Some(k) = vm_key {
        if is_down != 0 {
            host.key_down(k);
        } else {
            host.key_up(k);
        }
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_get_frame(
    ptr: *mut GalSiglusHandle,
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
    unsafe {
        if !out_pixels.is_null() {
            *out_pixels = if h.frame_rgba.is_empty() {
                std::ptr::null()
            } else {
                h.frame_rgba.as_ptr()
            };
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
pub extern "C" fn gal_siglus_rs_save(ptr: *mut GalSiglusHandle, slot: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(host) = h.host.as_mut() else {
        return if h.is_selftest { 0 } else { -2 };
    };
    syscom::menu_save_slot(&mut host.vm_mut().ctx, false, slot as usize);
    syscom::write_global_save(&host.vm_mut().ctx);
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_load_slot(ptr: *mut GalSiglusHandle, slot: u32) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let h = unsafe { &mut *ptr };
    let Some(host) = h.host.as_mut() else {
        return -2;
    };
    syscom::menu_load_slot(&mut host.vm_mut().ctx, false, slot as usize);
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_set_text_hook(ptr: *mut GalSiglusHandle, enabled: bool) {
    if ptr.is_null() {
        return;
    }
    unsafe { &mut *ptr }.text_hook_enabled = enabled;
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_set_encoding(ptr: *mut GalSiglusHandle, _encoding: *const c_char) {
    let _ = ptr;
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_siglus_rs_last_error(ptr: *const GalSiglusHandle) -> *const c_char {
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
pub extern "C" fn gal_siglus_rs_destroy(ptr: *mut GalSiglusHandle) {
    if ptr.is_null() {
        return;
    }
    let mut h = unsafe { Box::from_raw(ptr) };
    if let Some(host) = h.host.as_mut() {
        syscom::write_global_save(&host.vm_mut().ctx);
    }
    drop(h);
}

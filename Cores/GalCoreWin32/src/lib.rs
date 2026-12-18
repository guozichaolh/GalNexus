use std::cell::{Cell, RefCell};
use std::collections::{HashMap, VecDeque};
use std::ffi::{CStr, CString, c_char, c_void};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use win32::host::{
    Audio, AudioCallback, File, FileOptions, FileSystem, Host, Message, MessageDetail, MouseButton,
    MouseMessage, ReadDir, ReadDirEntry, Stat, StatKind, Surface, SurfaceOptions, Window,
};
use win32::{ERROR, Machine, RECT, Status, WindowsPath, WindowsPathBuf, trace};
use win32_winapi::encoding::{
    D3dCmd, clear_galnexus_session_hooks, set_active_codepage, set_d3d_command_callback,
    set_mci_command_callback, set_registry_save_path, set_text_hook_callback,
    set_text_raster_callback,
};

unsafe extern "C" {
    fn gal_win32_c_mmap_open(
        path: *const c_char,
        out_data: *mut *const u8,
        out_size: *mut usize,
        out_handle: *mut usize,
    ) -> i32;
    fn gal_win32_c_mmap_close(handle: usize);

    fn gal_win32_c_media_open(
        path: *const c_char,
        out_w: *mut u32,
        out_h: *mut u32,
        out_rate: *mut u32,
        out_ch: *mut u32,
        out_has_video: *mut i32,
        out_has_audio: *mut i32,
    ) -> *mut c_void;
    fn gal_win32_c_media_read_video(
        dec: *mut c_void,
        out_rgba: *mut u8,
        out_cap: usize,
        out_pts: *mut f64,
        out_eof: *mut i32,
    ) -> i32;
    fn gal_win32_c_media_read_audio(
        dec: *mut c_void,
        out_pcm: *mut f32,
        max_frames: u32,
        out_frames: *mut u32,
        out_eof: *mut i32,
    ) -> i32;
    fn gal_win32_c_media_seek(dec: *mut c_void, sec: f64);
    fn gal_win32_c_media_close(dec: *mut c_void);

    fn gal_win32_c_ft_open(font_path: *const c_char) -> *mut c_void;
    fn gal_win32_c_ft_raster_utf8(
        ctx: *mut c_void,
        utf8_text: *const c_char,
        font_px: u32,
        rgba_buf: *mut u8,
        width: u32,
        height: u32,
        x: i32,
        y: i32,
        r: u8,
        g: u8,
        b: u8,
        a: u8,
    ) -> i32;
    fn gal_win32_c_ft_close(ctx: *mut c_void);

    fn gal_blink_create(
        guest_mem: *mut u8,
        guest_mem_len: u64,
        jit_permitted: bool,
        jit_cache_bytes: usize,
    ) -> *mut c_void;
    fn gal_blink_destroy(ctx: *mut c_void);
    fn gal_blink_set_jit_enabled(ctx: *mut c_void, enabled: bool);
    fn gal_blink_run_slice(
        ctx: *mut c_void,
        state: *mut GalBlinkCpuState,
        block_budget: u32,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;
    fn gal_blink_get_stats(
        ctx: *const c_void,
        out_jit_mapped: *mut bool,
        out_jit_bytes: *mut usize,
        out_paths_built: *mut u64,
        out_jit_active: *mut bool,
    );

    fn gal_win32_d3d_create(width: u32, height: u32) -> *mut c_void;
    fn gal_win32_d3d_resize(d: *mut c_void, width: u32, height: u32);
    fn gal_win32_d3d_set_viewport(d: *mut c_void, x: i32, y: i32, w: u32, h: u32);
    fn gal_win32_d3d_clear(d: *mut c_void, argb: u32);
    fn gal_win32_d3d_upload_texture(
        d: *mut c_void,
        tex_id: u32,
        width: u32,
        height: u32,
        rgba: *const u8,
        rgba_len: usize,
    );
    fn gal_win32_d3d_destroy_texture(d: *mut c_void, tex_id: u32);
    fn gal_win32_d3d_draw_vertices(
        d: *mut c_void,
        tex_id: u32,
        verts: *const c_void,
        vert_count: usize,
    );
    fn gal_win32_d3d_present(d: *mut c_void) -> bool;
    fn gal_win32_d3d_dimensions(d: *const c_void, out_w: *mut u32, out_h: *mut u32);
    fn gal_win32_d3d_pixels(d: *const c_void, out_len: *mut usize) -> *const u8;
    fn gal_win32_d3d_is_angle_active(d: *const c_void) -> bool;
    fn gal_win32_d3d_destroy(d: *mut c_void);
}

#[repr(C)]
#[derive(Clone, Copy)]
struct GalBlinkCpuState {
    eax: u32,
    ecx: u32,
    edx: u32,
    ebx: u32,
    esp: u32,
    ebp: u32,
    esi: u32,
    edi: u32,
    eip: u32,
    eflags: u32,
    fs_base: u32,
    xmm: [[u8; 16]; 8],
    fpu_st: [f64; 8],
    fpu_st_top: i32,
    fpu_cw: u16,
    fpu_sw: u16,
    fpu_sync_valid: bool,
}

impl Default for GalBlinkCpuState {
    fn default() -> Self {
        Self {
            eax: 0,
            ecx: 0,
            edx: 0,
            ebx: 0,
            esp: 0,
            ebp: 0,
            esi: 0,
            edi: 0,
            eip: 0,
            eflags: 0x00000202,
            fs_base: 0,
            xmm: [[0u8; 16]; 8],
            fpu_st: [0.0; 8],
            fpu_st_top: 8,
            fpu_cw: 0x037f,
            fpu_sw: 0,
            fpu_sync_valid: false,
        }
    }
}

struct D3dBridgeState {
    d3d_ptr: usize,
    frame: Arc<Mutex<SharedFrameState>>,
    logged_backend: bool,
}

impl Drop for D3dBridgeState {
    fn drop(&mut self) {
        if self.d3d_ptr != 0 {
            unsafe { gal_win32_d3d_destroy(self.d3d_ptr as *mut c_void) };
            self.d3d_ptr = 0;
        }
    }
}

fn handle_d3d_command(state: &Mutex<D3dBridgeState>, shared: &SharedContext, cmd: &D3dCmd<'_>) {
    let mut guard = state.lock().unwrap();
    match cmd {
        D3dCmd::CreateDevice { width, height } => {
            if guard.d3d_ptr != 0 {
                unsafe { gal_win32_d3d_destroy(guard.d3d_ptr as *mut c_void) };
                guard.d3d_ptr = 0;
            }
            let ptr = unsafe { gal_win32_d3d_create(*width, *height) };
            guard.d3d_ptr = ptr as usize;
            if !guard.logged_backend && ptr != 0usize as *mut c_void {
                let angle_ok = unsafe { gal_win32_d3d_is_angle_active(ptr) };
                guard.logged_backend = true;
                shared.log_msg(
                    1,
                    &format!(
                        "Win32 D3D device created ({}x{}, backend={})",
                        width,
                        height,
                        if angle_ok { "ANGLE-Metal-GLES2" } else { "Software-GLES-Fallback" }
                    ),
                );
            }
        }
        D3dCmd::ResetDevice { width, height } => {
            if guard.d3d_ptr != 0 {
                unsafe { gal_win32_d3d_resize(guard.d3d_ptr as *mut c_void, *width, *height) };
            } else {
                guard.d3d_ptr = unsafe { gal_win32_d3d_create(*width, *height) } as usize;
            }
        }
        D3dCmd::DestroyDevice => {
            if guard.d3d_ptr != 0 {
                unsafe { gal_win32_d3d_destroy(guard.d3d_ptr as *mut c_void) };
                guard.d3d_ptr = 0;
            }
        }
        D3dCmd::Clear { argb } => {
            if guard.d3d_ptr != 0 {
                unsafe { gal_win32_d3d_clear(guard.d3d_ptr as *mut c_void, *argb) };
            }
        }
        D3dCmd::SetViewport { x, y, width, height } => {
            if guard.d3d_ptr != 0 {
                unsafe {
                    gal_win32_d3d_set_viewport(guard.d3d_ptr as *mut c_void, *x, *y, *width, *height);
                }
            }
        }
        D3dCmd::UploadTexture { tex_id, width, height, rgba } => {
            if guard.d3d_ptr != 0 {
                unsafe {
                    gal_win32_d3d_upload_texture(
                        guard.d3d_ptr as *mut c_void,
                        *tex_id,
                        *width,
                        *height,
                        rgba.as_ptr(),
                        rgba.len(),
                    );
                }
            }
        }
        D3dCmd::DestroyTexture { tex_id } => {
            if guard.d3d_ptr != 0 {
                unsafe { gal_win32_d3d_destroy_texture(guard.d3d_ptr as *mut c_void, *tex_id) };
            }
        }
        D3dCmd::DrawVertices { tex_id, prim_type: _, vertices } => {
            if guard.d3d_ptr != 0 && !vertices.is_empty() {
                unsafe {
                    gal_win32_d3d_draw_vertices(
                        guard.d3d_ptr as *mut c_void,
                        *tex_id,
                        vertices.as_ptr() as *const c_void,
                        vertices.len(),
                    );
                }
            }
        }
        D3dCmd::Present => {
            if guard.d3d_ptr != 0 && unsafe { gal_win32_d3d_present(guard.d3d_ptr as *mut c_void) } {
                let mut w = 0u32;
                let mut h = 0u32;
                let mut byte_len = 0usize;
                unsafe {
                    gal_win32_d3d_dimensions(guard.d3d_ptr as *const c_void, &mut w, &mut h);
                }
                let px = unsafe { gal_win32_d3d_pixels(guard.d3d_ptr as *const c_void, &mut byte_len) };
                if !px.is_null() && w > 0 && h > 0 && byte_len >= (w as usize * h as usize * 4) {
                    let src = unsafe { std::slice::from_raw_parts(px, (w as usize) * (h as usize) * 4) };
                    let mut fb = guard.frame.lock().unwrap();
                    fb.width = w;
                    fb.height = h;
                    fb.rgba.resize(src.len(), 0);
                    fb.rgba.copy_from_slice(src);
                    fb.dirty = true;
                }
            }
        }
    }
}

fn run_machine_quantum(
    machine: &mut Machine,
    blink_ptr: usize,
    xmm_bank: &mut HashMap<u32, [[u8; 16]; 8]>,
) -> bool {
    if blink_ptr == 0 {
        return machine.run();
    }
    machine.run_with(|cpu, _mem| {
        let mut st = GalBlinkCpuState::default();
        st.eax = cpu.regs.get32(win32::x86::Register::EAX);
        st.ecx = cpu.regs.get32(win32::x86::Register::ECX);
        st.edx = cpu.regs.get32(win32::x86::Register::EDX);
        st.ebx = cpu.regs.get32(win32::x86::Register::EBX);
        st.esp = cpu.regs.get32(win32::x86::Register::ESP);
        st.ebp = cpu.regs.get32(win32::x86::Register::EBP);
        st.esi = cpu.regs.get32(win32::x86::Register::ESI);
        st.edi = cpu.regs.get32(win32::x86::Register::EDI);
        st.eip = cpu.regs.eip;
        st.eflags = cpu.flags.bits() | 0x0000_0202;
        st.fs_base = cpu.regs.fs_addr;
        if let Some(saved_xmm) = xmm_bank.get(&st.fs_base) {
            st.xmm = *saved_xmm;
        }
        st.fpu_st = cpu.fpu.st;
        st.fpu_st_top = cpu.fpu.st_top as i32;
        st.fpu_cw = 0x037f;
        st.fpu_sw = cpu.fpu.status.bits();
        st.fpu_sync_valid = true;

        let mut err_buf = [0u8; 256];
        let step_rc = unsafe {
            gal_blink_run_slice(
                blink_ptr as *mut c_void,
                &mut st,
                256,
                err_buf.as_mut_ptr() as *mut c_char,
                err_buf.len(),
            )
        };

        cpu.regs.set32(win32::x86::Register::EAX, st.eax);
        cpu.regs.set32(win32::x86::Register::ECX, st.ecx);
        cpu.regs.set32(win32::x86::Register::EDX, st.edx);
        cpu.regs.set32(win32::x86::Register::EBX, st.ebx);
        cpu.regs.set32(win32::x86::Register::ESP, st.esp);
        cpu.regs.set32(win32::x86::Register::EBP, st.ebp);
        cpu.regs.set32(win32::x86::Register::ESI, st.esi);
        cpu.regs.set32(win32::x86::Register::EDI, st.edi);
        cpu.regs.eip = st.eip;
        cpu.flags = win32::x86::Flags::from_bits_retain(st.eflags);
        xmm_bank.insert(cpu.regs.fs_addr, st.xmm);
        if st.fpu_sync_valid {
            cpu.fpu.st = st.fpu_st;
            cpu.fpu.st_top = st.fpu_st_top.clamp(0, 8) as usize;
            cpu.fpu.status = win32::x86::FpuStatus::from_bits_retain(st.fpu_sw & !0x3800);
        }

        match step_rc {
            1 /* GAL_BLINK_STEP_SYSENTER */ => {
                cpu.state = win32::x86::CPUState::SysCall;
            }
            2 /* GAL_BLINK_STEP_MAGIC_RETURN */ => {
                cpu.regs.eip = 0xFFFF_FFF0;
            }
            3 /* GAL_BLINK_STEP_ERROR */ => {
                let end = err_buf.iter().position(|&b| b == 0).unwrap_or(err_buf.len());
                let msg = String::from_utf8_lossy(&err_buf[..end]).into_owned();
                cpu.state = win32::x86::CPUState::Error(msg);
            }
            _ => {}
        }
    })
}

pub type LogCb = Option<extern "C" fn(level: i32, msg: *const c_char, userdata: usize)>;
pub type TextCb = Option<extern "C" fn(speaker: *const c_char, text: *const c_char, userdata: usize)>;

const MAX_SURFACE_DIM: u32 = 2048;
const MAX_AUDIO_RING_SECONDS: usize = 2;

/* ========================================================================= */
/* Built-in 8x16 ASCII + CJK Bitmap Fallback Rasterizer + FreeType Hybrid    */
/* ========================================================================= */

struct FontRasterState {
    ft_ctx: usize,
}

impl Drop for FontRasterState {
    fn drop(&mut self) {
        if self.ft_ctx != 0 {
            unsafe { gal_win32_c_ft_close(self.ft_ctx as *mut c_void) };
            self.ft_ctx = 0;
        }
    }
}

fn cstr_to_string(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    let s = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned();
    if s.is_empty() { None } else { Some(s) }
}

fn parse_codepage(enc: Option<&str>) -> u32 {
    let low = enc.unwrap_or("cp932").trim().to_ascii_lowercase();
    match low.as_str() {
        "gbk" | "cp936" | "gb18030" | "gb2312" => 936,
        "big5" | "cp950" => 950,
        "utf-8" | "utf8" | "65001" => 65001,
        "windows-1252" | "cp1252" | "latin1" | "ascii" | "1252" => 1252,
        _ => 932,
    }
}

fn blend_pixel(buf: &mut [u8], width: u32, height: u32, x: i32, y: i32, color: [u8; 4], alpha: u8) {
    if x < 0 || y < 0 || x >= width as i32 || y >= height as i32 || alpha == 0 {
        return;
    }
    let idx = ((y as usize) * (width as usize) + (x as usize)) * 4;
    if idx + 4 > buf.len() {
        return;
    }
    let a = (alpha as u32 * color[3] as u32) / 255;
    let inv = 255u32 - a;
    buf[idx] = ((buf[idx] as u32 * inv + color[0] as u32 * a) / 255) as u8;
    buf[idx + 1] = ((buf[idx + 1] as u32 * inv + color[1] as u32 * a) / 255) as u8;
    buf[idx + 2] = ((buf[idx + 2] as u32 * inv + color[2] as u32 * a) / 255) as u8;
    buf[idx + 3] = 0xFF;
}

fn ascii_5x7_bits(ch: char) -> [u8; 7] {
    match ch {
        ' ' => [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
        '!' => [0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04],
        '"' => [0x0A, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00],
        '+' => [0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00],
        ',' => [0x00, 0x00, 0x00, 0x00, 0x04, 0x04, 0x08],
        '-' => [0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00],
        '.' => [0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x04],
        '/' => [0x01, 0x02, 0x02, 0x04, 0x08, 0x08, 0x10],
        '0' => [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
        '1' => [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
        '2' => [0x0E, 0x11, 0x01, 0x06, 0x08, 0x10, 0x1F],
        '3' => [0x1F, 0x02, 0x04, 0x06, 0x01, 0x11, 0x0E],
        '4' => [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
        '5' => [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
        '6' => [0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E],
        '7' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        '8' => [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
        '9' => [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C],
        ':' => [0x00, 0x04, 0x04, 0x00, 0x04, 0x04, 0x00],
        '?' => [0x0E, 0x11, 0x01, 0x02, 0x04, 0x00, 0x04],
        'A' | 'a' => [0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        'B' | 'b' => [0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E],
        'C' | 'c' => [0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E],
        'D' | 'd' => [0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E],
        'E' | 'e' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F],
        'F' | 'f' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10],
        'G' | 'g' => [0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F],
        'H' | 'h' => [0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        'I' | 'i' => [0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E],
        'J' | 'j' => [0x07, 0x02, 0x02, 0x02, 0x12, 0x12, 0x0C],
        'K' | 'k' => [0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11],
        'L' | 'l' => [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F],
        'M' | 'm' => [0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11],
        'N' | 'n' => [0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11],
        'O' | 'o' => [0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'P' | 'p' => [0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10],
        'Q' | 'q' => [0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D],
        'R' | 'r' => [0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11],
        'S' | 's' => [0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E],
        'T' | 't' => [0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        'U' | 'u' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'V' | 'v' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04],
        'W' | 'w' => [0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11],
        'X' | 'x' => [0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11],
        'Y' | 'y' => [0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04],
        'Z' | 'z' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F],
        _ => [0x1F, 0x11, 0x15, 0x15, 0x15, 0x11, 0x1F],
    }
}

fn draw_builtin_text(
    text: &str,
    font_px: u32,
    rgba_buf: &mut [u8],
    width: u32,
    height: u32,
    x: i32,
    y: i32,
    color: [u8; 4],
) {
    let scale = ((font_px.max(12) + 5) / 10).clamp(1, 4) as i32;
    let mut pen_x = x;
    let mut pen_y = y;

    for ch in text.chars() {
        if ch == '\n' {
            pen_x = x;
            pen_y += 9 * scale;
            continue;
        }
        if ch.is_ascii() {
            let rows = ascii_5x7_bits(ch);
            for (r_idx, row_bits) in rows.iter().enumerate() {
                for c_idx in 0..5 {
                    if (row_bits & (1 << (4 - c_idx))) != 0 {
                        for sy in 0..scale {
                            for sx in 0..scale {
                                blend_pixel(
                                    rgba_buf,
                                    width,
                                    height,
                                    pen_x + c_idx * scale + sx,
                                    pen_y + (r_idx as i32) * scale + sy,
                                    color,
                                    255,
                                );
                            }
                        }
                    }
                }
            }
            pen_x += 6 * scale;
        } else {
            // Deterministic 7x7 CJK/Kana radical stroke pattern when no TTF file is bundled
            let cp = ch as u32;
            for ry in 0..7 {
                let row_seed = (cp.wrapping_mul(2654435761) >> ((ry % 4) * 7)) ^ (ry * 13 + 0x1B);
                let sym = if ry == 0 || ry == 6 || (ry == 3 && (cp & 1) == 0) {
                    0x7F
                } else {
                    (row_seed & 0x55) | 0x41
                };
                for rx in 0..7 {
                    if (sym & (1 << (6 - rx))) != 0 {
                        for sy in 0..scale {
                            for sx in 0..scale {
                                blend_pixel(
                                    rgba_buf,
                                    width,
                                    height,
                                    pen_x + rx * scale + sx,
                                    pen_y + (ry as i32) * scale + sy,
                                    color,
                                    255,
                                );
                            }
                        }
                    }
                }
            }
            pen_x += 8 * scale;
        }
    }
}

/* ========================================================================= */
/* Clean mmap Read-Only File + CoW Save-Overlay FileSystem                   */
/* ========================================================================= */

struct MmapReadFile {
    data: *const u8,
    size: usize,
    handle: usize,
    pos: usize,
    stat: Stat,
}

impl Drop for MmapReadFile {
    fn drop(&mut self) {
        if self.handle != 0 {
            unsafe { gal_win32_c_mmap_close(self.handle) };
            self.handle = 0;
            self.data = std::ptr::null();
        }
    }
}

impl Read for MmapReadFile {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if self.pos >= self.size || buf.is_empty() || self.data.is_null() {
            return Ok(0);
        }
        let avail = self.size - self.pos;
        let n = avail.min(buf.len());
        unsafe {
            std::ptr::copy_nonoverlapping(self.data.add(self.pos), buf.as_mut_ptr(), n);
        }
        self.pos += n;
        Ok(n)
    }
}

impl Write for MmapReadFile {
    fn write(&mut self, _buf: &[u8]) -> std::io::Result<usize> {
        Err(std::io::Error::new(
            std::io::ErrorKind::PermissionDenied,
            "read-only clean mmap handle",
        ))
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Seek for MmapReadFile {
    fn seek(&mut self, pos: SeekFrom) -> std::io::Result<u64> {
        let new_pos: i64 = match pos {
            SeekFrom::Start(o) => o as i64,
            SeekFrom::Current(o) => (self.pos as i64).saturating_add(o),
            SeekFrom::End(o) => (self.size as i64).saturating_add(o),
        };
        if new_pos < 0 {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "negative seek position",
            ));
        }
        self.pos = (new_pos as usize).min(self.size);
        Ok(self.pos as u64)
    }
}

impl File for MmapReadFile {
    fn stat(&self) -> Result<Stat, ERROR> {
        Ok(self.stat.clone())
    }
    fn set_len(&self, _len: u64) -> Result<(), ERROR> {
        Err(ERROR::ACCESS_DENIED)
    }
}

struct OverlayStdFile {
    f: std::fs::File,
}

impl Read for OverlayStdFile {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        self.f.read(buf)
    }
}

impl Write for OverlayStdFile {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.f.write(buf)
    }
    fn flush(&mut self) -> std::io::Result<()> {
        self.f.flush()
    }
}

impl Seek for OverlayStdFile {
    fn seek(&mut self, pos: SeekFrom) -> std::io::Result<u64> {
        self.f.seek(pos)
    }
}

impl File for OverlayStdFile {
    fn stat(&self) -> Result<Stat, ERROR> {
        let meta = self.f.metadata().map_err(ERROR::from)?;
        Ok(meta_to_stat(&meta))
    }
    fn set_len(&self, len: u64) -> Result<(), ERROR> {
        self.f.set_len(len).map_err(ERROR::from)
    }
}

struct VecReadDir {
    entries: Vec<ReadDirEntry>,
    idx: usize,
}

impl ReadDir for VecReadDir {
    fn next(&mut self) -> Result<Option<ReadDirEntry>, ERROR> {
        if self.idx >= self.entries.len() {
            return Ok(None);
        }
        let item = self.entries[self.idx].clone();
        self.idx += 1;
        Ok(Some(item))
    }
}

fn system_time_to_nanos(t: std::time::SystemTime) -> i64 {
    match t.duration_since(std::time::UNIX_EPOCH) {
        Ok(d) => d.as_nanos() as i64,
        Err(e) => -(e.duration().as_nanos() as i64),
    }
}

fn meta_to_stat(meta: &std::fs::Metadata) -> Stat {
    let kind = if meta.is_dir() {
        StatKind::Directory
    } else if meta.is_file() {
        StatKind::File
    } else {
        StatKind::Symlink
    };
    Stat {
        kind,
        size: meta.len(),
        atime: meta.accessed().map_or(0, system_time_to_nanos),
        ctime: meta.created().map_or(0, system_time_to_nanos),
        mtime: meta.modified().map_or(0, system_time_to_nanos),
    }
}

fn normalize_win_components(path: &WindowsPath) -> Vec<String> {
    let raw = String::from_utf8_lossy(path.as_bytes()).into_owned();
    let replaced = raw.replace('\\', "/");
    let mut s = replaced.as_str();
    if let Some(rest) = s.strip_prefix("//?/") {
        s = rest;
    } else if let Some(rest) = s.strip_prefix("//./") {
        s = rest;
    }
    if s.len() >= 2 && s.as_bytes()[1] == b':' {
        s = &s[2..];
    }
    let s = s.trim_start_matches('/');
    let mut comps = Vec::new();
    for part in Path::new(s).components() {
        match part {
            Component::Normal(os) => {
                let p = os.to_string_lossy().into_owned();
                if !p.is_empty() && p != "." {
                    comps.push(p);
                }
            }
            Component::ParentDir => {
                comps.pop();
            }
            _ => {}
        }
    }
    comps
}

fn resolve_case_insensitive(base: &Path, comps: &[String], create_missing: bool) -> PathBuf {
    let mut cur = base.to_path_buf();
    for comp in comps {
        let exact = cur.join(comp);
        if exact.exists() {
            cur = exact;
            continue;
        }
        let mut matched = None;
        if let Ok(rd) = std::fs::read_dir(&cur) {
            for ent in rd.flatten() {
                if let Some(name) = ent.file_name().to_str() {
                    if name.eq_ignore_ascii_case(comp) {
                        matched = Some(ent.path());
                        break;
                    }
                }
            }
        }
        if let Some(found) = matched {
            cur = found;
        } else if create_missing {
            cur = exact;
        } else {
            cur = exact;
        }
    }
    cur
}

/* ========================================================================= */
/* Shared Surface, Audio & Host Implementation                               */
/* ========================================================================= */

#[derive(Default)]
struct SharedFrameState {
    rgba: Vec<u8>,
    width: u32,
    height: u32,
    dirty: bool,
}

struct SharedAudioState {
    ring: VecDeque<f32>,
    source_rate: u32,
}

impl Default for SharedAudioState {
    fn default() -> Self {
        Self {
            ring: VecDeque::new(),
            source_rate: 44100,
        }
    }
}

struct MciMediaSlot {
    dec: usize,
    width: u32,
    height: u32,
    has_video: bool,
    has_audio: bool,
    playing: bool,
    looping: bool,
    video_rgba: Vec<u8>,
    accum_sec: f64,
}

impl Drop for MciMediaSlot {
    fn drop(&mut self) {
        if self.dec != 0 {
            unsafe { gal_win32_c_media_close(self.dec as *mut c_void) };
            self.dec = 0;
        }
    }
}

#[derive(Clone)]
struct SharedContext {
    game_root: PathBuf,
    overlay_root: PathBuf,
    cwd_rel: Arc<Mutex<Vec<String>>>,
    frame: Arc<Mutex<SharedFrameState>>,
    audio: Arc<Mutex<SharedAudioState>>,
    msg_queue: Arc<Mutex<VecDeque<Message>>>,
    has_pending_msg: Arc<AtomicBool>,
    blocked_until_ms: Arc<Mutex<Option<u32>>>,
    waiting_for_msg: Arc<AtomicBool>,
    elapsed_ms: Arc<AtomicU64>,
    primary_hwnd: Arc<AtomicU32>,
    win_width: Arc<AtomicU32>,
    win_height: Arc<AtomicU32>,
    mci_slots: Arc<Mutex<std::collections::HashMap<String, MciMediaSlot>>>,
    logger: LogCb,
    text_cb: TextCb,
    userdata: usize,
    text_hook_enabled: Arc<AtomicBool>,
}

impl SharedContext {
    fn resolve_for_read(&self, win_path: &WindowsPath) -> PathBuf {
        let comps = self.full_components(win_path);
        let ov = resolve_case_insensitive(&self.overlay_root, &comps, false);
        if ov.exists() {
            return ov;
        }
        resolve_case_insensitive(&self.game_root, &comps, false)
    }

    fn resolve_for_write(&self, win_path: &WindowsPath) -> PathBuf {
        let comps = self.full_components(win_path);
        resolve_case_insensitive(&self.overlay_root, &comps, true)
    }

    fn full_components(&self, path: &WindowsPath) -> Vec<String> {
        let raw = String::from_utf8_lossy(path.as_bytes()).into_owned();
        let replaced = raw.replace('\\', "/");
        let is_abs = replaced.starts_with('/')
            || replaced.starts_with("//")
            || (replaced.len() >= 2 && replaced.as_bytes()[1] == b':');
        if is_abs {
            normalize_win_components(path)
        } else {
            let mut full = self.cwd_rel.lock().unwrap().clone();
            full.extend(normalize_win_components(path));
            full
        }
    }

    fn log_msg(&self, level: i32, msg: &str) {
        if let Some(cb) = self.logger {
            if let Ok(c) = CString::new(msg) {
                cb(level, c.as_ptr(), self.userdata);
            }
        }
    }
}

struct GalWin32Window {
    shared: SharedContext,
    hwnd: u32,
}

impl Window for GalWin32Window {
    fn set_title(&self, title: &str) {
        self.shared.primary_hwnd.store(self.hwnd, Ordering::Release);
        self.shared.log_msg(1, &format!("Window[{}]: {}", self.hwnd, title));
    }

    fn set_size(&self, width: u32, height: u32) {
        let w = width.clamp(1, MAX_SURFACE_DIM);
        let h = height.clamp(1, MAX_SURFACE_DIM);
        self.shared.primary_hwnd.store(self.hwnd, Ordering::Release);
        self.shared.win_width.store(w, Ordering::Release);
        self.shared.win_height.store(h, Ordering::Release);
    }

    fn fullscreen(&self) {}
}

struct GalWin32Surface {
    shared: SharedContext,
    width: u32,
    height: u32,
    primary: bool,
    pixels: RefCell<Vec<u8>>,
}

impl Surface for GalWin32Surface {
    fn write_pixels(&self, pixels: &[u8]) {
        let expected = (self.width as usize) * (self.height as usize) * 4;
        let mut dst = self.pixels.borrow_mut();
        if dst.len() != expected {
            dst.resize(expected, 0);
        }
        let n = pixels.len().min(expected);
        dst[..n].copy_from_slice(&pixels[..n]);
    }

    fn show(&self) {
        let src = self.pixels.borrow();
        let (out_w, out_h, out_bytes) = if self.width <= MAX_SURFACE_DIM && self.height <= MAX_SURFACE_DIM {
            (self.width, self.height, src.clone())
        } else {
            let scale = (self.width.max(self.height) as f32) / (MAX_SURFACE_DIM as f32);
            let nw = ((self.width as f32 / scale).round() as u32).max(1);
            let nh = ((self.height as f32 / scale).round() as u32).max(1);
            let mut down = vec![0u8; (nw * nh * 4) as usize];
            for dy in 0..nh {
                let sy = ((dy as u64 * self.height as u64) / nh as u64).min(self.height as u64 - 1) as u32;
                for dx in 0..nw {
                    let sx = ((dx as u64 * self.width as u64) / nw as u64).min(self.width as u64 - 1) as u32;
                    let si = ((sy * self.width + sx) * 4) as usize;
                    let di = ((dy * nw + dx) * 4) as usize;
                    if si + 4 <= src.len() {
                        down[di..di + 4].copy_from_slice(&src[si..si + 4]);
                    }
                }
            }
            (nw, nh, down)
        };
        let mut frame = self.shared.frame.lock().unwrap();
        if self.primary || frame.rgba.is_empty() {
            frame.width = out_w;
            frame.height = out_h;
            frame.rgba = out_bytes;
            frame.dirty = true;
        }
    }

    fn bit_blt(&self, dst_rect: &RECT, src: &dyn Surface, src_rect: &RECT) {
        let src_surf = unsafe { &*(src as *const dyn Surface as *const GalWin32Surface) };
        let src_buf = src_surf.pixels.borrow();
        let mut dst_buf = self.pixels.borrow_mut();
        let dst_w = (dst_rect.right - dst_rect.left).max(0);
        let dst_h = (dst_rect.bottom - dst_rect.top).max(0);
        let src_w = (src_rect.right - src_rect.left).max(1);
        let src_h = (src_rect.bottom - src_rect.top).max(1);

        for dy in 0..dst_h {
            let ty = dst_rect.top + dy;
            if ty < 0 || ty >= self.height as i32 {
                continue;
            }
            let sy = src_rect.top + (dy * src_h) / dst_h;
            if sy < 0 || sy >= src_surf.height as i32 {
                continue;
            }
            for dx in 0..dst_w {
                let tx = dst_rect.left + dx;
                if tx < 0 || tx >= self.width as i32 {
                    continue;
                }
                let sx = src_rect.left + (dx * src_w) / dst_w;
                if sx < 0 || sx >= src_surf.width as i32 {
                    continue;
                }
                let si = ((sy as usize) * (src_surf.width as usize) + (sx as usize)) * 4;
                let di = ((ty as usize) * (self.width as usize) + (tx as usize)) * 4;
                if si + 4 <= src_buf.len() && di + 4 <= dst_buf.len() {
                    dst_buf[di..di + 4].copy_from_slice(&src_buf[si..si + 4]);
                }
            }
        }
    }
}

struct GalWin32Audio {
    shared: SharedContext,
    sample_rate: u32,
    pos_samples: usize,
    callback: AudioCallback,
}

impl Audio for GalWin32Audio {
    fn write(&mut self, buf: &[u8]) {
        let frames = buf.len() / 2;
        if frames > 0 {
            let mut st = self.shared.audio.lock().unwrap();
            st.source_rate = self.sample_rate.max(8000);
            let max_ring = (st.source_rate as usize) * 2 * MAX_AUDIO_RING_SECONDS;
            for chunk in buf.chunks_exact(2) {
                let s = i16::from_le_bytes([chunk[0], chunk[1]]) as f32 / 32768.0;
                st.ring.push_back(s);
                st.ring.push_back(s);
            }
            while st.ring.len() > max_ring {
                st.ring.pop_front();
                st.ring.pop_front();
            }
            self.pos_samples += frames;
        }
        (self.callback)();
    }

    fn pos(&mut self) -> usize {
        self.pos_samples
    }
}

struct GalWin32Host {
    shared: SharedContext,
}

impl FileSystem for GalWin32Host {
    fn current_dir(&self) -> Result<WindowsPathBuf, ERROR> {
        let rel = self.shared.cwd_rel.lock().unwrap();
        if rel.is_empty() {
            Ok(WindowsPathBuf::from("C:\\"))
        } else {
            Ok(WindowsPathBuf::from(format!("C:\\{}", rel.join("\\"))))
        }
    }

    fn open(
        &self,
        path: &WindowsPath,
        options: FileOptions,
    ) -> Result<Box<dyn File>, ERROR> {
        let wants_write = options.write || options.truncate || options.create || options.create_new;
        if !wants_write {
            let resolved = self.shared.resolve_for_read(path);
            let meta = std::fs::metadata(&resolved).map_err(ERROR::from)?;
            let cpath = CString::new(resolved.to_string_lossy().as_bytes())
                .map_err(|_| ERROR::INVALID_PARAMETER)?;
            let mut data: *const u8 = std::ptr::null();
            let mut size: usize = 0;
            let mut handle: usize = 0;
            let rc = unsafe { gal_win32_c_mmap_open(cpath.as_ptr(), &mut data, &mut size, &mut handle) };
            if rc == 0 {
                return Ok(Box::new(MmapReadFile {
                    data,
                    size,
                    handle,
                    pos: 0,
                    stat: meta_to_stat(&meta),
                }));
            }
            // Empty files cannot be mmap-mapped with size 0 on all paths; fall back cleanly.
            let f = std::fs::File::options().read(true).open(&resolved).map_err(ERROR::from)?;
            return Ok(Box::new(OverlayStdFile { f }));
        }

        let dst = self.shared.resolve_for_write(path);
        if let Some(parent) = dst.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        if !dst.exists() && !options.truncate && !options.create_new {
            let ro = self.shared.resolve_for_read(path);
            if ro.is_file() {
                let _ = std::fs::copy(&ro, &dst);
            }
        }
        let f = std::fs::File::options()
            .read(options.read)
            .write(options.write)
            .truncate(options.truncate)
            .create(options.create)
            .create_new(options.create_new)
            .open(&dst)
            .map_err(ERROR::from)?;
        Ok(Box::new(OverlayStdFile { f }))
    }

    fn stat(&self, path: &WindowsPath) -> Result<Stat, ERROR> {
        let resolved = self.shared.resolve_for_read(path);
        let meta = std::fs::metadata(&resolved).map_err(ERROR::from)?;
        Ok(meta_to_stat(&meta))
    }

    fn read_dir(&self, path: &WindowsPath) -> Result<Box<dyn ReadDir>, ERROR> {
        let resolved = self.shared.resolve_for_read(path);
        let meta = std::fs::metadata(&resolved).map_err(ERROR::from)?;
        let mut entries = Vec::new();
        if meta.is_dir() {
            let rd = std::fs::read_dir(&resolved).map_err(ERROR::from)?;
            for item in rd.flatten() {
                if let Ok(m) = item.metadata() {
                    entries.push(ReadDirEntry {
                        name: item.file_name().to_string_lossy().into_owned(),
                        stat: meta_to_stat(&m),
                    });
                }
            }
        } else if let Some(name) = resolved.file_name() {
            entries.push(ReadDirEntry {
                name: name.to_string_lossy().into_owned(),
                stat: meta_to_stat(&meta),
            });
        }
        Ok(Box::new(VecReadDir { entries, idx: 0 }))
    }

    fn create_dir(&self, path: &WindowsPath) -> Result<(), ERROR> {
        let dst = self.shared.resolve_for_write(path);
        std::fs::create_dir_all(&dst).map_err(ERROR::from)
    }

    fn remove_file(&self, path: &WindowsPath) -> Result<(), ERROR> {
        let dst = self.shared.resolve_for_write(path);
        std::fs::remove_file(&dst).map_err(ERROR::from)
    }

    fn remove_dir(&self, path: &WindowsPath) -> Result<(), ERROR> {
        let dst = self.shared.resolve_for_write(path);
        std::fs::remove_dir(&dst).map_err(ERROR::from)
    }
}

impl Host for GalWin32Host {
    fn exit(&self, _status: u32) {}

    fn ticks(&self) -> u32 {
        self.shared.elapsed_ms.load(Ordering::Acquire) as u32
    }

    fn system_time(&self) -> chrono::DateTime<chrono::Local> {
        chrono::Local::now()
    }

    fn get_message(&self) -> Option<Message> {
        let mut q = self.shared.msg_queue.lock().unwrap();
        let msg = q.pop_front();
        if q.is_empty() {
            self.shared.has_pending_msg.store(false, Ordering::Release);
        }
        msg
    }

    fn block(&self, wait: Option<u32>) -> bool {
        match wait {
            Some(until) => {
                let now = self.ticks();
                if now.wrapping_sub(until) < 0x8000_0000 {
                    true
                } else {
                    *self.shared.blocked_until_ms.lock().unwrap() = Some(until);
                    false
                }
            }
            None => {
                if self.shared.has_pending_msg.load(Ordering::Acquire) {
                    true
                } else {
                    self.shared.waiting_for_msg.store(true, Ordering::Release);
                    false
                }
            }
        }
    }

    fn stdout(&self, buf: &[u8]) {
        let s = String::from_utf8_lossy(buf);
        self.shared.log_msg(0, &format!("[stdout] {}", s.trim_end()));
    }

    fn create_window(&self, hwnd: u32) -> Box<dyn Window> {
        self.shared.primary_hwnd.store(hwnd, Ordering::Release);
        Box::new(GalWin32Window {
            shared: self.shared.clone(),
            hwnd,
        })
    }

    fn create_surface(&self, _hwnd: u32, opts: &SurfaceOptions) -> Box<dyn Surface> {
        let w = opts.width.clamp(1, MAX_SURFACE_DIM * 2);
        let h = opts.height.clamp(1, MAX_SURFACE_DIM * 2);
        Box::new(GalWin32Surface {
            shared: self.shared.clone(),
            width: w,
            height: h,
            primary: opts.primary,
            pixels: RefCell::new(vec![0u8; (w as usize) * (h as usize) * 4]),
        })
    }

    fn init_audio(&self, sample_rate: u32, callback: AudioCallback) -> Box<dyn Audio> {
        Box::new(GalWin32Audio {
            shared: self.shared.clone(),
            sample_rate: sample_rate.max(8000),
            pos_samples: 0,
            callback,
        })
    }
}

/* ========================================================================= */
/* MCI Command Parser & FFmpeg Execution                                     */
/* ========================================================================= */

fn split_mci_tokens(cmd: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut in_quotes = false;
    for ch in cmd.chars() {
        match ch {
            '"' => in_quotes = !in_quotes,
            c if c.is_whitespace() && !in_quotes => {
                if !cur.is_empty() {
                    out.push(std::mem::take(&mut cur));
                }
            }
            c => cur.push(c),
        }
    }
    if !cur.is_empty() {
        out.push(cur);
    }
    out
}

fn handle_mci_command(shared: &SharedContext, cmd: &str) -> u32 {
    let tokens = split_mci_tokens(cmd);
    if tokens.is_empty() {
        return 0;
    }
    let verb = tokens[0].to_ascii_lowercase();
    match verb.as_str() {
        "open" if tokens.len() >= 2 => {
            let target = &tokens[1];
            let mut alias = target.to_ascii_lowercase();
            let mut i = 2;
            while i + 1 < tokens.len() {
                if tokens[i].eq_ignore_ascii_case("alias") {
                    alias = tokens[i + 1].to_ascii_lowercase();
                    i += 2;
                } else {
                    i += 1;
                }
            }
            let host_path = shared.resolve_for_read(WindowsPath::new(target));
            if host_path.is_file() {
                if let Ok(cpath) = CString::new(host_path.to_string_lossy().as_bytes()) {
                    let (mut w, mut h, mut rate, mut ch, mut hv, mut ha) = (0u32, 0u32, 0u32, 0u32, 0i32, 0i32);
                    let dec = unsafe {
                        gal_win32_c_media_open(
                            cpath.as_ptr(),
                            &mut w,
                            &mut h,
                            &mut rate,
                            &mut ch,
                            &mut hv,
                            &mut ha,
                        )
                    };
                    if !dec.is_null() {
                        shared.mci_slots.lock().unwrap().insert(
                            alias,
                            MciMediaSlot {
                                dec: dec as usize,
                                width: w,
                                height: h,
                                has_video: hv != 0,
                                has_audio: ha != 0,
                                playing: false,
                                looping: false,
                                video_rgba: if hv != 0 && w > 0 && h > 0 {
                                    vec![0u8; (w as usize) * (h as usize) * 4]
                                } else {
                                    Vec::new()
                                },
                                accum_sec: 0.0,
                            },
                        );
                    }
                }
            }
            0
        }
        "play" if tokens.len() >= 2 => {
            let alias = tokens[1].to_ascii_lowercase();
            let repeat = tokens.iter().any(|t| t.eq_ignore_ascii_case("repeat"));
            if let Some(slot) = shared.mci_slots.lock().unwrap().get_mut(&alias) {
                slot.playing = true;
                slot.looping = repeat;
            }
            0
        }
        "stop" | "pause" if tokens.len() >= 2 => {
            let alias = tokens[1].to_ascii_lowercase();
            if let Some(slot) = shared.mci_slots.lock().unwrap().get_mut(&alias) {
                slot.playing = false;
            }
            0
        }
        "resume" if tokens.len() >= 2 => {
            let alias = tokens[1].to_ascii_lowercase();
            if let Some(slot) = shared.mci_slots.lock().unwrap().get_mut(&alias) {
                slot.playing = true;
            }
            0
        }
        "close" => {
            let mut map = shared.mci_slots.lock().unwrap();
            if tokens.len() >= 2 && !tokens[1].eq_ignore_ascii_case("all") {
                map.remove(&tokens[1].to_ascii_lowercase());
            } else {
                map.clear();
            }
            0
        }
        _ => {
            shared.log_msg(0, &format!("[MCI] {}", cmd));
            0
        }
    }
}

/* ========================================================================= */
/* GalWin32Handle Lifecycle & C FFI Entry Points                             */
/* ========================================================================= */

pub struct GalWin32Handle {
    save_dir: String,
    font_dir: String,
    default_encoding: String,
    logger: LogCb,
    text_cb: TextCb,
    userdata: usize,
    text_hook_enabled: Arc<AtomicBool>,
    jit_available: Cell<bool>,
    jit_enabled: Cell<bool>,
    jit_limit_mb: Cell<u32>,
    machine: Option<Box<Machine>>,
    shared: Option<SharedContext>,
    font_raster: Option<Arc<FontRasterState>>,
    blink_ctx: usize,
    d3d_state: Option<Arc<Mutex<D3dBridgeState>>>,
    xmm_bank: HashMap<u32, [[u8; 16]; 8]>,
    last_error: Option<CString>,
    exited: bool,
}

fn find_first_font_in_dir(dir: &Path) -> Option<PathBuf> {
    let rd = std::fs::read_dir(dir).ok()?;
    for entry in rd.flatten() {
        let p = entry.path();
        if let Some(ext) = p.extension().and_then(|e| e.to_str()) {
            if matches!(ext.to_ascii_lowercase().as_str(), "ttf" | "otf" | "ttc") {
                return Some(p);
            }
        }
    }
    None
}

fn find_entry_exe(game_root: &Path, entry_override: Option<&str>) -> Option<PathBuf> {
    if let Some(ent) = entry_override {
        let candidate = Path::new(ent);
        if candidate.is_file() {
            return Some(candidate.to_path_buf());
        }
        let joined = game_root.join(ent);
        if joined.is_file() {
            return Some(joined);
        }
    }
    let mut fallbacks = Vec::new();
    let mut primary = Vec::new();
    if let Ok(rd) = std::fs::read_dir(game_root) {
        for entry in rd.flatten() {
            let p = entry.path();
            if p.extension()
                .and_then(|e| e.to_str())
                .map(|e| e.eq_ignore_ascii_case("exe"))
                .unwrap_or(false)
            {
                let name = p
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("")
                    .to_ascii_lowercase();
                if name.starts_with("unins") || name.starts_with("setup") || name.starts_with("config") {
                    fallbacks.push(p);
                } else {
                    primary.push(p);
                }
            }
        }
    }
    primary.sort();
    fallbacks.sort();
    primary.into_iter().next().or_else(|| fallbacks.into_iter().next())
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_create(
    default_encoding: *const c_char,
    save_dir: *const c_char,
    font_dir: *const c_char,
    log_cb: LogCb,
    text_cb: TextCb,
    userdata: usize,
) -> *mut GalWin32Handle {
    let h = Box::new(GalWin32Handle {
        save_dir: cstr_to_string(save_dir).unwrap_or_else(|| "/tmp/galwin32_saves".to_string()),
        font_dir: cstr_to_string(font_dir).unwrap_or_default(),
        default_encoding: cstr_to_string(default_encoding).unwrap_or_else(|| "shift_jis".to_string()),
        logger: log_cb,
        text_cb,
        userdata,
        text_hook_enabled: Arc::new(AtomicBool::new(true)),
        jit_available: Cell::new(false),
        jit_enabled: Cell::new(false),
        jit_limit_mb: Cell::new(32),
        machine: None,
        shared: None,
        font_raster: None,
        blink_ctx: 0,
        d3d_state: None,
        xmm_bank: HashMap::new(),
        last_error: None,
        exited: false,
    });
    Box::into_raw(h)
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_load(
    ptr: *mut GalWin32Handle,
    game_root: *const c_char,
    entry_file: *const c_char,
    encoding_override: *const c_char,
    custom_font_path: *const c_char,
    viewport_width: u32,
    viewport_height: u32,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let handle = unsafe { &mut *ptr };
    let Some(root_str) = cstr_to_string(game_root) else {
        handle.last_error = CString::new("missing game_root_path").ok();
        return -1;
    };
    let root_path = PathBuf::from(&root_str);
    let entry_opt = cstr_to_string(entry_file);
    let Some(exe_path) = find_entry_exe(&root_path, entry_opt.as_deref()) else {
        handle.last_error = CString::new("no executable (.exe) found in game directory").ok();
        return -10;
    };
    let rel_exe = exe_path
        .strip_prefix(&root_path)
        .unwrap_or(exe_path.as_path())
        .to_string_lossy()
        .replace('/', "\\");

    let overlay_root = PathBuf::from(&handle.save_dir).join("win32_overlay");
    let _ = std::fs::create_dir_all(&overlay_root);
    let reg_path = PathBuf::from(&handle.save_dir).join("win32_registry.dat");

    let enc_str = cstr_to_string(encoding_override).unwrap_or_else(|| handle.default_encoding.clone());
    set_active_codepage(parse_codepage(Some(&enc_str)));
    set_registry_save_path(Some(reg_path.to_string_lossy().into_owned()));

    let custom_font = cstr_to_string(custom_font_path).map(PathBuf::from).or_else(|| {
        if handle.font_dir.is_empty() {
            None
        } else {
            find_first_font_in_dir(Path::new(&handle.font_dir))
        }
    });
    let ft_ctx = custom_font
        .and_then(|p| CString::new(p.to_string_lossy().as_bytes()).ok())
        .map(|cs| unsafe { gal_win32_c_ft_open(cs.as_ptr()) as usize })
        .unwrap_or(0);
    let font_state = Arc::new(FontRasterState { ft_ctx });
    handle.font_raster = Some(font_state.clone());

    let shared = SharedContext {
        game_root: root_path,
        overlay_root,
        cwd_rel: Arc::new(Mutex::new(Vec::new())),
        frame: Arc::new(Mutex::new(SharedFrameState {
            rgba: Vec::new(),
            width: viewport_width.max(640),
            height: viewport_height.max(480),
            dirty: false,
        })),
        audio: Arc::new(Mutex::new(SharedAudioState::default())),
        msg_queue: Arc::new(Mutex::new(VecDeque::new())),
        has_pending_msg: Arc::new(AtomicBool::new(false)),
        blocked_until_ms: Arc::new(Mutex::new(None)),
        waiting_for_msg: Arc::new(AtomicBool::new(false)),
        elapsed_ms: Arc::new(AtomicU64::new(0)),
        primary_hwnd: Arc::new(AtomicU32::new(0)),
        win_width: Arc::new(AtomicU32::new(viewport_width.max(640))),
        win_height: Arc::new(AtomicU32::new(viewport_height.max(480))),
        mci_slots: Arc::new(Mutex::new(std::collections::HashMap::new())),
        logger: handle.logger,
        text_cb: handle.text_cb,
        userdata: handle.userdata,
        text_hook_enabled: handle.text_hook_enabled.clone(),
    };

    let text_shared = shared.clone();
    set_text_hook_callback(Some(Box::new(move |utf8_text| {
        if !text_shared.text_hook_enabled.load(Ordering::Acquire) {
            return;
        }
        if let Some(cb) = text_shared.text_cb {
            if let Ok(ct) = CString::new(utf8_text) {
                let empty = CString::new("").unwrap();
                cb(empty.as_ptr(), ct.as_ptr(), text_shared.userdata);
            }
        }
    })));

    set_text_raster_callback(Some(Box::new(move |text, px, rgba, w, h, x, y, color| {
        let mut drew_ft = false;
        if font_state.ft_ctx != 0 {
            if let Ok(ctext) = CString::new(text) {
                let rc = unsafe {
                    gal_win32_c_ft_raster_utf8(
                        font_state.ft_ctx as *mut c_void,
                        ctext.as_ptr(),
                        px,
                        rgba.as_mut_ptr(),
                        w,
                        h,
                        x,
                        y,
                        color[0],
                        color[1],
                        color[2],
                        color[3],
                    )
                };
                drew_ft = rc == 0;
            }
        }
        if !drew_ft {
            draw_builtin_text(text, px, rgba, w, h, x, y, color);
        }
    })));

    let mci_shared = shared.clone();
    set_mci_command_callback(Some(Box::new(move |cmd| handle_mci_command(&mci_shared, cmd))));

    let d3d_state = Arc::new(Mutex::new(D3dBridgeState {
        d3d_ptr: 0,
        frame: shared.frame.clone(),
        logged_backend: false,
    }));
    let d3d_cb_state = d3d_state.clone();
    let d3d_shared = shared.clone();
    set_d3d_command_callback(Some(Arc::new(move |cmd| {
        handle_d3d_command(&d3d_cb_state, &d3d_shared, cmd);
    })));
    handle.d3d_state = Some(d3d_state);

    trace::set_scheme("-");
    let mut machine = Box::new(Machine::new(Box::new(GalWin32Host {
        shared: shared.clone(),
    })));
    machine.set_audio(true);

    let jit_permitted = handle.jit_available.get() && handle.jit_enabled.get();
    let cache_mb = handle.jit_limit_mb.get().clamp(8, 48) as usize;
    let blink_ptr = unsafe {
        gal_blink_create(
            machine.memory.imp.as_ptr() as *mut u8,
            machine.memory.imp.len() as u64,
            jit_permitted,
            cache_mb * 1024 * 1024,
        )
    } as usize;
    if handle.blink_ctx != 0 {
        unsafe { gal_blink_destroy(handle.blink_ctx as *mut c_void) };
    }
    handle.blink_ctx = blink_ptr;
    handle.xmm_bank.clear();

    let win_cmd = format!("C:\\{}", rel_exe);
    machine.start_exe(win_cmd, None);

    // Advance PE loader / import resolution until image_base is mapped or an error surfaces.
    for _ in 0..20_000 {
        if win32::kernel32::get_state(&*machine).image_base != 0 {
            break;
        }
        if !run_machine_quantum(&mut machine, blink_ptr, &mut handle.xmm_bank) {
            if let Status::Error { message } = &machine.emu.status {
                handle.last_error = CString::new(message.as_str()).ok();
                return -10;
            }
            break;
        }
    }

    if let Status::Error { message } = &machine.emu.status {
        handle.last_error = CString::new(message.as_str()).ok();
        return -10;
    }

    let mut b_mapped = false;
    let mut b_bytes = 0usize;
    let mut b_paths = 0u64;
    let mut b_active = false;
    if blink_ptr != 0 {
        unsafe {
            gal_blink_get_stats(
                blink_ptr as *const c_void,
                &mut b_mapped,
                &mut b_bytes,
                &mut b_paths,
                &mut b_active,
            );
        }
    }
    shared.log_msg(
        1,
        &format!(
            "Loaded Win32 PE: {} (BlinkJIT={}, Mapped={}, RingMB={}, Active={}, ReqJIT={})",
            rel_exe,
            jit_permitted,
            b_mapped,
            b_bytes / (1024 * 1024),
            b_active,
            handle.jit_limit_mb.get()
        ),
    );
    handle.machine = Some(machine);
    handle.shared = Some(shared);
    handle.exited = false;
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_step(ptr: *mut GalWin32Handle, delta_ms: u64) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let handle = unsafe { &mut *ptr };
    if handle.exited {
        return -9;
    }
    let (Some(machine), Some(shared)) = (handle.machine.as_mut(), handle.shared.as_ref()) else {
        return -2;
    };

    let now = shared
        .elapsed_ms
        .fetch_add(delta_ms.max(1), Ordering::AcqRel)
        .wrapping_add(delta_ms.max(1));

    let mut should_unblock = false;
    {
        let mut until_guard = shared.blocked_until_ms.lock().unwrap();
        if let Some(until) = *until_guard {
            if (now as u32).wrapping_sub(until) < 0x8000_0000 {
                *until_guard = None;
                should_unblock = true;
            }
        }
    }
    if shared.has_pending_msg.load(Ordering::Acquire) && shared.waiting_for_msg.swap(false, Ordering::AcqRel) {
        should_unblock = true;
    }
    if should_unblock {
        machine.unblock_all();
    }

    for _ in 0..150_000 {
        if !run_machine_quantum(machine, handle.blink_ctx, &mut handle.xmm_bank) {
            match &machine.emu.status {
                Status::Blocked => {
                    // Check if audio/timer woke another CPU or deadline passed during long burst
                    let cur_ticks = shared.elapsed_ms.load(Ordering::Acquire) as u32;
                    let woke = {
                        let mut ug = shared.blocked_until_ms.lock().unwrap();
                        if let Some(until) = *ug {
                            if cur_ticks.wrapping_sub(until) < 0x8000_0000 {
                                *ug = None;
                                true
                            } else {
                                false
                            }
                        } else {
                            false
                        }
                    };
                    if woke {
                        machine.unblock_all();
                        continue;
                    }
                    break;
                }
                Status::Exit(_) => {
                    handle.exited = true;
                    return -9;
                }
                Status::Error { message } => {
                    handle.last_error = CString::new(message.as_str()).ok();
                    return -11;
                }
                Status::DebugBreak => {
                    machine.unblock_all();
                }
                Status::Running => {}
            }
        }
    }

    // Advance any active FFmpeg MCI video streams
    let dt_sec = (delta_ms.max(1) as f64) / 1000.0;
    let mut slots = shared.mci_slots.lock().unwrap();
    for slot in slots.values_mut() {
        if !slot.playing || !slot.has_video || slot.dec == 0 || slot.video_rgba.is_empty() {
            continue;
        }
        slot.accum_sec += dt_sec;
        let mut pts = 0.0f64;
        let mut eof = 0i32;
        if unsafe {
            gal_win32_c_media_read_video(
                slot.dec as *mut c_void,
                slot.video_rgba.as_mut_ptr(),
                slot.video_rgba.len(),
                &mut pts,
                &mut eof,
            )
        } == 0
            && eof == 0
        {
            let mut frame = shared.frame.lock().unwrap();
            frame.width = slot.width;
            frame.height = slot.height;
            frame.rgba = slot.video_rgba.clone();
            frame.dirty = true;
        } else if eof != 0 {
            if slot.looping {
                unsafe { gal_win32_c_media_seek(slot.dec as *mut c_void, 0.0) };
                slot.accum_sec = 0.0;
            } else {
                slot.playing = false;
            }
        }
    }

    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_pointer(
    ptr: *mut GalWin32Handle,
    ev_type: i32,
    nx: f32,
    ny: f32,
    button_id: u32,
) -> i32 {
    if ptr.is_null() {
        return 0;
    }
    let handle = unsafe { &mut *ptr };
    let Some(shared) = handle.shared.as_ref() else {
        return 0;
    };
    let w = shared.win_width.load(Ordering::Acquire).max(1) as f32;
    let h = shared.win_height.load(Ordering::Acquire).max(1) as f32;
    let x = (nx.clamp(0.0, 1.0) * w) as u32;
    let y = (ny.clamp(0.0, 1.0) * h) as u32;
    let hwnd = shared.primary_hwnd.load(Ordering::Acquire);
    let time = shared.elapsed_ms.load(Ordering::Acquire) as u32;

    let (down, button) = match ev_type {
        1 => (true, if button_id == 2 { MouseButton::Right } else { MouseButton::Left }),
        2 => (false, MouseButton::None),
        3 => (false, if button_id == 2 { MouseButton::Right } else { MouseButton::Left }),
        _ => return 0,
    };

    shared.msg_queue.lock().unwrap().push_back(Message {
        hwnd,
        detail: MessageDetail::Mouse(MouseMessage { down, button, x, y }),
        time,
    });
    shared.has_pending_msg.store(true, Ordering::Release);
    if let Some(m) = handle.machine.as_mut() {
        if shared.waiting_for_msg.swap(false, Ordering::AcqRel) {
            m.unblock_all();
        }
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_action(ptr: *mut GalWin32Handle, action: i32) -> i32 {
    if ptr.is_null() {
        return 0;
    }
    let handle = unsafe { &mut *ptr };
    let Some(shared) = handle.shared.as_ref() else {
        return 0;
    };
    let hwnd = shared.primary_hwnd.load(Ordering::Acquire);
    let time = shared.elapsed_ms.load(Ordering::Acquire) as u32;
    let x = shared.win_width.load(Ordering::Acquire) / 2;
    let y = shared.win_height.load(Ordering::Acquire) / 2;

    let mut q = shared.msg_queue.lock().unwrap();
    match action {
        1 => {
            q.push_back(Message {
                hwnd,
                detail: MessageDetail::Mouse(MouseMessage {
                    down: true,
                    button: MouseButton::Left,
                    x,
                    y,
                }),
                time,
            });
            q.push_back(Message {
                hwnd,
                detail: MessageDetail::Mouse(MouseMessage {
                    down: false,
                    button: MouseButton::Left,
                    x,
                    y,
                }),
                time: time + 16,
            });
        }
        2 => {
            q.push_back(Message {
                hwnd,
                detail: MessageDetail::Mouse(MouseMessage {
                    down: true,
                    button: MouseButton::Right,
                    x,
                    y,
                }),
                time,
            });
            q.push_back(Message {
                hwnd,
                detail: MessageDetail::Mouse(MouseMessage {
                    down: false,
                    button: MouseButton::Right,
                    x,
                    y,
                }),
                time: time + 16,
            });
        }
        8 => {
            let mut slots = shared.mci_slots.lock().unwrap();
            for s in slots.values_mut() {
                s.playing = false;
            }
        }
        _ => return 0,
    }
    drop(q);
    shared.has_pending_msg.store(true, Ordering::Release);
    if let Some(m) = handle.machine.as_mut() {
        if shared.waiting_for_msg.swap(false, Ordering::AcqRel) {
            m.unblock_all();
        }
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_key(_ptr: *mut GalWin32Handle, _is_down: i32, _key_code: u32) -> i32 {
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_get_frame(
    ptr: *mut GalWin32Handle,
    out_pixels: *mut *const c_void,
    out_w: *mut u32,
    out_h: *mut u32,
    out_stride: *mut u32,
    out_dirty: *mut bool,
) -> i32 {
    if ptr.is_null() {
        return -1;
    }
    let handle = unsafe { &mut *ptr };
    if let Some(shared) = handle.shared.as_ref() {
        let mut frame = shared.frame.lock().unwrap();
        if !out_pixels.is_null() {
            unsafe {
                *out_pixels = if frame.rgba.is_empty() {
                    std::ptr::null()
                } else {
                    frame.rgba.as_ptr() as *const c_void
                };
            }
        }
        if !out_w.is_null() {
            unsafe { *out_w = frame.width };
        }
        if !out_h.is_null() {
            unsafe { *out_h = frame.height };
        }
        if !out_stride.is_null() {
            unsafe { *out_stride = frame.width * 4 };
        }
        if !out_dirty.is_null() {
            unsafe { *out_dirty = frame.dirty };
        }
        frame.dirty = false;
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_audio(
    ptr: *mut GalWin32Handle,
    out_pcm: *mut f32,
    frame_count: u32,
    sample_rate: u32,
    channels: u32,
) -> u32 {
    if ptr.is_null() || out_pcm.is_null() || frame_count == 0 {
        return 0;
    }
    let handle = unsafe { &mut *ptr };
    let Some(shared) = handle.shared.as_ref() else {
        return 0;
    };
    let out_ch = channels.clamp(1, 2) as usize;
    let out_slice = unsafe { std::slice::from_raw_parts_mut(out_pcm, frame_count as usize * out_ch) };
    out_slice.fill(0.0);

    let mut written_frames: u32 = 0;
    {
        let mut st = shared.audio.lock().unwrap();
        if !st.ring.is_empty() {
            let src_frames = st.ring.len() / 2;
            let req_frames = frame_count as usize;
            let src_rate = st.source_rate.max(8000) as u64;
            let dst_rate = sample_rate.max(8000) as u64;
            let produced = ((src_frames as u64 * dst_rate) / src_rate).min(req_frames as u64) as usize;
            let take = produced.max(src_frames.min(req_frames));
            if src_rate == dst_rate {
                let copy_f = src_frames.min(req_frames);
                for i in 0..copy_f {
                    let l = st.ring.pop_front().unwrap_or(0.0);
                    let r = st.ring.pop_front().unwrap_or(l);
                    if out_ch == 2 {
                        out_slice[i * 2] = l;
                        out_slice[i * 2 + 1] = r;
                    } else {
                        out_slice[i] = 0.5 * (l + r);
                    }
                }
                written_frames = copy_f as u32;
            } else {
                let mut tmp: Vec<(f32, f32)> = Vec::with_capacity(src_frames);
                let consume_src = ((take as u64 * src_rate) / dst_rate).max(1) as usize;
                let actual_consume = consume_src.min(src_frames);
                for _ in 0..actual_consume {
                    let l = st.ring.pop_front().unwrap_or(0.0);
                    let r = st.ring.pop_front().unwrap_or(l);
                    tmp.push((l, r));
                }
                if !tmp.is_empty() {
                    let copy_f = take.min(req_frames);
                    for i in 0..copy_f {
                        let si = ((i * tmp.len()) / copy_f.max(1)).min(tmp.len() - 1);
                        let (l, r) = tmp[si];
                        if out_ch == 2 {
                            out_slice[i * 2] = l;
                            out_slice[i * 2 + 1] = r;
                        } else {
                            out_slice[i] = 0.5 * (l + r);
                        }
                    }
                    written_frames = copy_f as u32;
                }
            }
        }
    }

    // Mix any active MCI audio stream decoded through shared FFmpeg
    let mut slots = shared.mci_slots.lock().unwrap();
    for slot in slots.values_mut() {
        if !slot.playing || !slot.has_audio || slot.dec == 0 {
            continue;
        }
        let mut mix = vec![0.0f32; frame_count as usize * 2];
        let mut got = 0u32;
        let mut eof = 0i32;
        if unsafe {
            gal_win32_c_media_read_audio(
                slot.dec as *mut c_void,
                mix.as_mut_ptr(),
                frame_count,
                &mut got,
                &mut eof,
            )
        } == 0
            && got > 0
        {
            for i in 0..(got as usize).min(frame_count as usize) {
                let l = mix[i * 2];
                let r = mix[i * 2 + 1];
                if out_ch == 2 {
                    out_slice[i * 2] = (out_slice[i * 2] + l).clamp(-1.0, 1.0);
                    out_slice[i * 2 + 1] = (out_slice[i * 2 + 1] + r).clamp(-1.0, 1.0);
                } else {
                    out_slice[i] = (out_slice[i] + 0.5 * (l + r)).clamp(-1.0, 1.0);
                }
            }
            written_frames = written_frames.max(got);
        } else if eof != 0 && slot.looping {
            unsafe { gal_win32_c_media_seek(slot.dec as *mut c_void, 0.0) };
        }
    }

    written_frames
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_notify_jit(
    ptr: *mut GalWin32Handle,
    jit_available: bool,
    jit_enabled: bool,
    cache_limit_mb: u32,
) {
    if ptr.is_null() {
        return;
    }
    let handle = unsafe { &mut *ptr };
    handle.jit_available.set(jit_available);
    handle.jit_enabled.set(jit_enabled);
    handle.jit_limit_mb.set(cache_limit_mb);
    if handle.blink_ctx != 0 {
        unsafe {
            gal_blink_set_jit_enabled(handle.blink_ctx as *mut c_void, jit_available && jit_enabled);
        }
    }
}

struct KrkrPluginContainer {
    game_root: PathBuf,
    machine: Machine,
}

// SAFETY: `KrkrPluginContainer` is only held inside `KRKR_CONTAINER`'s `Mutex`,
// serializing every borrow and preventing concurrent access across threads.
unsafe impl Send for KrkrPluginContainer {}

static KRKR_CONTAINER: OnceLock<Mutex<Option<KrkrPluginContainer>>> = OnceLock::new();

fn write_diag_cstr(dst: *mut c_char, cap: usize, msg: &str) {
    if dst.is_null() || cap == 0 {
        return;
    }
    let bytes = msg.as_bytes();
    let n = bytes.len().min(cap - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), dst as *mut u8, n);
        *dst.add(n) = 0;
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_load_krkr_plugin(
    game_root: *const c_char,
    dll_path: *const c_char,
    plugin_name: *const c_char,
    out_loaded: *mut bool,
    out_v2link_ok: *mut bool,
    out_hr: *mut i32,
    out_exports: *mut u32,
    out_queries: *mut u32,
    out_diag: *mut c_char,
    out_diag_cap: usize,
) -> bool {
    if !out_loaded.is_null() { unsafe { *out_loaded = false; } }
    if !out_v2link_ok.is_null() { unsafe { *out_v2link_ok = false; } }
    if !out_hr.is_null() { unsafe { *out_hr = -1; } }
    if !out_exports.is_null() { unsafe { *out_exports = 0; } }
    if !out_queries.is_null() { unsafe { *out_queries = 0; } }

    let Some(dll_str) = cstr_to_string(dll_path) else {
        write_diag_cstr(out_diag, out_diag_cap, "missing dll_path");
        return false;
    };
    let dll_p = PathBuf::from(&dll_str);
    if !dll_p.is_file() {
        write_diag_cstr(out_diag, out_diag_cap, &format!("DLL not found: {dll_str}"));
        return false;
    }

    let mut root_p = cstr_to_string(game_root)
        .map(PathBuf::from)
        .unwrap_or_else(|| dll_p.parent().map(|p| p.to_path_buf()).unwrap_or_else(|| PathBuf::from("/")));
    let can_dll = std::fs::canonicalize(&dll_p).unwrap_or_else(|_| dll_p.clone());
    let can_root = std::fs::canonicalize(&root_p).unwrap_or_else(|_| root_p.clone());
    let rel = if let Ok(r) = can_dll.strip_prefix(&can_root) {
        r.to_path_buf()
    } else {
        root_p = can_dll.parent().map(|p| p.to_path_buf()).unwrap_or(can_root.clone());
        can_dll.file_name().map(PathBuf::from).unwrap_or_else(|| can_dll.clone())
    };
    let win_dll = format!("C:\\{}", rel.to_string_lossy().replace('/', "\\"));

    let label = cstr_to_string(plugin_name).unwrap_or_else(|| "plugin.dll".to_string());
    let lock = KRKR_CONTAINER.get_or_init(|| Mutex::new(None));
    let mut guard = lock.lock().unwrap();
    let need_recreate = match &*guard {
        Some(c) => c.game_root != root_p,
        None => true,
    };
    if need_recreate {
        let overlay_root = root_p.join(".galwin32_krkr_overlay");
        let _ = std::fs::create_dir_all(&overlay_root);
        let shared = SharedContext {
            game_root: root_p.clone(),
            overlay_root,
            cwd_rel: Arc::new(Mutex::new(Vec::new())),
            frame: Arc::new(Mutex::new(SharedFrameState::default())),
            audio: Arc::new(Mutex::new(SharedAudioState::default())),
            msg_queue: Arc::new(Mutex::new(VecDeque::new())),
            has_pending_msg: Arc::new(AtomicBool::new(false)),
            blocked_until_ms: Arc::new(Mutex::new(None)),
            waiting_for_msg: Arc::new(AtomicBool::new(false)),
            elapsed_ms: Arc::new(AtomicU64::new(1)),
            primary_hwnd: Arc::new(AtomicU32::new(0)),
            win_width: Arc::new(AtomicU32::new(640)),
            win_height: Arc::new(AtomicU32::new(480)),
            mci_slots: Arc::new(Mutex::new(HashMap::new())),
            logger: None,
            text_cb: None,
            userdata: 0,
            text_hook_enabled: Arc::new(AtomicBool::new(false)),
        };
        trace::set_scheme("-");
        let mut machine = Machine::new_with_mem_size(
            Box::new(GalWin32Host { shared }),
            32 << 20,
        );
        machine.init_dll_container("C:\\krkr.exe".to_string());
        *guard = Some(KrkrPluginContainer {
            game_root: root_p,
            machine,
        });
    }

    let container = guard.as_mut().unwrap();
    let (hmod, export_count) = match container.machine.load_external_dll_sync(&win_dll, 200_000) {
        Ok(v) => v,
        Err(err) => {
            write_diag_cstr(out_diag, out_diag_cap, &format!("load_dll {label} failed: {err}"));
            return false;
        }
    };
    if !out_loaded.is_null() { unsafe { *out_loaded = true; } }
    if !out_exports.is_null() { unsafe { *out_exports = export_count; } }

    let v2link_addr = {
        let state = win32::kernel32::get_state(&container.machine);
        state.modules.get(&hmod).and_then(|m| {
            m.exports
                .names
                .get(b"V2Link".as_slice())
                .or_else(|| m.exports.names.get(b"_V2Link@4".as_slice()))
                .copied()
        })
    };

    let Some(v2_addr) = v2link_addr else {
        write_diag_cstr(
            out_diag,
            out_diag_cap,
            &format!("DLL loaded ({export_count} exports) but missing V2Link entry point"),
        );
        return false;
    };

    let exporter = win32::gal_synthetic_dlls::create_tvp_function_exporter(&mut container.machine);
    match container.machine.call_stdcall_sync(v2_addr, vec![exporter], 200_000) {
        Ok(hr_u32) => {
            let hr = hr_u32 as i32;
            let queries = win32::gal_synthetic_dlls::krkr_queries_handled(&container.machine);
            let ok = hr >= 0;
            if !out_v2link_ok.is_null() { unsafe { *out_v2link_ok = ok; } }
            if !out_hr.is_null() { unsafe { *out_hr = hr; } }
            if !out_queries.is_null() { unsafe { *out_queries = queries; } }
            write_diag_cstr(
                out_diag,
                out_diag_cap,
                &format!("Win32 bridge loaded {label}: V2Link hr={hr} exports={export_count} tvp_queries={queries}"),
            );
            ok
        }
        Err(err) => {
            write_diag_cstr(out_diag, out_diag_cap, &format!("V2Link failed for {label}: {err}"));
            false
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_reset_krkr_plugins() {
    if let Some(lock) = KRKR_CONTAINER.get() {
        if let Ok(mut guard) = lock.lock() {
            *guard = None;
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_set_text_hook(ptr: *mut GalWin32Handle, enabled: bool) {
    if ptr.is_null() {
        return;
    }
    let handle = unsafe { &mut *ptr };
    handle.text_hook_enabled.store(enabled, Ordering::Release);
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_set_encoding(ptr: *mut GalWin32Handle, encoding: *const c_char) {
    if let Some(enc) = cstr_to_string(encoding) {
        if !ptr.is_null() {
            unsafe { &mut *ptr }.default_encoding = enc.clone();
        }
        set_active_codepage(parse_codepage(Some(&enc)));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_last_error(ptr: *const GalWin32Handle) -> *const c_char {
    if ptr.is_null() {
        return std::ptr::null();
    }
    let handle = unsafe { &*ptr };
    handle
        .last_error
        .as_ref()
        .map(|s| s.as_ptr())
        .unwrap_or(std::ptr::null())
}

#[unsafe(no_mangle)]
pub extern "C" fn gal_win32_rs_destroy(ptr: *mut GalWin32Handle) {
    if ptr.is_null() {
        return;
    }
    clear_galnexus_session_hooks();
    let mut boxed = unsafe { Box::from_raw(ptr) };
    boxed.d3d_state.take();
    if boxed.blink_ctx != 0 {
        unsafe { gal_blink_destroy(boxed.blink_ctx as *mut c_void) };
        boxed.blink_ctx = 0;
    }
    if let Some(shared) = boxed.shared.take() {
        shared.mci_slots.lock().unwrap().clear();
    }
    boxed.machine.take();
    boxed.font_raster.take();
}

#!/usr/bin/env python3
"""
Idempotently patch evmar/retrowin32 for GalNexus Tier 2 (GalCoreWin32) on iOS:
- Replace BoxMem heap allocation with lazy demand-paged mmap/munmap on Unix (4GB RAM Jetsam rule #3)
- Support Shift-JIS (CP932), GBK (CP936), Big5 (CP950), UTF-8 (CP65001), CP1252 via encoding_rs
  for *A winapi parameters, NLS APIs (GetACP/GetOEMCP/MultiByteToWideChar/WideCharToMultiByte),
  and RegisterClassExA/CreateWindowExA
- Fix ArrayOut<T>/Array<T> element-size scaling in winapi calling_convention.rs
- Wire GDI TextOutA/TextOutW & User32 DrawTextW to GalNexus dialogue hook + text rasterizer callback
- Fix gdi32::fill_rect rect clipping & user32 COLOR::to_rgb fallback
- Persist per-game virtual registry in advapi32 + real INI file R/W in kernel32
- Route winmm mciSendStringA to GalNexus FFmpeg/AVFoundation MCI interceptor callback
- Remove process-aborting unwrap/todo panics on unsupported calls or exe load failure
"""

from pathlib import Path
import subprocess
import sys


MARKER = "GALNEXUS_RETROWIN32_PATCHED_V5"


def replace_once(src: str, target: str, replacement: str, label: str) -> str:
    count = src.count(target)
    if count != 1:
        raise RuntimeError(f"Expected 1 occurrence of [{label}], found {count}")
    return src.replace(target, replacement, 1)


def patch_workspace_cargos(root: Path) -> None:
    root_cargo = root / "Cargo.toml"
    src = root_cargo.read_text(encoding="utf-8")
    if "encoding_rs" not in src:
        src = replace_once(
            src,
            'chrono = "0.4.38"',
            'chrono = "0.4.38"\nencoding_rs = "0.8"\nlibc = "0.2"',
            "Cargo.toml workspace deps",
        )
        root_cargo.write_text(src, encoding="utf-8")

    mem_cargo = root / "memory" / "Cargo.toml"
    msrc = mem_cargo.read_text(encoding="utf-8")
    if "libc" not in msrc:
        msrc = replace_once(
            msrc,
            "log = { workspace = true }",
            "libc = { workspace = true }\nlog = { workspace = true }",
            "memory/Cargo.toml libc dep",
        )
        mem_cargo.write_text(msrc, encoding="utf-8")

    winapi_cargo = root / "win32" / "winapi" / "Cargo.toml"
    wsrc = winapi_cargo.read_text(encoding="utf-8")
    if "encoding_rs" not in wsrc:
        wsrc = replace_once(
            wsrc,
            "log = { workspace = true }",
            "encoding_rs = { workspace = true }\nlog = { workspace = true }",
            "win32/winapi/Cargo.toml encoding_rs dep",
        )
        winapi_cargo.write_text(wsrc, encoding="utf-8")

    win32_cargo = root / "win32" / "Cargo.toml"
    c32src = win32_cargo.read_text(encoding="utf-8")
    if "\npe = " not in c32src:
        c32src = replace_once(
            c32src,
            "memory = { workspace = true }",
            "memory = { workspace = true }\npe = { workspace = true }",
            "win32/Cargo.toml pe dep",
        )
        win32_cargo.write_text(c32src, encoding="utf-8")


def patch_boxmem(root: Path) -> None:
    p = root / "memory" / "src" / "boxmem.rs"
    p.write_text(
        f"""// {MARKER}
use crate::Mem;

#[cfg(unix)]
pub struct BoxMem {{
    ptr: *mut u8,
    len: usize,
}}

#[cfg(unix)]
unsafe impl Send for BoxMem {{}}
#[cfg(unix)]
unsafe impl Sync for BoxMem {{}}

#[cfg(unix)]
impl BoxMem {{
    pub fn new(size: usize) -> Self {{
        let actual_size = size.max(4096);
        let mapped = unsafe {{
            libc::mmap(
                std::ptr::null_mut(),
                actual_size,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANON,
                -1,
                0,
            )
        }};
        if mapped == libc::MAP_FAILED || mapped.is_null() {{
            panic!("GalNexus BoxMem mmap({{actual_size}}) failed");
        }}
        Self {{
            ptr: mapped as *mut u8,
            len: actual_size,
        }}
    }}

    pub fn len(&self) -> u32 {{
        self.len as u32
    }}

    pub fn mem(&self) -> Mem<'_> {{
        let slice = unsafe {{ std::slice::from_raw_parts(self.ptr, self.len) }};
        Mem::from_slice(slice)
    }}

    pub fn as_ptr(&self) -> *const u8 {{
        self.ptr
    }}
}}

#[cfg(unix)]
impl Drop for BoxMem {{
    fn drop(&mut self) {{
        if !self.ptr.is_null() && self.len > 0 {{
            unsafe {{
                libc::munmap(self.ptr as *mut libc::c_void, self.len);
            }}
            self.ptr = std::ptr::null_mut();
            self.len = 0;
        }}
    }}
}}

#[cfg(not(unix))]
pub struct BoxMem(Box<[u8]>);

#[cfg(not(unix))]
impl BoxMem {{
    pub fn new(size: usize) -> Self {{
        let mut buf = Vec::<u8>::with_capacity(size);
        unsafe {{
            buf.set_len(size);
        }}
        Self(buf.into_boxed_slice())
    }}

    pub fn len(&self) -> u32 {{
        self.0.len() as u32
    }}

    pub fn mem(&self) -> Mem<'_> {{
        Mem::from_slice(&self.0)
    }}

    pub fn as_ptr(&self) -> *const u8 {{
        self.0.as_ptr()
    }}
}}
""",
        encoding="utf-8",
    )


def patch_str16(root: Path) -> None:
    s16_path = root / "memory" / "src" / "str16.rs"
    src = s16_path.read_text(encoding="utf-8")
    src = replace_once(
        src,
        """    pub fn to_string(&self) -> String {
        self.0
            .into_iter_pod::<u16>()
            .map(|c| {
                if c > 0xFF {
                    // TODO
                    panic!("unhandled non-ascii {:?}", char::from_u32(c as u32));
                }
                c as u8 as char
            })
            .collect()
    }""",
        """    pub fn to_string(&self) -> String {
        let units: Vec<u16> = self.0.into_iter_pod::<u16>().collect();
        String::from_utf16_lossy(&units)
    }""",
        "memory/src/str16.rs Str16::to_string",
    )
    src = replace_once(
        src,
        """    pub fn from(str: &str) -> Self {
        String16(
            str.chars()
                .map(|c| {
                    if c as u16 > 0x7f {
                        panic!("unhandled non-ascii {:?}", c);
                    }
                    c as u16
                })
                .collect(),
        )
    }""",
        """    pub fn from(str: &str) -> Self {
        String16(str.encode_utf16().collect())
    }""",
        "memory/src/str16.rs String16::from",
    )
    s16_path.write_text(src, encoding="utf-8")


def patch_winapi_encoding(root: Path) -> None:
    enc_path = root / "win32" / "winapi" / "src" / "encoding.rs"
    enc_path.write_text(
        f"""//! {MARKER}: Windows string encoding, codepage state & GalNexus session hooks.

use encoding_rs::{{BIG5, Encoding, GBK, SHIFT_JIS, UTF_8, WINDOWS_1252}};
use memory::{{ExtensionsMut, Mem}};
use std::collections::HashMap;
use std::sync::{{
    Mutex, OnceLock,
    atomic::{{AtomicU32, Ordering}},
}};

static GAL_ACTIVE_CP: AtomicU32 = AtomicU32::new(932);

#[derive(Default)]
struct AnsiInterner {{
    map: HashMap<Vec<u8>, &'static str>,
    storage: Vec<Box<str>>,
}}

static ANSI_INTERNER: OnceLock<Mutex<AnsiInterner>> = OnceLock::new();

fn interner() -> &'static Mutex<AnsiInterner> {{
    ANSI_INTERNER.get_or_init(|| Mutex::new(AnsiInterner::default()))
}}

pub type TextHookFn = Box<dyn Fn(&str) + Send + Sync>;
pub type TextRasterFn =
    Box<dyn Fn(&str, u32, &mut [u8], u32, u32, i32, i32, [u8; 4]) + Send + Sync>;
pub type MciCommandFn = Box<dyn Fn(&str) -> u32 + Send + Sync>;

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct D3dDrawVertex {{
    pub x: f32,
    pub y: f32,
    pub z: f32,
    pub rhw: f32,
    pub color: u32,
    pub u: f32,
    pub v: f32,
}}

pub enum D3dCmd<'a> {{
    CreateDevice {{ width: u32, height: u32 }},
    ResetDevice {{ width: u32, height: u32 }},
    DestroyDevice,
    Clear {{ argb: u32 }},
    SetViewport {{ x: i32, y: i32, width: u32, height: u32 }},
    UploadTexture {{ tex_id: u32, width: u32, height: u32, rgba: &'a [u8] }},
    DestroyTexture {{ tex_id: u32 }},
    DrawVertices {{ tex_id: u32, prim_type: u32, vertices: &'a [D3dDrawVertex] }},
    Present,
}}

pub type D3dCommandFn = std::sync::Arc<dyn Fn(&D3dCmd<'_>) + Send + Sync>;

#[derive(Default)]
struct SessionHooks {{
    text_hook: Option<TextHookFn>,
    text_raster: Option<TextRasterFn>,
    mci_cmd: Option<MciCommandFn>,
    d3d_cmd: Option<D3dCommandFn>,
    registry_path: Option<String>,
}}

static SESSION_HOOKS: OnceLock<Mutex<SessionHooks>> = OnceLock::new();

fn hooks() -> &'static Mutex<SessionHooks> {{
    SESSION_HOOKS.get_or_init(|| Mutex::new(SessionHooks::default()))
}}

pub fn set_active_codepage(cp: u32) {{
    let resolved = match cp {{
        932 | 936 | 950 | 1252 | 65001 => cp,
        _ => 932,
    }};
    GAL_ACTIVE_CP.store(resolved, Ordering::Release);
}}

pub fn active_codepage() -> u32 {{
    GAL_ACTIVE_CP.load(Ordering::Acquire)
}}

pub fn resolve_codepage(cp: u32) -> u32 {{
    match cp {{
        0 | 1 | 2 | 3 => active_codepage(),
        _ => cp,
    }}
}}

pub fn encoding_for_codepage(cp: u32) -> &'static Encoding {{
    match resolve_codepage(cp) {{
        932 => SHIFT_JIS,
        936 | 54936 => GBK,
        950 => BIG5,
        65001 => UTF_8,
        1252 | 20127 | 28591 => WINDOWS_1252,
        _ => SHIFT_JIS,
    }}
}}

pub fn is_valid_codepage(cp: u32) -> bool {{
    matches!(cp, 0 | 1 | 932 | 936 | 950 | 1252 | 20127 | 28591 | 54936 | 65001)
}}

pub fn is_dbcs_lead_byte(b: u8, cp: u32) -> bool {{
    match resolve_codepage(cp) {{
        932 => (0x81..=0x9F).contains(&b) || (0xE0..=0xFC).contains(&b),
        936 | 54936 => (0x81..=0xFE).contains(&b),
        950 => (0x81..=0xFE).contains(&b),
        _ => false,
    }}
}}

pub fn lcid_for_codepage(cp: u32) -> u32 {{
    match resolve_codepage(cp) {{
        932 => 0x0411,
        936 | 54936 => 0x0804,
        950 => 0x0404,
        _ => 0x0409,
    }}
}}

pub fn decode_ansi_bytes(bytes: &[u8], cp: u32) -> String {{
    if bytes.is_empty() {{
        return String::new();
    }}
    if bytes.is_ascii() {{
        return unsafe {{ std::str::from_utf8_unchecked(bytes) }}.to_string();
    }}
    let enc = encoding_for_codepage(cp);
    let (cow, _, _) = enc.decode(bytes);
    cow.into_owned()
}}

pub fn encode_ansi_str(s: &str, cp: u32) -> Vec<u8> {{
    if s.is_empty() {{
        return Vec::new();
    }}
    if s.is_ascii() {{
        return s.as_bytes().to_vec();
    }}
    let resolved = resolve_codepage(cp);
    if resolved == 65001 {{
        return s.as_bytes().to_vec();
    }}
    let enc = encoding_for_codepage(resolved);
    let (cow, _, _) = enc.encode(s);
    cow.into_owned()
}}

pub fn intern_ansi_bytes(bytes: &[u8]) -> &'static str {{
    if bytes.is_empty() {{
        return "";
    }}
    let cp = active_codepage();
    let mut guard = interner().lock().unwrap();
    if let Some(&existing) = guard.map.get(bytes) {{
        return existing;
    }}
    let decoded = decode_ansi_bytes(bytes, cp);
    let boxed: Box<str> = decoded.into_boxed_str();
    let leaked: &'static str = unsafe {{ std::mem::transmute::<&str, &'static str>(&*boxed) }};
    if guard.storage.len() < 4096 {{
        guard.map.insert(bytes.to_vec(), leaked);
        guard.storage.push(boxed);
    }} else {{
        Box::leak(boxed);
    }}
    leaked
}}

pub fn clear_galnexus_session_hooks() {{
    {{
        let mut h = hooks().lock().unwrap();
        h.text_hook = None;
        h.text_raster = None;
        h.mci_cmd = None;
        h.d3d_cmd = None;
        h.registry_path = None;
    }}
    {{
        let mut guard = interner().lock().unwrap();
        guard.map.clear();
        guard.storage.clear();
    }}
}}

pub fn set_text_hook_callback(cb: Option<TextHookFn>) {{
    hooks().lock().unwrap().text_hook = cb;
}}

pub fn emit_text_hook(text: &str) {{
    let trimmed = text.trim();
    if trimmed.is_empty() {{
        return;
    }}
    if let Some(ref cb) = hooks().lock().unwrap().text_hook {{
        cb(trimmed);
    }}
}}

pub fn set_text_raster_callback(cb: Option<TextRasterFn>) {{
    hooks().lock().unwrap().text_raster = cb;
}}

pub fn rasterize_text(
    text: &str,
    font_px: u32,
    rgba_pixels: &mut [u8],
    width: u32,
    height: u32,
    x: i32,
    y: i32,
    color: [u8; 4],
) -> bool {{
    if let Some(ref cb) = hooks().lock().unwrap().text_raster {{
        cb(text, font_px, rgba_pixels, width, height, x, y, color);
        return true;
    }}
    false
}}

pub fn set_registry_save_path(path: Option<String>) {{
    hooks().lock().unwrap().registry_path = path;
}}

pub fn registry_save_path() -> Option<String> {{
    hooks().lock().unwrap().registry_path.clone()
}}

pub fn set_mci_command_callback(cb: Option<MciCommandFn>) {{
    hooks().lock().unwrap().mci_cmd = cb;
}}

pub fn invoke_mci_command(cmd: &str) -> u32 {{
    if let Some(ref cb) = hooks().lock().unwrap().mci_cmd {{
        return cb(cmd);
    }}
    0
}}

pub fn set_d3d_command_callback(cb: Option<D3dCommandFn>) {{
    hooks().lock().unwrap().d3d_cmd = cb;
}}

pub fn emit_d3d_cmd(cmd: &D3dCmd<'_>) {{
    let cb = hooks().lock().unwrap().d3d_cmd.clone();
    if let Some(func) = cb {{
        func(cmd);
    }}
}}

/// Convert a string to a buffer as ANSI using the active codepage.
fn convert_ansi(buf: &mut [u8], str: &str) -> usize {{
    let encoded = encode_ansi_str(str, active_codepage());
    let copy_len = encoded.len().min(buf.len());
    if copy_len > 0 {{
        buf[..copy_len].copy_from_slice(&encoded[..copy_len]);
    }}
    encoded.len()
}}

/// Convert a string to a buffer as UTF-16LE wide string.
fn convert_wide(buf: &mut [u8], str: &str) -> usize {{
    let mut ofs = 0usize;
    let cap = buf.len();
    for u in str.encode_utf16() {{
        if ofs + 2 <= cap {{
            buf[ofs..ofs + 2].copy_from_slice(&u.to_le_bytes());
        }}
        ofs += 2;
    }}
    ofs
}}

pub trait Encoder<'a> {{
    fn capacity(&self) -> u32;
    fn write(&mut self, str: &str);
    fn write_nul(&mut self, str: &str) {{
        self.write(str);
        self.write("\\0");
    }}
    fn status(&self) -> Result<u32, u32>;
}}

pub struct EncoderAnsi<'a> {{
    buf: &'a mut [u8],
    ofs: usize,
}}

impl<'a> EncoderAnsi<'a> {{
    pub fn new(buf: &'a mut [u8]) -> Self {{
        Self {{ buf, ofs: 0 }}
    }}
    pub fn from_mem(mem: Mem<'a>, ofs: u32, count: u32) -> Self {{
        Self::new(mem.sub32_mut(ofs, count))
    }}
}}

impl<'a> Encoder<'a> for EncoderAnsi<'a> {{
    fn capacity(&self) -> u32 {{
        self.buf.len() as u32
    }}
    fn write(&mut self, str: &str) {{
        let buf = if self.ofs < self.buf.len() {{
            &mut self.buf[self.ofs..]
        }} else {{
            &mut []
        }};
        self.ofs += convert_ansi(buf, str);
    }}
    fn status(&self) -> Result<u32, u32> {{
        if self.ofs <= self.buf.len() {{
            Ok(self.ofs as u32)
        }} else {{
            Err(self.ofs as u32)
        }}
    }}
}}

pub struct EncoderWide<'a> {{
    buf: &'a mut [u8],
    ofs: usize,
}}

impl<'a> EncoderWide<'a> {{
    pub fn new(buf: &'a mut [u8]) -> Self {{
        Self {{ buf, ofs: 0 }}
    }}
    pub fn from_mem(mem: Mem<'a>, ofs: u32, count: u32) -> Self {{
        Self::new(mem.sub32_mut(ofs, count * 2))
    }}
}}

impl<'a> Encoder<'a> for EncoderWide<'a> {{
    fn capacity(&self) -> u32 {{
        self.buf.len() as u32 / 2
    }}
    fn write(&mut self, str: &str) {{
        let buf = if self.ofs < self.buf.len() {{
            &mut self.buf[self.ofs..]
        }} else {{
            &mut []
        }};
        self.ofs += convert_wide(buf, str);
    }}
    fn status(&self) -> Result<u32, u32> {{
        if self.ofs <= self.buf.len() {{
            Ok(self.ofs as u32 / 2)
        }} else {{
            Err(self.ofs as u32 / 2)
        }}
    }}
}}
""",
        encoding="utf-8",
    )

    # Patch calling_convention.rs: safe NULL/0-len ArrayOut<T> + byte scaling + Option<&'a str> non-ASCII codepage decoding
    cc_path = root / "win32" / "winapi" / "src" / "calling_convention.rs"
    cc_src = cc_path.read_text(encoding="utf-8")
    cc_src = replace_once(
        cc_src,
        """impl<'a, T: memory::Pod> FromStack<'a> for ArrayOut<'a, T> {
    fn from_stack(mem: Mem<'a>, sp: u32) -> Self {
        let addr = mem.get_pod::<u32>(sp);
        assert!(addr != 0);
        let count = mem.get_pod::<u32>(sp + 4);
        let slice = mem.sub32_mut(addr, count);
        ArrayOut {
            bytes: slice,
            _marker: std::marker::PhantomData,
        }
    }
}""",
        """impl<'a, T: memory::Pod> FromStack<'a> for ArrayOut<'a, T> {
    fn from_stack(mem: Mem<'a>, sp: u32) -> Self {
        let addr = mem.get_pod::<u32>(sp);
        let count = mem.get_pod::<u32>(sp + 4);
        if addr == 0 || count == 0 {
            return ArrayOut {
                bytes: &mut [],
                _marker: std::marker::PhantomData,
            };
        }
        let byte_len = count.saturating_mul(std::mem::size_of::<T>() as u32);
        let slice = mem.sub32_mut(addr, byte_len);
        ArrayOut {
            bytes: slice,
            _marker: std::marker::PhantomData,
        }
    }
}""",
        "calling_convention ArrayOut safe null and byte_len",
    )
    cc_src = replace_once(
        cc_src,
        """impl<'a> FromArg<'a> for Option<&'a str> {
    fn from_arg(mem: Mem<'a>, arg: u32) -> Self {
        if arg == 0 {
            return None;
        }
        let Some(strz) = mem.slicez(arg).try_ascii() else {
            todo!("non-ascii string; change winapi function to accept bytes");
        };
        Some(strz)
    }
}""",
        """impl<'a> FromArg<'a> for Option<&'a str> {
    fn from_arg(mem: Mem<'a>, arg: u32) -> Self {
        if arg == 0 {
            return None;
        }
        let raw = mem.slicez(arg);
        if let Some(strz) = raw.try_ascii() {
            return Some(strz);
        }
        Some(crate::encoding::intern_ansi_bytes(raw))
    }
}""",
        "calling_convention Option<&str>",
    )
    cc_path.write_text(cc_src, encoding="utf-8")

    # Patch types.rs: StrExt::to_str_or_warn
    types_path = root / "win32" / "winapi" / "src" / "types.rs"
    tsrc = types_path.read_text(encoding="utf-8")
    tsrc = replace_once(
        tsrc,
        """impl<'a> StrExt<'a> for &'a CStr {
    fn to_str_or_warn(&'a self) -> Cow<'a, str> {
        match self.to_str() {
            Ok(str) => Cow::Borrowed(str),
            Err(_err) => {
                log::warn!("[TODO: {:?}]", self);
                Cow::Owned(format!("TODO: convert {:?} using code page", self))
            }
        }
    }
}""",
        """impl<'a> StrExt<'a> for &'a CStr {
    fn to_str_or_warn(&'a self) -> Cow<'a, str> {
        match self.to_str() {
            Ok(str) => Cow::Borrowed(str),
            Err(_err) => Cow::Owned(crate::encoding::decode_ansi_bytes(
                self.to_bytes(),
                crate::encoding::active_codepage(),
            )),
        }
    }
}""",
        "types.rs StrExt",
    )
    types_path.write_text(tsrc, encoding="utf-8")


def patch_kernel32_nls_ini(root: Path) -> None:
    nls_path = root / "win32" / "dll" / "kernel32" / "src" / "nls.rs"
    nls_path.write_text(
        f"""//! {MARKER}: National Language Support with CP932/CP936/CP950/UTF-8/CP1252 support.

use bitflags::bitflags;
use memory::{{Extensions, ExtensionsMut}};
use win32_system::System;
use win32_winapi::{{
    Str16,
    calling_convention::ArrayOut,
    encoding::{{
        active_codepage, decode_ansi_bytes, encode_ansi_str, is_dbcs_lead_byte,
        is_valid_codepage, lcid_for_codepage, resolve_codepage,
    }},
}};

#[derive(Debug, win32_derive::TryFromEnum)]
pub enum CP {{
    ACP = 0,
    OEMCP = 1,
    SHIFT_JIS = 932,
    GBK = 936,
    BIG5 = 950,
    WINDOWS_1252 = 1252,
    UTF8 = 65001,
}}

fn cp_to_u32(cp: Result<CP, u32>) -> u32 {{
    match cp {{
        Ok(c) => resolve_codepage(c as u32),
        Err(v) => resolve_codepage(v),
    }}
}}

#[win32_derive::dllexport]
pub fn GetACP(_sys: &dyn System) -> u32 {{
    active_codepage()
}}

#[win32_derive::dllexport]
pub fn GetOEMCP(_sys: &dyn System) -> u32 {{
    active_codepage()
}}

#[win32_derive::dllexport]
pub fn GetConsoleOutputCP(_sys: &dyn System) -> u32 {{
    active_codepage()
}}

#[win32_derive::dllexport]
pub fn IsValidCodePage(_sys: &dyn System, CodePage: u32) -> bool {{
    is_valid_codepage(CodePage)
}}

#[win32_derive::dllexport]
pub fn GetCPInfo(_sys: &dyn System, _CodePage: u32, _lpCPInfo: u32) -> u32 {{
    0
}}

bitflags! {{
    #[derive(Debug, win32_derive::TryFromBitflags)]
    pub struct MB: u32 {{
        const PRECOMPOSED = 0x00000001;
        const COMPOSITE = 0x00000002;
        const USEGLYPHCHARS = 0x00000004;
        const ERR_INVALID_CHARS = 0x00000008;
    }}
}}

#[win32_derive::dllexport]
pub fn MultiByteToWideChar(
    sys: &dyn System,
    CodePage: Result<CP, u32>,
    _dwFlags: Result<MB, u32>,
    lpMultiByteStr: u32,
    cbMultiByte: i32,
    mut lpWideCharStr: Option<ArrayOut<u16>>,
) -> u32 {{
    let cp = cp_to_u32(CodePage);
    if lpMultiByteStr == 0 || cbMultiByte == 0 {{
        return 0;
    }}
    let src_len = if cbMultiByte < 0 {{
        sys.mem().slicez(lpMultiByteStr).len() as u32 + 1
    }} else {{
        cbMultiByte as u32
    }};
    let src_bytes = sys.mem().sub32(lpMultiByteStr, src_len);
    let decoded = decode_ansi_bytes(src_bytes, cp);
    let utf16: Vec<u16> = decoded.encode_utf16().collect();

    if let Some(buf) = &lpWideCharStr {{
        if buf.len() == 0 {{
            lpWideCharStr = None;
        }}
    }}

    match lpWideCharStr {{
        None => utf16.len() as u32,
        Some(mut dst) => {{
            let cap_units = dst.len() / 2;
            let n = utf16.len().min(cap_units);
            for (i, &unit) in utf16.iter().take(n).enumerate() {{
                dst.put_pod(i as u32, unit);
            }}
            n as u32
        }}
    }}
}}

bitflags! {{
    #[derive(Debug, win32_derive::TryFromBitflags)]
    pub struct WC: u32 {{
        const COMPOSITECHECK = 0x00000200;
        const DISCARDNS = 0x00000010;
        const SEPCHARS = 0x00000020;
        const DEFAULTCHAR = 0x00000040;
        const ERR_INVALID_CHARS = 0x00000080;
        const NO_BEST_FIT_CHARS = 0x00000400;
    }}
}}

fn strlen16(buf: &[u8]) -> usize {{
    buf.into_iter_pod::<u16>().position(|c| c == 0).unwrap_or(0)
}}

#[win32_derive::dllexport]
pub fn WideCharToMultiByte(
    sys: &dyn System,
    CodePage: Result<CP, u32>,
    _dwFlags: Result<WC, u32>,
    lpWideCharStr: u32,
    cchWideChar: i32,
    lpMultiByteStr: u32,
    cbMultiByte: i32,
    _lpDefaultChar: Option<&mut u32>,
    lpUsedDefaultChar: Option<&mut u32>,
) -> u32 {{
    let cp = cp_to_u32(CodePage);
    if lpWideCharStr == 0 || cchWideChar == 0 {{
        return 0;
    }}
    let unit_len = if cchWideChar < 0 {{
        strlen16(sys.mem().slice(lpWideCharStr..)) + 1
    }} else {{
        cchWideChar as usize
    }};
    let raw = sys.mem().sub32(lpWideCharStr, (unit_len * 2) as u32);
    let units: Vec<u16> = raw.into_iter_pod::<u16>().collect();
    let utf8 = String::from_utf16_lossy(&units);
    let encoded = encode_ansi_str(&utf8, cp);

    if let Some(used) = lpUsedDefaultChar {{
        *used = 0;
    }}
    if cbMultiByte > 0 && lpMultiByteStr != 0 {{
        let dst = sys.mem().sub32_mut(lpMultiByteStr, cbMultiByte as u32);
        let n = encoded.len().min(dst.len());
        dst[..n].copy_from_slice(&encoded[..n]);
        n as u32
    }} else {{
        encoded.len() as u32
    }}
}}

#[win32_derive::dllexport]
pub fn IsDBCSLeadByteEx(_sys: &dyn System, TestChar: u8, CodePage: u32) -> bool {{
    is_dbcs_lead_byte(TestChar, CodePage)
}}

#[win32_derive::dllexport]
pub fn IsDBCSLeadByte(_sys: &dyn System, TestChar: u8) -> bool {{
    is_dbcs_lead_byte(TestChar, active_codepage())
}}

pub type LCID = u32;
#[allow(dead_code)]
pub const LCID_EN_US: u32 = 0x409;

#[win32_derive::dllexport]
pub fn GetThreadLocale(_sys: &dyn System) -> LCID {{
    lcid_for_codepage(active_codepage())
}}

#[win32_derive::dllexport]
pub fn GetLocaleInfoW(
    _sys: &dyn System,
    _Locale: u32,
    _LCType: u32,
    _lpLCData: Option<&Str16>,
    _cchData: i32,
) -> i32 {{
    0
}}

#[win32_derive::dllexport]
pub fn GetLocaleInfoA(
    _sys: &dyn System,
    _Locale: u32,
    _LCType: u32,
    _lpLCData: Option<&str>,
    _cchData: i32,
) -> i32 {{
    0
}}

#[win32_derive::dllexport]
pub fn LCMapStringA(
    _sys: &dyn System,
    _locale: LCID,
    _dwMapFlags: u32,
    _lpSrcStr: u32,
    _cchSrc: i32,
    _lpDestStr: ArrayOut<u8>,
) -> i32 {{
    0
}}

#[win32_derive::dllexport]
pub fn LCMapStringW(
    _sys: &dyn System,
    _locale: LCID,
    _dwMapFlags: u32,
    _lpSrcStr: u32,
    _cchSrc: i32,
    _lpDestStr: ArrayOut<u16>,
) -> i32 {{
    0
}}

#[win32_derive::dllexport]
pub fn GetStringTypeA(
    _sys: &dyn System,
    _Locale: LCID,
    _dwInfoType: u32,
    _lpSrcStr: u32,
    _cchSrc: i32,
    _lpCharType: Option<&mut u32>,
) -> bool {{
    false
}}

#[win32_derive::dllexport]
pub fn GetStringTypeW(
    _sys: &dyn System,
    _dwInfoType: u32,
    _lpSrcStr: u32,
    _cchSrc: i32,
    _lpCharType: Option<&mut u32>,
) -> bool {{
    false
}}

#[win32_derive::dllexport]
pub fn EnumSystemLocalesA(
    _sys: &dyn System,
    _lpLocaleEnumProc: u32,
    _dwFlags: u32,
) -> bool {{
    true
}}

#[win32_derive::dllexport]
pub fn IsValidLocale(_sys: &dyn System, Locale: u32, _dwFlags: u32) -> bool {{
    matches!(Locale & 0xFFFF, 0x0409 | 0x0411 | 0x0804 | 0x0404)
}}

#[win32_derive::dllexport]
pub fn GetUserDefaultLCID(_sys: &dyn System) -> u32 {{
    lcid_for_codepage(active_codepage())
}}
""",
        encoding="utf-8",
    )

    # Patch ini.rs + kernel32/src/builtin.rs GetPrivateProfileStringA so dst ptr is written cleanly
    ini_path = root / "win32" / "dll" / "kernel32" / "src" / "ini.rs"
    ini_path.write_text(
        f"""//! {MARKER}: Virtual/sandboxed INI profile read & write.

use memory::ExtensionsMut;
use std::io::{{Read, Write}};
use win32_system::{{System, host}};
use win32_winapi::{{
    Str16, WindowsPath,
    calling_convention::ArrayOut,
    encoding::{{active_codepage, decode_ansi_bytes, encode_ansi_str}},
}};

fn read_ini_map(sys: &dyn System, file_name: &str) -> Vec<(String, String, String)> {{
    let mut entries = Vec::new();
    let path = WindowsPath::new(file_name);
    let Ok(mut f) = sys.host().open(path, host::FileOptions::read()) else {{
        return entries;
    }};
    let mut raw = Vec::new();
    if f.read_to_end(&mut raw).is_err() {{
        return entries;
    }}
    let text = decode_ansi_bytes(&raw, active_codepage());
    let mut section = String::new();
    for line in text.lines() {{
        let t = line.trim();
        if t.is_empty() || t.starts_with(';') || t.starts_with('#') {{
            continue;
        }}
        if t.starts_with('[') && t.ends_with(']') && t.len() >= 2 {{
            section = t[1..t.len() - 1].trim().to_string();
        }} else if let Some((k, v)) = t.split_once('=') {{
            entries.push((section.clone(), k.trim().to_string(), v.trim().to_string()));
        }}
    }}
    entries
}}

fn lookup_ini_value(sys: &dyn System, file_name: Option<&str>, app: Option<&str>, key: Option<&str>) -> Option<String> {{
    let (file, app, key) = (file_name?, app?, key?);
    let entries = read_ini_map(sys, file);
    for (s, k, v) in entries {{
        if s.eq_ignore_ascii_case(app) && k.eq_ignore_ascii_case(key) {{
            return Some(v);
        }}
    }}
    None
}}

#[win32_derive::dllexport]
pub fn GetPrivateProfileIntA(
    sys: &dyn System,
    lpAppName: Option<&str>,
    lpKeyName: Option<&str>,
    nDefault: u32,
    lpFileName: Option<&str>,
) -> u32 {{
    if let Some(val) = lookup_ini_value(sys, lpFileName, lpAppName, lpKeyName) {{
        if let Ok(parsed) = val.parse::<i64>() {{
            return parsed as u32;
        }}
    }}
    nDefault
}}

#[win32_derive::dllexport]
pub fn GetPrivateProfileIntW(
    sys: &dyn System,
    lpAppName: Option<&Str16>,
    lpKeyName: Option<&Str16>,
    nDefault: u32,
    lpFileName: Option<&Str16>,
) -> u32 {{
    let a = lpAppName.map(|s| s.to_string());
    let k = lpKeyName.map(|s| s.to_string());
    let f = lpFileName.map(|s| s.to_string());
    if let Some(val) = lookup_ini_value(sys, f.as_deref(), a.as_deref(), k.as_deref()) {{
        if let Ok(parsed) = val.parse::<i64>() {{
            return parsed as u32;
        }}
    }}
    nDefault
}}

#[win32_derive::dllexport]
pub fn GetPrivateProfileStringA(
    sys: &dyn System,
    lpAppName: Option<&str>,
    lpKeyName: Option<&str>,
    lpDefault: Option<&str>,
    lpReturnedString: u32,
    nSize: u32,
    lpFileName: Option<&str>,
) -> u32 {{
    if lpReturnedString == 0 || nSize == 0 {{
        return 0;
    }}
    let val = lookup_ini_value(sys, lpFileName, lpAppName, lpKeyName)
        .unwrap_or_else(|| lpDefault.unwrap_or("").to_string());
    let encoded = encode_ansi_str(&val, active_codepage());
    let dst = sys.mem().sub32_mut(lpReturnedString, nSize);
    let copy_len = encoded.len().min((nSize as usize).saturating_sub(1));
    if copy_len > 0 {{
        dst[..copy_len].copy_from_slice(&encoded[..copy_len]);
    }}
    dst[copy_len] = 0;
    copy_len as u32
}}

#[win32_derive::dllexport]
pub fn GetPrivateProfileStringW(
    sys: &dyn System,
    lpAppName: Option<&Str16>,
    lpKeyName: Option<&Str16>,
    lpDefault: Option<&Str16>,
    mut lpReturnedString: ArrayOut<u16>,
    lpFileName: Option<&Str16>,
) -> u32 {{
    let a = lpAppName.map(|s| s.to_string());
    let k = lpKeyName.map(|s| s.to_string());
    let f = lpFileName.map(|s| s.to_string());
    let val = lookup_ini_value(sys, f.as_deref(), a.as_deref(), k.as_deref())
        .unwrap_or_else(|| lpDefault.map(|s| s.to_string()).unwrap_or_default());
    let units: Vec<u16> = val.encode_utf16().collect();
    let cap_units = lpReturnedString.len() / 2;
    let copy_len = units.len().min(cap_units.saturating_sub(1));
    for (i, &u) in units.iter().take(copy_len).enumerate() {{
        lpReturnedString.put_pod(i as u32, u);
    }}
    if cap_units > 0 {{
        lpReturnedString.put_pod(copy_len as u32, 0);
    }}
    copy_len as u32
}}

#[win32_derive::dllexport]
pub fn GetProfileIntW(
    _sys: &dyn System,
    _lpAppName: Option<&Str16>,
    _lpKeyName: Option<&Str16>,
    nDefault: i32,
) -> u32 {{
    nDefault as u32
}}

#[win32_derive::dllexport]
pub fn GetProfileStringW(
    _sys: &dyn System,
    _lpAppName: Option<&Str16>,
    _lpKeyName: Option<&Str16>,
    lpDefault: Option<&Str16>,
    mut lpReturnedString: ArrayOut<u16>,
) -> u32 {{
    let units: Vec<u16> = lpDefault
        .map(|s| s.to_string().encode_utf16().collect())
        .unwrap_or_default();
    let cap_units = lpReturnedString.len() / 2;
    let copy_len = units.len().min(cap_units.saturating_sub(1));
    for (i, &u) in units.iter().take(copy_len).enumerate() {{
        lpReturnedString.put_pod(i as u32, u);
    }}
    if cap_units > 0 {{
        lpReturnedString.put_pod(copy_len as u32, 0);
    }}
    copy_len as u32
}}

#[win32_derive::dllexport]
pub fn WriteProfileStringW(
    _sys: &dyn System,
    _lpAppName: Option<&Str16>,
    _lpKeyName: Option<&Str16>,
    _lpString: Option<&Str16>,
) -> bool {{
    true
}}

#[win32_derive::dllexport]
pub fn WritePrivateProfileStringA(
    sys: &dyn System,
    lpAppName: Option<&str>,
    lpKeyName: Option<&str>,
    lpString: Option<&str>,
    lpFileName: Option<&str>,
) -> bool {{
    let (Some(app), Some(key), Some(file)) = (lpAppName, lpKeyName, lpFileName) else {{
        return false;
    }};
    let mut entries = read_ini_map(sys, file);
    if let Some(new_val) = lpString {{
        let mut updated = false;
        for (s, k, v) in &mut entries {{
            if s.eq_ignore_ascii_case(app) && k.eq_ignore_ascii_case(key) {{
                *v = new_val.to_string();
                updated = true;
                break;
            }}
        }}
        if !updated {{
            entries.push((app.to_string(), key.to_string(), new_val.to_string()));
        }}
    }} else {{
        entries.retain(|(s, k, _)| !(s.eq_ignore_ascii_case(app) && k.eq_ignore_ascii_case(key)));
    }}
    let mut out = String::new();
    let mut cur_sec = String::new();
    for (s, k, v) in entries {{
        if !s.eq_ignore_ascii_case(&cur_sec) {{
            if !out.is_empty() {{
                out.push_str("\\r\\n");
            }}
            out.push_str(&format!("[{{s}}]\\r\\n"));
            cur_sec = s;
        }}
        out.push_str(&format!("{{k}}={{v}}\\r\\n"));
    }}
    let encoded = encode_ansi_str(&out, active_codepage());
    let opts = host::FileOptions {{
        read: false,
        write: true,
        truncate: true,
        create: true,
        create_new: false,
    }};
    let Ok(mut f) = sys.host().open(WindowsPath::new(file), opts) else {{
        return false;
    }};
    f.write_all(&encoded).is_ok()
}}
""",
        encoding="utf-8",
    )

    k32_builtin = root / "win32" / "dll" / "kernel32" / "src" / "builtin.rs"
    ksrc = k32_builtin.read_text(encoding="utf-8")
    ksrc = replace_once(
        ksrc,
        "let lpReturnedString = <Option<&str>>::from_stack(mem, stack_args + 12u32);",
        "let lpReturnedString = <u32>::from_stack(mem, stack_args + 12u32);",
        "kernel32/builtin.rs GetPrivateProfileStringA lpReturnedString",
    )
    k32_builtin.write_text(ksrc, encoding="utf-8")

    # Relax CreateFileA access bits & extra FileAttribute checks (e.g. FILE_ATTRIBUTE_ARCHIVE 0x20)
    kfile_path = root / "win32" / "dll" / "kernel32" / "src" / "file" / "file.rs"
    kf_src = kfile_path.read_text(encoding="utf-8")
    kf_src = replace_once(
        kf_src,
        "    let mut generic_access = dwDesiredAccess.unwrap();",
        """    let mut generic_access = match dwDesiredAccess {
        Ok(g) => g,
        Err(raw) => {
            let mut g = GENERIC::empty();
            if (raw & 0x8000_0001) != 0 {
                g |= GENERIC::READ;
            }
            if (raw & 0x4000_0002) != 0 {
                g |= GENERIC::WRITE;
            }
            g
        }
    };""",
        "kernel32 CreateFileA dwDesiredAccess fallback",
    )
    kf_src = replace_once(
        kf_src,
        """    let flags = dwFlagsAndAttributes.unwrap();
    if !(flags.attr & !FileAttribute::NORMAL).is_empty() {
        unimplemented!("dwFlagsAndAttributes {attr:?}", attr = flags.attr);
    }""",
        """    if let Ok(flags) = dwFlagsAndAttributes {
        if !(flags.attr & !FileAttribute::NORMAL).is_empty() {
            log::warn!("CreateFileA({file_name:?}): ignoring extra FileAttribute {:?}", flags.attr);
        }
    }""",
        "kernel32 CreateFileA FileAttribute warn",
    )
    kfile_path.write_text(kf_src, encoding="utf-8")


def patch_advapi32(root: Path) -> None:
    adv_path = root / "win32" / "dll" / "advapi32" / "src" / "lib.rs"
    adv_path.write_text(
        f"""// {MARKER}: Per-game persistent virtual Windows Registry for advapi32
#![allow(non_snake_case)]

mod builtin;

pub use builtin::DLL;

use memory::{{Extensions, ExtensionsMut}};
use std::collections::HashMap;
use win32_system::{{System, generic_get_state}};
use win32_winapi::{{
    ERROR, Str16,
    encoding::{{active_codepage, decode_ansi_bytes, encode_ansi_str, registry_save_path}},
}};

pub type HKEY = u32;

const HKEY_CLASSES_ROOT: HKEY = 0x8000_0000;
const HKEY_CURRENT_USER: HKEY = 0x8000_0001;
const HKEY_LOCAL_MACHINE: HKEY = 0x8000_0002;
const HKEY_USERS: HKEY = 0x8000_0003;

#[derive(Clone)]
struct RegValue {{
    ty: u32,
    data: Vec<u8>,
}}

pub struct State {{
    next_handle: HKEY,
    open_keys: HashMap<HKEY, String>,
    values: HashMap<String, HashMap<String, RegValue>>,
    loaded: bool,
}}

impl Default for State {{
    fn default() -> Self {{
        Self {{
            next_handle: 0x1000,
            open_keys: HashMap::new(),
            values: HashMap::new(),
            loaded: false,
        }}
    }}
}}

fn hex_encode(bytes: &[u8]) -> String {{
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {{
        s.push_str(&format!("{{:02x}}", b));
    }}
    s
}}

fn hex_decode(s: &str) -> Option<Vec<u8>> {{
    let bytes = s.as_bytes();
    if bytes.len() % 2 != 0 {{
        return None;
    }}
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for pair in bytes.chunks_exact(2) {{
        let part = std::str::from_utf8(pair).ok()?;
        let val = u8::from_str_radix(part, 16).ok()?;
        out.push(val);
    }}
    Some(out)
}}

impl State {{
    fn ensure_loaded(&mut self) {{
        if self.loaded {{
            return;
        }}
        self.loaded = true;
        let Some(path) = registry_save_path() else {{
            return;
        }};
        let Ok(content) = std::fs::read_to_string(&path) else {{
            return;
        }};
        for line in content.lines() {{
            let parts: Vec<&str> = line.splitn(4, '|').collect();
            if parts.len() != 4 {{
                continue;
            }}
            let (Some(k), Some(v), Ok(ty), Some(data)) = (
                hex_decode(parts[0]),
                hex_decode(parts[1]),
                parts[2].parse::<u32>(),
                hex_decode(parts[3]),
            ) else {{
                continue;
            }};
            let key_path = String::from_utf8_lossy(&k).into_owned();
            let val_name = String::from_utf8_lossy(&v).into_owned();
            self.values
                .entry(key_path)
                .or_default()
                .insert(val_name, RegValue {{ ty, data }});
        }}
    }}

    fn flush_to_disk(&self) {{
        let Some(path) = registry_save_path() else {{
            return;
        }};
        if let Some(parent) = std::path::Path::new(&path).parent() {{
            let _ = std::fs::create_dir_all(parent);
        }}
        let mut out = String::new();
        for (k, vals) in &self.values {{
            for (v, rv) in vals {{
                out.push_str(&format!(
                    "{{}}|{{}}|{{}}|{{}}\\n",
                    hex_encode(k.as_bytes()),
                    hex_encode(v.as_bytes()),
                    rv.ty,
                    hex_encode(&rv.data)
                ));
            }}
        }}
        let _ = std::fs::write(&path, out);
    }}

    fn resolve_path(&self, hKey: HKEY, subkey: &str) -> String {{
        let base = match hKey {{
            HKEY_CLASSES_ROOT => "HKCR",
            HKEY_CURRENT_USER => "HKCU",
            HKEY_LOCAL_MACHINE => "HKLM",
            HKEY_USERS => "HKU",
            _ => self
                .open_keys
                .get(&hKey)
                .map(|s| s.as_str())
                .unwrap_or("HKCU"),
        }};
        let trimmed = subkey.trim_matches(|c| c == '\\\\' || c == '/');
        if trimmed.is_empty() {{
            base.to_ascii_lowercase()
        }} else {{
            format!("{{base}}\\\\{{trimmed}}")
                .replace('/', "\\\\")
                .to_ascii_lowercase()
        }}
    }}
}}

fn get_state(sys: &dyn System) -> std::cell::RefMut<'_, State> {{
    let mut st = generic_get_state::<State>(sys);
    st.ensure_loaded();
    st
}}

fn query_value_raw(
    sys: &dyn System,
    hKey: HKEY,
    val_name: &str,
    lpType: Option<&mut u32>,
    lpData: u32,
    lpcbData: Option<&mut u32>,
) -> u32 {{
    let st = get_state(sys);
    let Some(key_path) = st.open_keys.get(&hKey).cloned() else {{
        return ERROR::INVALID_HANDLE as u32;
    }};
    let vname = val_name.to_ascii_lowercase();
    let Some(vals) = st.values.get(&key_path) else {{
        return ERROR::FILE_NOT_FOUND as u32;
    }};
    let Some(rv) = vals.get(&vname) else {{
        return ERROR::FILE_NOT_FOUND as u32;
    }};
    if let Some(ty_out) = lpType {{
        *ty_out = rv.ty;
    }}
    let needed = rv.data.len() as u32;
    if let Some(cb_out) = lpcbData {{
        let cap = *cb_out;
        *cb_out = needed;
        if lpData != 0 {{
            if cap < needed {{
                return 234; // ERROR_MORE_DATA
            }}
            sys.mem().sub32_mut(lpData, needed).copy_from_slice(&rv.data);
        }}
    }}
    0
}}

#[win32_derive::dllexport]
pub fn RegCreateKeyA(
    sys: &dyn System,
    hKey: HKEY,
    lpSubKey: Option<&str>,
    phkResult: Option<&mut u32>,
) -> u32 {{
    RegCreateKeyExA(sys, hKey, lpSubKey, 0, None, 0, 0, 0, phkResult, None)
}}

#[win32_derive::dllexport]
pub fn RegCreateKeyExA(
    sys: &dyn System,
    hKey: HKEY,
    lpSubKey: Option<&str>,
    _Reserved: u32,
    _lpClass: Option<&str>,
    _dwOptions: u32,
    _samDesired: u32,
    _lpSecurityAttributes: u32,
    phkResult: Option<&mut u32>,
    lpdwDisposition: Option<&mut u32>,
) -> u32 {{
    let mut st = get_state(sys);
    let path = st.resolve_path(hKey, lpSubKey.unwrap_or(""));
    let existed = st.values.contains_key(&path);
    st.values.entry(path.clone()).or_default();
    let handle = st.next_handle;
    st.next_handle += 1;
    st.open_keys.insert(handle, path);
    if let Some(out) = phkResult {{
        *out = handle;
    }}
    if let Some(disp) = lpdwDisposition {{
        *disp = if existed {{ 2 }} else {{ 1 }};
    }}
    st.flush_to_disk();
    0
}}

#[win32_derive::dllexport]
pub fn RegCreateKeyExW(
    sys: &dyn System,
    hKey: HKEY,
    lpSubKey: Option<&Str16>,
    Reserved: u32,
    _lpClass: Option<&Str16>,
    dwOptions: u32,
    samDesired: u32,
    lpSecurityAttributes: u32,
    phkResult: Option<&mut u32>,
    lpdwDisposition: Option<&mut u32>,
) -> u32 {{
    let sub = lpSubKey.map(|s| s.to_string());
    RegCreateKeyExA(
        sys,
        hKey,
        sub.as_deref(),
        Reserved,
        None,
        dwOptions,
        samDesired,
        lpSecurityAttributes,
        phkResult,
        lpdwDisposition,
    )
}}

#[win32_derive::dllexport]
pub fn RegOpenKeyA(
    sys: &dyn System,
    hKey: HKEY,
    lpSubKey: Option<&str>,
    phkResult: Option<&mut HKEY>,
) -> ERROR {{
    RegOpenKeyExA(sys, hKey, lpSubKey, 0, 0, phkResult)
}}

#[win32_derive::dllexport]
pub fn RegOpenKeyExA(
    sys: &dyn System,
    hKey: HKEY,
    lpSubKey: Option<&str>,
    _ulOptions: u32,
    _samDesired: u32,
    phkResult: Option<&mut HKEY>,
) -> ERROR {{
    let mut st = get_state(sys);
    let path = st.resolve_path(hKey, lpSubKey.unwrap_or(""));
    if !st.values.contains_key(&path) {{
        return ERROR::FILE_NOT_FOUND;
    }}
    let handle = st.next_handle;
    st.next_handle += 1;
    st.open_keys.insert(handle, path);
    if let Some(out) = phkResult {{
        *out = handle;
    }}
    ERROR::SUCCESS
}}

#[win32_derive::dllexport]
pub fn RegCloseKey(sys: &dyn System, hKey: HKEY) -> u32 {{
    let mut st = get_state(sys);
    st.open_keys.remove(&hKey);
    0
}}

#[win32_derive::dllexport]
pub fn RegQueryValueExA(
    sys: &dyn System,
    hKey: HKEY,
    lpValueName: Option<&str>,
    _lpReserved: u32,
    lpType: Option<&mut u32>,
    lpData: u32,
    lpcbData: Option<&mut u32>,
) -> u32 {{
    query_value_raw(sys, hKey, lpValueName.unwrap_or(""), lpType, lpData, lpcbData)
}}

#[win32_derive::dllexport]
pub fn RegQueryValueExW(
    sys: &dyn System,
    hKey: HKEY,
    lpValueName: Option<&Str16>,
    _lpReserved: u32,
    lpType: Option<&mut u32>,
    lpData: u32,
    lpcbData: Option<&mut u32>,
) -> u32 {{
    let name = lpValueName.map(|s| s.to_string()).unwrap_or_default();
    let st = get_state(sys);
    let Some(key_path) = st.open_keys.get(&hKey).cloned() else {{
        return ERROR::INVALID_HANDLE as u32;
    }};
    let Some(vals) = st.values.get(&key_path) else {{
        return ERROR::FILE_NOT_FOUND as u32;
    }};
    let Some(rv) = vals.get(&name.to_ascii_lowercase()) else {{
        return ERROR::FILE_NOT_FOUND as u32;
    }};
    if let Some(ty_out) = lpType {{
        *ty_out = rv.ty;
    }}
    let wide_bytes: Vec<u8> = if matches!(rv.ty, 1 | 2) && (rv.data.len() % 2 != 0 || !rv.data.contains(&0)) {{
        let trimmed = rv.data.split(|&b| b == 0).next().unwrap_or(&[]);
        let s = decode_ansi_bytes(trimmed, active_codepage());
        let mut w = Vec::new();
        for u in s.encode_utf16() {{
            w.extend_from_slice(&u.to_le_bytes());
        }}
        w.extend_from_slice(&[0, 0]);
        w
    }} else {{
        rv.data.clone()
    }};
    let needed = wide_bytes.len() as u32;
    if let Some(cb_out) = lpcbData {{
        let cap = *cb_out;
        *cb_out = needed;
        if lpData != 0 {{
            if cap < needed {{
                return 234;
            }}
            sys.mem().sub32_mut(lpData, needed).copy_from_slice(&wide_bytes);
        }}
    }}
    0
}}

#[win32_derive::dllexport]
pub fn RegSetValueExA(
    sys: &dyn System,
    hKey: HKEY,
    lpValueName: Option<&str>,
    _Reserved: u32,
    dwType: u32,
    lpData: u32,
    cbData: u32,
) -> u32 {{
    let data = if lpData != 0 && cbData > 0 {{
        sys.mem().sub32(lpData, cbData).to_vec()
    }} else {{
        Vec::new()
    }};
    let mut st = get_state(sys);
    let Some(key_path) = st.open_keys.get(&hKey).cloned() else {{
        return ERROR::INVALID_HANDLE as u32;
    }};
    let vname = lpValueName.unwrap_or("").to_ascii_lowercase();
    st.values
        .entry(key_path)
        .or_default()
        .insert(vname, RegValue {{ ty: dwType, data }});
    st.flush_to_disk();
    0
}}

#[win32_derive::dllexport]
pub fn RegSetValueExW(
    sys: &dyn System,
    hKey: HKEY,
    lpValueName: Option<&Str16>,
    _Reserved: u32,
    dwType: u32,
    lpData: u32,
    cbData: u32,
) -> u32 {{
    let raw = if lpData != 0 && cbData > 0 {{
        sys.mem().sub32(lpData, cbData).to_vec()
    }} else {{
        Vec::new()
    }};
    let data = if matches!(dwType, 1 | 2) && raw.len() >= 2 {{
        let units: Vec<u16> = raw
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .take_while(|&u| u != 0)
            .collect();
        let s = String::from_utf16_lossy(&units);
        let mut ansi = encode_ansi_str(&s, active_codepage());
        ansi.push(0);
        ansi
    }} else {{
        raw
    }};
    let mut st = get_state(sys);
    let Some(key_path) = st.open_keys.get(&hKey).cloned() else {{
        return ERROR::INVALID_HANDLE as u32;
    }};
    let vname = lpValueName.map(|s| s.to_string()).unwrap_or_default().to_ascii_lowercase();
    st.values
        .entry(key_path)
        .or_default()
        .insert(vname, RegValue {{ ty: dwType, data }});
    st.flush_to_disk();
    0
}}
""",
        encoding="utf-8",
    )


def patch_gdi32_and_user32(root: Path) -> None:
    # 1. gdi32/src/dc.rs
    dc_path = root / "win32" / "dll" / "gdi32" / "src" / "dc.rs"
    dc_src = dc_path.read_text(encoding="utf-8")
    dc_src = replace_once(
        dc_src,
        "    fn get_bitmap(&self, _sys: &dyn System) -> Rc<RefCell<Bitmap>> {\n        unimplemented!();\n    }",
        "    fn get_bitmap(&self, _sys: &dyn System) -> Rc<RefCell<Bitmap>> {\n        unimplemented!();\n    }\n    fn try_get_bitmap(&self, _sys: &dyn System) -> Option<Rc<RefCell<Bitmap>>> {\n        None\n    }",
        "gdi32 dc DCTarget::try_get_bitmap",
    )
    dc_src = replace_once(
        dc_src,
        "impl DCTarget for Rc<RefCell<Bitmap>> {\n    fn get_bitmap(&self, _sys: &dyn System) -> Rc<RefCell<Bitmap>> {\n        self.clone()\n    }",
        "impl DCTarget for Rc<RefCell<Bitmap>> {\n    fn get_bitmap(&self, _sys: &dyn System) -> Rc<RefCell<Bitmap>> {\n        self.clone()\n    }\n    fn try_get_bitmap(&self, _sys: &dyn System) -> Option<Rc<RefCell<Bitmap>>> {\n        Some(self.clone())\n    }",
        "gdi32 dc Bitmap try_get_bitmap",
    )
    dc_src = replace_once(
        dc_src,
        "    pub brush: HGDIOBJ,\n    pub pen: HGDIOBJ,\n    // For now, palettes are always null.\n    // pub palette: HGDIOBJ,\n}\n\nimpl DC {\n    pub fn new(target: Box<dyn DCTarget>) -> Self {\n        DC {\n            target,\n            rop2: R2::default(),\n            pos: Default::default(),\n            brush: Default::default(),\n            pen: Default::default(),\n        }\n    }\n}",
        """    pub brush: HGDIOBJ,
    pub pen: HGDIOBJ,
    pub text_color: crate::draw::COLORREF,
    pub bk_color: crate::draw::COLORREF,
    pub bk_mode: i32,
}

impl DC {
    pub fn new(target: Box<dyn DCTarget>) -> Self {
        DC {
            target,
            rop2: R2::default(),
            pos: Default::default(),
            brush: Default::default(),
            pen: Default::default(),
            text_color: crate::draw::COLORREF::from_rgb(0xff, 0xff, 0xff),
            bk_color: crate::draw::COLORREF::from_rgb(0x00, 0x00, 0x00),
            bk_mode: 1,
        }
    }
}""",
        "gdi32 dc DC fields",
    )
    dc_path.write_text(dc_src, encoding="utf-8")

    # 2. gdi32/src/draw.rs: honor rect in fill_rect + non-aborting SetBkMode/SetBkColor
    draw_path = root / "win32" / "dll" / "gdi32" / "src" / "draw.rs"
    draw_src = draw_path.read_text(encoding="utf-8")
    draw_src = replace_once(
        draw_src,
        """#[win32_derive::dllexport]
pub fn SetBkMode(sys: &dyn System, hdc: HDC, mode: i32) -> i32 {
    0 // fail
}

#[win32_derive::dllexport]
pub fn SetBkColor(sys: &dyn System, hdc: HDC, color: COLORREF) -> COLORREF {
    CLR_INVALID // fail
}""",
        """#[win32_derive::dllexport]
pub fn SetBkMode(sys: &dyn System, hdc: HDC, mode: i32) -> i32 {
    let state = get_state(sys);
    if let Some(dc) = state.dcs.get(hdc) {
        let mut dc = dc.borrow_mut();
        let prev = dc.bk_mode;
        dc.bk_mode = mode;
        return prev;
    }
    0
}

#[win32_derive::dllexport]
pub fn SetBkColor(sys: &dyn System, hdc: HDC, color: COLORREF) -> COLORREF {
    let state = get_state(sys);
    if let Some(dc) = state.dcs.get(hdc) {
        let mut dc = dc.borrow_mut();
        let prev = dc.bk_color;
        dc.bk_color = color;
        return prev;
    }
    CLR_INVALID
}""",
        "gdi32 SetBkMode/SetBkColor",
    )
    draw_src = replace_once(
        draw_src,
        """pub fn fill_rect(sys: &mut dyn System, hdc: HDC, _rect: &RECT, color: COLORREF) {
    let dc = get_state(sys).dcs.get(hdc).unwrap().clone();
    let dc = dc.borrow();
    // TODO: obey rect
    let bitmap = dc.target.get_bitmap(sys);
    let mut bitmap = bitmap.borrow_mut();
    let pixels = bitmap.as_rgba_mut(sys.mem());
    pixels.fill(color.to_pixel());
    drop(bitmap);
    dc.target.flush(sys);
}""",
        """pub fn fill_rect(sys: &mut dyn System, hdc: HDC, rect: &RECT, color: COLORREF) {
    let dc = get_state(sys).dcs.get(hdc).unwrap().clone();
    let dc = dc.borrow();
    let Some(bitmap) = dc.target.try_get_bitmap(sys) else {
        return;
    };
    let mut bitmap = bitmap.borrow_mut();
    let clipped = rect.clip(&bitmap.to_rect());
    if clipped.left >= clipped.right || clipped.top >= clipped.bottom {
        return;
    }
    let width = bitmap.width as i32;
    let px = color.to_pixel();
    let pixels = bitmap.as_rgba_mut(sys.mem());
    for y in clipped.top..clipped.bottom {
        let row_off = (y * width) as usize;
        for x in clipped.left..clipped.right {
            pixels[row_off + x as usize] = px;
        }
    }
    drop(bitmap);
    dc.target.flush(sys);
}""",
        "gdi32 fill_rect",
    )
    draw_path.write_text(draw_src, encoding="utf-8")

    # 3. gdi32/src/text.rs: TextOutA/W real rasterization + dialogue hook
    text_path = root / "win32" / "dll" / "gdi32" / "src" / "text.rs"
    text_src = text_path.read_text(encoding="utf-8")
    text_src = replace_once(
        text_src,
        "use crate::{HDC, draw::CLR_INVALID};\nuse memory::Pod;\nuse win32_system::System;\nuse win32_winapi::{HANDLE, LPARAM, calling_convention::Array};",
        "use crate::{HDC, draw::CLR_INVALID, state::get_state};\nuse memory::{Extensions, Pod};\nuse win32_system::System;\nuse win32_winapi::{\n    HANDLE, LPARAM,\n    calling_convention::Array,\n    encoding::{active_codepage, decode_ansi_bytes, emit_text_hook, rasterize_text},\n};",
        "gdi32 text.rs imports",
    )
    text_src = replace_once(
        text_src,
        """#[win32_derive::dllexport]
pub fn SetTextColor(sys: &dyn System, hdc: HDC, color: COLORREF) -> COLORREF {
    CLR_INVALID // fail
}

#[win32_derive::dllexport]
pub fn TextOutA(sys: &dyn System, hdc: HDC, x: u32, y: u32, lpString: Array<u8>) -> bool {
    true
}

#[win32_derive::dllexport]
pub fn TextOutW(sys: &dyn System, hdc: HDC, x: u32, y: u32, lpString: Array<u16>) -> bool {
    true
}""",
        """#[win32_derive::dllexport]
pub fn SetTextColor(sys: &dyn System, hdc: HDC, color: COLORREF) -> COLORREF {
    let state = get_state(sys);
    if let Some(dc) = state.dcs.get(hdc) {
        let mut dc = dc.borrow_mut();
        let prev = dc.text_color;
        dc.text_color = color;
        return prev;
    }
    CLR_INVALID
}

pub fn draw_utf8_on_dc(sys: &dyn System, hdc: HDC, x: i32, y: i32, text: &str) -> bool {
    if text.is_empty() {
        return true;
    }
    emit_text_hook(text);
    let dc_opt = get_state(sys).dcs.get(hdc).cloned();
    let Some(dc_rc) = dc_opt else {
        return true;
    };
    let dc = dc_rc.borrow();
    if let Some(bmp_rc) = dc.target.try_get_bitmap(sys) {
        let mut bmp = bmp_rc.borrow_mut();
        let w = bmp.width;
        let h = bmp.height;
        let color = dc.text_color.to_pixel();
        let rgba = bmp.as_rgba_mut(sys.mem());
        let byte_slice = unsafe {
            std::slice::from_raw_parts_mut(rgba.as_mut_ptr() as *mut u8, rgba.len() * 4)
        };
        let _ = rasterize_text(text, 24, byte_slice, w, h, x, y, color);
        drop(bmp);
        dc.target.flush(sys);
    }
    true
}

#[win32_derive::dllexport]
pub fn TextOutA(sys: &dyn System, hdc: HDC, x: u32, y: u32, lpString: Array<u8>) -> bool {
    let decoded = decode_ansi_bytes(&lpString, active_codepage());
    draw_utf8_on_dc(sys, hdc, x as i32, y as i32, &decoded)
}

#[win32_derive::dllexport]
pub fn TextOutW(sys: &dyn System, hdc: HDC, x: u32, y: u32, lpString: Array<u16>) -> bool {
    let units: Vec<u16> = lpString.into_iter_pod::<u16>().collect();
    let text = String::from_utf16_lossy(&units);
    draw_utf8_on_dc(sys, hdc, x as i32, y as i32, &text)
}""",
        "gdi32 TextOutA/W & SetTextColor",
    )
    text_path.write_text(text_src, encoding="utf-8")

    # Export draw_utf8_on_dc from gdi32 lib.rs
    gdi_lib = root / "win32" / "dll" / "gdi32" / "src" / "lib.rs"
    glib_src = gdi_lib.read_text(encoding="utf-8")
    glib_src = replace_once(
        glib_src,
        "pub use draw::{Brush, COLORREF, fill_rect};",
        "pub use draw::{Brush, COLORREF, fill_rect};\npub use text::draw_utf8_on_dc;",
        "gdi32 lib.rs reexport draw_utf8_on_dc",
    )
    gdi_lib.write_text(glib_src, encoding="utf-8")

    # 4. user32/src/wndclass.rs: non-ASCII class name support
    wc_path = root / "win32" / "dll" / "user32" / "src" / "wndclass.rs"
    wc_src = wc_path.read_text(encoding="utf-8")
    wc_src = replace_once(
        wc_src,
        """    let name = sys
        .mem()
        .slicez(lpWndClassEx.lpszClassName)
        .try_ascii()
        .unwrap()
        .to_string();""",
        """    let name = win32_winapi::encoding::decode_ansi_bytes(
        sys.mem().slicez(lpWndClassEx.lpszClassName),
        win32_winapi::encoding::active_codepage(),
    );""",
        "user32 RegisterClassExA non-ASCII",
    )
    wc_path.write_text(wc_src, encoding="utf-8")

    # 5. user32/src/window.rs: implement try_get_bitmap on DCTarget & safe null window title
    win_path = root / "win32" / "dll" / "user32" / "src" / "window.rs"
    win_src = win_path.read_text(encoding="utf-8")
    win_src = replace_once(
        win_src,
        "impl gdi32::DCTarget for DCTarget {\n    fn get_bitmap(&self, _sys: &dyn System) -> Rc<RefCell<Bitmap>> {\n        self.0.borrow().bitmap().clone()\n    }",
        "impl gdi32::DCTarget for DCTarget {\n    fn get_bitmap(&self, _sys: &dyn System) -> Rc<RefCell<Bitmap>> {\n        self.0.borrow().bitmap().clone()\n    }\n    fn try_get_bitmap(&self, _sys: &dyn System) -> Option<Rc<RefCell<Bitmap>>> {\n        Some(self.0.borrow().bitmap().clone())\n    }",
        "user32 DCTarget::try_get_bitmap",
    )
    win_src = replace_once(
        win_src,
        """        WindowType::TopLevel(WindowTopLevel::new(
            sys.host(),
            hwnd,
            &lpWindowName.unwrap().to_string(),
            width,
            height,
        ))""",
        """        WindowType::TopLevel(WindowTopLevel::new(
            sys.host(),
            hwnd,
            &lpWindowName.map(|s| s.to_string()).unwrap_or_default(),
            width,
            height,
        ))""",
        "user32 CreateWindowExW title",
    )
    win_path.write_text(win_src, encoding="utf-8")

    # 6. user32/src/paint.rs: COLOR::to_rgb fallback + DrawTextW hook/render
    paint_path = root / "win32" / "dll" / "user32" / "src" / "paint.rs"
    paint_src = paint_path.read_text(encoding="utf-8")
    paint_src = replace_once(
        paint_src,
        """            APPWORKSPACE => (0x80, 0x80, 0x80),
            _ => todo!(),
        }""",
        """            APPWORKSPACE => (0x80, 0x80, 0x80),
            BACKGROUND => (0x10, 0x18, 0x28),
            HIGHLIGHT => (0x33, 0x99, 0xff),
            HIGHLIGHTTEXT | WINDOWTEXT | CAPTIONTEXT | MENUTEXT | BTNTEXT => (0x00, 0x00, 0x00),
            _ => (0xc0, 0xc0, 0xc0),
        }""",
        "user32 paint COLOR::to_rgb",
    )
    paint_src = replace_once(
        paint_src,
        """pub fn DrawTextW(
    sys: &dyn System,
    hDC: HDC,
    lpString: Option<&Str16>,
    nCount: i32,
    lpRect: Option<&RECT>,
    uFormat: u32,
) -> i32 {
    log::info!("DrawTextW: {:?}", lpString);
    0
}""",
        """pub fn DrawTextW(
    sys: &dyn System,
    hDC: HDC,
    lpString: Option<&Str16>,
    _nCount: i32,
    lpRect: Option<&RECT>,
    _uFormat: u32,
) -> i32 {
    let Some(s) = lpString else {
        return 0;
    };
    let utf8 = s.to_string();
    let (x, y) = lpRect.map(|r| (r.left, r.top)).unwrap_or((16, 16));
    gdi32::draw_utf8_on_dc(sys, hDC, x, y, &utf8);
    20
}""",
        "user32 DrawTextW",
    )
    paint_path.write_text(paint_src, encoding="utf-8")


def patch_winmm_and_machine(root: Path) -> None:
    mci_path = root / "win32" / "dll" / "winmm" / "src" / "mci.rs"
    mci_path.write_text(
        f"""// {MARKER}: MCI routed to GalNexus FFmpeg/AVFoundation interceptor
use win32_system::System;
use win32_winapi::{{HWND, calling_convention::ArrayOut, encoding::invoke_mci_command}};

const MCIERR_BASE: u32 = 256;
const MCIERR_DRIVER: u32 = MCIERR_BASE + 22;

#[win32_derive::dllexport]
pub fn mciGetErrorStringA(
    _sys: &dyn System,
    _mcierr: u32,
    _pszText: Option<&str>,
    _cchText: u32,
) -> bool {{
    false
}}

#[win32_derive::dllexport]
pub fn mciSendStringA(
    _sys: &dyn System,
    lpstrCommand: Option<&str>,
    _lpstrReturnString: ArrayOut<u8>,
    _hwndCallback: HWND,
) -> u32 {{
    let cmd = lpstrCommand.unwrap_or("");
    invoke_mci_command(cmd)
}}

#[win32_derive::dllexport]
pub fn mciSendCommandA(
    _sys: &dyn System,
    _mciId: u32,
    _uMsg: u32,
    _dwParam1: u32,
    _dwParam2: u32,
) -> u32 {{
    MCIERR_DRIVER
}}
""",
        encoding="utf-8",
    )

    wave_path = root / "win32" / "dll" / "winmm" / "src" / "wave.rs"
    wave_src = wave_path.read_text(encoding="utf-8")
    wave_src = replace_once(
        wave_src,
        "#[win32_derive::dllexport]\npub fn waveOutSetVolume(sys: &dyn System, hwo: HWAVEOUT, dwVolume: u32) -> MMRESULT {\n    todo!()\n}\n\n#[win32_derive::dllexport]\npub fn waveOutGetVolume(sys: &dyn System, hwo: HWAVEOUT, pdwVolume: u32) -> MMRESULT {\n    todo!()\n}",
        "#[win32_derive::dllexport]\npub fn waveOutSetVolume(_sys: &dyn System, _hwo: HWAVEOUT, _dwVolume: u32) -> MMRESULT {\n    MMRESULT::MMSYSERR_NOERROR\n}\n\n#[win32_derive::dllexport]\npub fn waveOutGetVolume(_sys: &dyn System, _hwo: HWAVEOUT, _pdwVolume: u32) -> MMRESULT {\n    MMRESULT::MMSYSERR_NOERROR\n}",
        "winmm waveOut volume",
    )
    wave_src = replace_once(
        wave_src,
        "#[win32_derive::dllexport]\npub fn waveOutPause(sys: &dyn System, hwo: HWAVEOUT) -> u32 {\n    todo!()\n}\n\n#[win32_derive::dllexport]\npub fn waveOutRestart(sys: &dyn System, hwo: HWAVEOUT) -> u32 {\n    todo!()\n}",
        "#[win32_derive::dllexport]\npub fn waveOutPause(_sys: &dyn System, _hwo: HWAVEOUT) -> u32 {\n    0\n}\n\n#[win32_derive::dllexport]\npub fn waveOutRestart(_sys: &dyn System, _hwo: HWAVEOUT) -> u32 {\n    0\n}",
        "winmm waveOut pause/restart",
    )
    wave_src = replace_once(
        wave_src,
        "        let flags = flags & !0x00070000;\n        if flags != 0 {\n            todo!();\n        }",
        "        let _flags = flags & !0x00070000;",
        "winmm WaveOutOpenFlags",
    )
    wave_path.write_text(wave_src, encoding="utf-8")

    me_path = root / "win32" / "src" / "machine_emu.rs"
    me_src = me_path.read_text(encoding="utf-8")
    me_src = replace_once(
        me_src,
        "use std::collections::HashMap;",
        "use std::cell::Cell;\nuse std::collections::HashMap;\nuse std::rc::Rc;",
        "machine_emu std imports",
    )
    me_src = replace_once(
        me_src,
        """impl MachineX<Emulator> {
    pub fn new(host: Box<dyn host::Host>) -> Self {
        let memory = Memory::new(MemImpl::new(256 << 20));

        Machine {
            emu: Emulator {
                status: Default::default(),
                x86: x86::X86::new(),
                shims: Default::default(),
                breakpoints: Default::default(),
            },
            memory,
            host,
            state: Default::default(),
            external_dlls: Default::default(),
        }
    }""",
        """impl MachineX<Emulator> {
    pub fn new(host: Box<dyn host::Host>) -> Self {
        Self::new_with_mem_size(host, 256 << 20)
    }

    /// Create an emulated Win32 machine backed by a lazy mmap of `mem_bytes`.
    pub fn new_with_mem_size(host: Box<dyn host::Host>, mem_bytes: usize) -> Self {
        let memory = Memory::new(MemImpl::new(mem_bytes.max(16 << 20)));

        Machine {
            emu: Emulator {
                status: Default::default(),
                x86: x86::X86::new(),
                shims: Default::default(),
                breakpoints: Default::default(),
            },
            memory,
            host,
            state: Default::default(),
            external_dlls: Default::default(),
        }
    }

    /// Initialize heap, PEB/TEB, and main thread without starting an .exe entrypoint.
    pub fn init_dll_container(&mut self, cmdline: String) {
        self.memory.create_process_heap();
        let retrowin32_syscall = b"\\x0f\\x34\\xc3";
        {
            let mut state = kernel32::get_state(self);
            state.init_process(&self.memory, retrowin32_syscall, cmdline);
        }
        use win32_system::System;
        self.new_thread(false, 0x40000, 0, &[]);
    }

    /// Synchronously load a PE DLL (including DllMain) inside an initialized container.
    pub fn load_external_dll_sync(
        &mut self,
        dll_path: &str,
        max_steps: usize,
    ) -> Result<(win32_winapi::HMODULE, u32), String> {
        let result: Rc<Cell<Option<Result<win32_winapi::HMODULE, String>>>> =
            Rc::new(Cell::new(None));
        let slot = result.clone();
        let path_owned = dll_path.to_string();
        let machine_ptr = self as *mut Machine;
        let prev_status = std::mem::replace(&mut self.emu.status, Status::Running);
        let _ = prev_status;
        self.emu.x86.cpu_mut().call_async(Box::pin(async move {
            let machine = unsafe { &mut *machine_ptr };
            let res = kernel32::loader::load_dll(machine, &path_owned)
                .await
                .map_err(|e| format!("{e}"));
            slot.set(Some(res));
            0xFFFF_FFF0u32
        }));
        let mut steps = 0usize;
        while result.take().map_or(true, |r| {
            result.set(Some(r));
            false
        }) {
            if !self.run() || steps >= max_steps {
                break;
            }
            steps += 1;
        }
        match result.take() {
            Some(Ok(hmod)) => {
                let state = kernel32::get_state(self);
                let export_count = state
                    .modules
                    .get(&hmod)
                    .map(|m| (m.exports.fns.len().max(m.exports.names.len())) as u32)
                    .unwrap_or(0);
                Ok((hmod, export_count))
            }
            Some(Err(err)) => Err(err),
            None => match &self.emu.status {
                Status::Error { message } => Err(message.clone()),
                _ => Err("timed out loading DLL".to_string()),
            },
        }
    }

    /// Synchronously execute an exported __stdcall entry point such as V2Link.
    pub fn call_stdcall_sync(
        &mut self,
        func_addr: u32,
        args: Vec<u32>,
        max_steps: usize,
    ) -> Result<u32, String> {
        let done: Rc<Cell<Option<u32>>> = Rc::new(Cell::new(None));
        let slot = done.clone();
        let machine_ptr = self as *mut Machine;
        self.emu.status = Status::Running;
        self.emu.x86.cpu_mut().state = x86::CPUState::Running;
        self.emu.x86.cpu_mut().call_async(Box::pin(async move {
            let machine = unsafe { &mut *machine_ptr };
            let ret = machine.call_x86(func_addr, args).await;
            slot.set(Some(ret));
            0xFFFF_FFF0u32
        }));
        for _ in 0..max_steps {
            if let Some(val) = done.take() {
                return Ok(val);
            }
            let running = self.run();
            if let Some(val) = done.take() {
                return Ok(val);
            }
            if !running {
                break;
            }
        }
        match &self.emu.status {
            Status::Error { message } => Err(message.clone()),
            _ => Err("timed out invoking DLL export".to_string()),
        }
    }""",
        "machine_emu new_with_mem_size and container helpers",
    )
    me_src = replace_once(
        me_src,
        """    pub fn run(&mut self) -> bool {
        self.emu.x86.schedule();
        match &self.emu.x86.cpu().state {
            x86::CPUState::Running => self.execute_block(),
            x86::CPUState::SysCall => self.syscall(),
            x86::CPUState::Blocked(wait) => {
                let wait = *wait;
                if self.host.block(wait) {
                    self.unblock();
                } else {
                    self.emu.status = Status::Blocked;
                }
            }
            x86::CPUState::Error(message) => {
                self.emu.status = Status::Error {
                    message: message.clone(),
                };
            }
            x86::CPUState::DebugBreak => {
                self.emu.status = Status::DebugBreak;
            }
            state => unimplemented!("{state:?}"),
        }
        self.emu.status.is_running()
    }""",
        """    pub fn run(&mut self) -> bool {
        self.emu.x86.schedule();
        match &self.emu.x86.cpu().state {
            x86::CPUState::Running => self.execute_block(),
            x86::CPUState::SysCall => self.syscall(),
            x86::CPUState::Blocked(wait) => {
                let wait = *wait;
                if self.host.block(wait) {
                    self.unblock();
                } else {
                    self.emu.status = Status::Blocked;
                }
            }
            x86::CPUState::Error(message) => {
                self.emu.status = Status::Error {
                    message: message.clone(),
                };
            }
            x86::CPUState::DebugBreak => {
                self.emu.status = Status::DebugBreak;
            }
            _ => {
                self.emu.status = Status::Error {
                    message: "unexpected CPU state".to_string(),
                };
            }
        }
        self.emu.status.is_running()
    }

    /// Drive one scheduling quantum, delegating non-async CPU blocks to `exec_block`.
    pub fn run_with<F>(&mut self, mut exec_block: F) -> bool
    where
        F: FnMut(&mut x86::CPU, &mut Memory),
    {
        self.emu.x86.schedule();
        match &self.emu.x86.cpu().state {
            x86::CPUState::Running => {
                let cur = self.emu.x86.cur_cpu;
                let cpu = &mut *self.emu.x86.cpus[cur];
                if cpu.regs.eip == 0xFFFF_FFF0 {
                    self.execute_block();
                } else {
                    exec_block(cpu, &mut self.memory);
                }
            }
            x86::CPUState::SysCall => self.syscall(),
            x86::CPUState::Blocked(wait) => {
                let wait = *wait;
                if self.host.block(wait) {
                    self.unblock();
                } else {
                    self.emu.status = Status::Blocked;
                }
            }
            x86::CPUState::Error(message) => {
                self.emu.status = Status::Error {
                    message: message.clone(),
                };
            }
            x86::CPUState::DebugBreak => {
                self.emu.status = Status::DebugBreak;
            }
            _ => {
                self.emu.status = Status::Error {
                    message: "unexpected CPU state".to_string(),
                };
            }
        }
        self.emu.status.is_running()
    }""",
        "machine_emu run_with dispatch",
    )
    me_src = replace_once(
        me_src,
        """            kernel32::loader::start_exe(machine, exe_name, relocate)
                .await
                .unwrap();""",
        """            if let Err(err) = kernel32::loader::start_exe(machine, exe_name, relocate).await {
                machine.emu.status = Status::Error {
                    message: format!("{err}"),
                };
                return 0;
            }""",
        "machine_emu start_exe graceful error",
    )
    me_src = replace_once(
        me_src,
        """        let shim = match self.emu.shims.get(shim_addr) {
            Ok(shim) => shim,
            Err(name) => unimplemented!("{}", name),
        };""",
        """        let shim = match self.emu.shims.get(shim_addr) {
            Ok(shim) => shim,
            Err(name) => {
                self.emu.status = Status::Error {
                    message: format!("unimplemented win32 import: {name}"),
                };
                return;
            }
        };""",
        "machine_emu missing shim graceful error",
    )
    me_path.write_text(me_src, encoding="utf-8")

    # Fix X86::schedule() Option<u32> ordering where None < Some(w) starved timed Sleep() threads
    x86_path = root / "x86" / "src" / "x86.rs"
    x86_src = x86_path.read_text(encoding="utf-8")
    x86_src = replace_once(
        x86_src,
        """                    Some((_, soonest_wait)) => {
                        if wait < soonest_wait {
                            soonest = Some((i, wait));
                        }
                    }""",
        """                    Some((_, soonest_wait)) => {
                        let is_sooner = match (wait, soonest_wait) {
                            (Some(w), Some(sw)) => w < sw,
                            (Some(_), None) => true,
                            _ => false,
                        };
                        if is_sooner {
                            soonest = Some((i, wait));
                        }
                    }""",
        "x86 X86::schedule soonest_wait priority",
    )
    x86_path.write_text(x86_src, encoding="utf-8")


def patch_synthetic_dlls_and_system(root: Path) -> None:
    """Add System::try_load_synthetic_dll hook and runtime synthetic COM/Win32 DLLs."""
    sys_path = root / "win32" / "system" / "src" / "system.rs"
    sys_src = sys_path.read_text(encoding="utf-8")
    sys_src = replace_once(
        sys_src,
        "    fn resolve_dll(&self, filename: &str) -> DLLResolution;",
        """    fn resolve_dll(&self, filename: &str) -> DLLResolution;

    /// Optionally instantiate a synthetic built-in module when no on-disk DLL exists.
    fn try_load_synthetic_dll(&mut self, _filename: &str) -> Option<HMODULE> {
        None
    }""",
        "system.rs try_load_synthetic_dll",
    )
    sys_path.write_text(sys_src, encoding="utf-8")

    loader_path = root / "win32" / "dll" / "kernel32" / "src" / "loader.rs"
    loader_src = loader_path.read_text(encoding="utf-8")
    loader_src = replace_once(
        loader_src,
        """        DLLResolution::External(filename) => {
            let buf = find_dll(sys, &filename)?;
            let file = pe::File::parse(&buf)?;
            load_module(sys, filename.to_owned(), &buf, &file, Some(None)).await
        }""",
        """        DLLResolution::External(filename) => {
            match find_dll(sys, &filename) {
                Ok(buf) => {
                    let file = pe::File::parse(&buf)?;
                    load_module(sys, filename.to_owned(), &buf, &file, Some(None)).await
                }
                Err(err) => {
                    if let Some(hmodule) = sys.try_load_synthetic_dll(&filename) {
                        return Ok(hmodule);
                    }
                    Err(err)
                }
            }
        }""",
        "loader.rs synthetic fallback",
    )
    loader_path.write_text(loader_src, encoding="utf-8")

    mach_path = root / "win32" / "src" / "machine.rs"
    mach_src = mach_path.read_text(encoding="utf-8")
    mach_src = replace_once(
        mach_src,
        """    fn resolve_dll(&self, filename: &str) -> DLLResolution {
        resolve_dll(&self.external_dlls, &filename)
    }""",
        """    fn resolve_dll(&self, filename: &str) -> DLLResolution {
        resolve_dll(&self.external_dlls, &filename)
    }

    fn try_load_synthetic_dll(&mut self, filename: &str) -> Option<HMODULE> {
        crate::gal_synthetic_dlls::try_load_synthetic_dll(self, filename)
    }""",
        "machine.rs System::try_load_synthetic_dll",
    )
    mach_path.write_text(mach_src, encoding="utf-8")

    lib_path = root / "win32" / "src" / "lib.rs"
    lib_src = lib_path.read_text(encoding="utf-8")
    lib_src = replace_once(
        lib_src,
        "mod builtin_dlls;",
        "mod builtin_dlls;\npub mod gal_synthetic_dlls;",
        "win32/lib.rs export gal_synthetic_dlls",
    )
    lib_path.write_text(lib_src, encoding="utf-8")

    syn_path = root / "win32" / "src" / "gal_synthetic_dlls.rs"
    syn_path.write_text(
        f"""//! {MARKER}: Runtime synthetic Win32 & COM DLLs (shell32, d3d8/9, xaudio2, quartz) + KiriKiri iTVPFunctionExporter.

use builtin_kernel32 as kernel32;
use memory::{{Extensions, ExtensionsMut, Mem}};
use std::collections::HashMap;
use win32_system::{{
    System, generic_get_state,
    dll::{{Handler, Shim}},
    memory::Mapping,
}};
use win32_winapi::{{
    HMODULE,
    calling_convention::ABIReturn,
    encoding::{{D3dCmd, D3dDrawVertex, emit_d3d_cmd, encode_ansi_str, active_codepage, decode_ansi_bytes}},
}};

const D3D_OK: u32 = 0;
const D3DPT_TRIANGLELIST: u32 = 4;
const D3DPT_TRIANGLESTRIP: u32 = 5;
const D3DPT_TRIANGLEFAN: u32 = 6;

const D3DFMT_R8G8B8: u32 = 20;
const D3DFMT_A8R8G8B8: u32 = 21;
const D3DFMT_X8R8G8B8: u32 = 22;
const D3DFMT_R5G6B5: u32 = 23;
const D3DFMT_A1R5G5B5: u32 = 25;
const D3DFMT_A8: u32 = 28;
const D3DFMT_A8B8G8R8: u32 = 32;
const D3DFMT_X8B8G8R8: u32 = 33;

#[derive(Default)]
struct TextureState {{
    width: u32,
    height: u32,
    format: u32,
    pitch: u32,
    guest_bits: u32,
}}

#[derive(Default)]
struct BufferState {{
    size: u32,
    guest_addr: u32,
}}

#[derive(Default)]
struct GalD3dState {{
    next_id: u32,
    fvf: u32,
    active_tex_id: u32,
    stream0_vb: u32,
    stream0_offset: u32,
    stream0_stride: u32,
    active_ib: u32,
    textures: HashMap<u32, TextureState>,
    buffers: HashMap<u32, BufferState>,
    d3d9_vtbl: u32,
    dev9_vtbl: u32,
    tex9_vtbl: u32,
    surf9_vtbl: u32,
    vb9_vtbl: u32,
    d3d8_vtbl: u32,
    dev8_vtbl: u32,
    tex8_vtbl: u32,
    surf8_vtbl: u32,
    vb8_vtbl: u32,
    xa2_vtbl: u32,
    xa2_voice_vtbl: u32,
    quartz_vtbl: u32,
    noop_stubs: [u32; 11],
}}

#[derive(Default)]
struct GalKrkrExporterState {{
    exporter_obj: u32,
    stub_func: u32,
    queries_handled: u32,
}}

struct TrampolineArena {{
    sys_ptr: u32,
    cursor: u32,
    end: u32,
    shims: Vec<(u32, &'static Shim)>,
}}

impl TrampolineArena {{
    fn alloc_in_system(sys: &mut dyn System, module_name: &str, bytes: u32) -> (u32, Self) {{
        let syscall_code = sys.get_symbol("retrowin32.dll", "retrowin32_syscall");
        let base = sys.memory_mut().mappings.find_space(bytes);
        sys.memory_mut().mappings.add(Mapping {{
            addr: base,
            size: bytes,
            module: Some(module_name.to_string()),
            desc: format!("synthetic {{module_name}}"),
            flags: pe::IMAGE_SCN::MEM_READ | pe::IMAGE_SCN::MEM_EXECUTE,
        }});
        sys.mem().put_pod::<u32>(base, syscall_code);
        (
            base,
            Self {{
                sys_ptr: base,
                cursor: base + 16,
                end: base + bytes,
                shims: Vec::new(),
            }},
        )
    }}

    fn emit(&mut self, sys: &mut dyn System, shim: &'static Shim, arg_bytes: u16, is_cdecl: bool) -> u32 {{
        let needed = if is_cdecl || arg_bytes == 0 {{ 8u32 }} else {{ 12u32 }};
        if self.cursor + needed > self.end {{
            panic!("synthetic DLL arena overflow");
        }}
        let addr = self.cursor;
        let mem = sys.mem();
        mem.put_pod::<u8>(addr, 0xFF);
        mem.put_pod::<u8>(addr + 1, 0x15);
        mem.put_pod::<u32>(addr + 2, self.sys_ptr);
        if is_cdecl || arg_bytes == 0 {{
            mem.put_pod::<u8>(addr + 6, 0xC3);
            self.cursor = (addr + 8 + 3) & !3;
        }} else {{
            mem.put_pod::<u8>(addr + 6, 0xC2);
            mem.put_pod::<u16>(addr + 7, arg_bytes);
            self.cursor = (addr + 10 + 3) & !3;
        }}
        self.shims.push((addr, shim));
        addr
    }}

    fn alloc_u32_table(&mut self, sys: &mut dyn System, words: &[u32]) -> u32 {{
        let byte_len = (words.len() as u32) * 4;
        if self.cursor + byte_len > self.end {{
            panic!("synthetic table overflow");
        }}
        let addr = self.cursor;
        for (i, &w) in words.iter().enumerate() {{
            sys.mem().put_pod::<u32>(addr + (i as u32) * 4, w);
        }}
        self.cursor = (addr + byte_len + 3) & !3;
        addr
    }}

    fn finish(self, sys: &mut dyn System) {{
        sys.register_shims(&self.shims);
    }}
}}

fn ensure_noop_stubs(sys: &mut dyn System, arena: &mut TrampolineArena) -> [u32; 11] {{
    let existing = generic_get_state::<GalD3dState>(sys).noop_stubs;
    if existing[0] != 0 {{
        return existing;
    }}
    let mut stubs = [0u32; 11];
    for (idx, slot) in stubs.iter_mut().enumerate() {{
        *slot = arena.emit(sys, &SHIM_COM_OK, (idx as u16) * 4, false);
    }}
    generic_get_state::<GalD3dState>(sys).noop_stubs = stubs;
    stubs
}}

fn alloc_com_obj(sys: &dyn System, vtbl_addr: u32, tag: u32) -> u32 {{
    let obj = sys.memory().alloc(16);
    let mem = sys.mem();
    mem.put_pod::<u32>(obj, vtbl_addr);
    mem.put_pod::<u32>(obj + 4, tag);
    mem.put_pod::<u32>(obj + 8, 1);
    mem.put_pod::<u32>(obj + 12, 0);
    obj
}}

#[inline]
fn arg_u32(mem: Mem<'_>, stack_args: u32, idx: u32) -> u32 {{
    mem.get_pod::<u32>(stack_args + idx * 4)
}}

fn write_ansi_cstr(mem: Mem<'_>, dst: u32, s: &str) {{
    if dst == 0 {{
        return;
    }}
    let mut bytes = encode_ansi_str(s, active_codepage());
    bytes.push(0);
    mem.sub32_mut(dst, bytes.len() as u32).copy_from_slice(&bytes);
}}

fn write_wide_cstr(mem: Mem<'_>, dst: u32, s: &str) {{
    if dst == 0 {{
        return;
    }}
    let units: Vec<u16> = s.encode_utf16().chain(std::iter::once(0)).collect();
    for (i, u) in units.iter().enumerate() {{
        mem.put_pod::<u16>(dst + (i as u32) * 2, *u);
    }}
}}

fn read_ansi_cstr(mem: Mem<'_>, addr: u32) -> String {{
    if addr == 0 {{
        return String::new();
    }}
    let mut bytes = Vec::new();
    for i in 0..1024u32 {{
        let b = mem.get_pod::<u8>(addr + i);
        if b == 0 {{
            break;
        }}
        bytes.push(b);
    }}
    decode_ansi_bytes(&bytes, active_codepage())
}}

fn read_wide_cstr(mem: Mem<'_>, addr: u32) -> String {{
    if addr == 0 {{
        return String::new();
    }}
    let mut units = Vec::new();
    for i in 0..1024u32 {{
        let u = mem.get_pod::<u16>(addr + i * 2);
        if u == 0 {{
            break;
        }}
        units.push(u);
    }}
    String::from_utf16_lossy(&units)
}}

/* -------- Generic COM / QueryInterface / AddRef / Release -------- */

unsafe fn shim_com_ok(_sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_com_qi(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let this = arg_u32(mem, sp, 0);
    let ppv = arg_u32(mem, sp, 2);
    if ppv != 0 {{
        mem.put_pod::<u32>(ppv, this);
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_com_addref(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let this = arg_u32(mem, sp, 0);
    if this != 0 {{
        let r = mem.get_pod::<u32>(this + 8).saturating_add(1);
        mem.put_pod::<u32>(this + 8, r);
        return ABIReturn::U32(r);
    }}
    ABIReturn::U32(1)
}}

unsafe fn shim_com_release(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let this = arg_u32(mem, sp, 0);
    if this == 0 {{
        return ABIReturn::U32(0);
    }}
    let r = mem.get_pod::<u32>(this + 8).saturating_sub(1);
    mem.put_pod::<u32>(this + 8, r);
    ABIReturn::U32(r)
}}

static SHIM_COM_OK: Shim = Shim {{ name: "ComNoopOk", func: Handler::Sync(shim_com_ok) }};
static SHIM_COM_QI: Shim = Shim {{ name: "QueryInterface", func: Handler::Sync(shim_com_qi) }};
static SHIM_COM_ADDREF: Shim = Shim {{ name: "AddRef", func: Handler::Sync(shim_com_addref) }};
static SHIM_COM_RELEASE: Shim = Shim {{ name: "Release", func: Handler::Sync(shim_com_release) }};

/* -------- shell32.dll -------- */

fn csidl_folder_path(csidl: u32) -> &'static str {{
    match csidl & 0xFF {{
        0x001A /* CSIDL_APPDATA */ => "C:\\\\Users\\\\GalNexus\\\\AppData\\\\Roaming",
        0x001C /* CSIDL_LOCAL_APPDATA */ => "C:\\\\Users\\\\GalNexus\\\\AppData\\\\Local",
        0x0023 /* CSIDL_COMMON_APPDATA */ => "C:\\\\ProgramData",
        0x0005 /* CSIDL_PERSONAL */ | _ => "C:\\\\Users\\\\GalNexus\\\\Documents",
    }}
}}

unsafe fn shim_sh_get_folder_path_a(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let csidl = arg_u32(mem, sp, 1);
    let psz_path = arg_u32(mem, sp, 4);
    write_ansi_cstr(mem, psz_path, csidl_folder_path(csidl));
    ABIReturn::U32(0)
}}

unsafe fn shim_sh_get_folder_path_w(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let csidl = arg_u32(mem, sp, 1);
    let psz_path = arg_u32(mem, sp, 4);
    write_wide_cstr(mem, psz_path, csidl_folder_path(csidl));
    ABIReturn::U32(0)
}}

unsafe fn shim_sh_get_special_a(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let psz_path = arg_u32(mem, sp, 1);
    let csidl = arg_u32(mem, sp, 2);
    write_ansi_cstr(mem, psz_path, csidl_folder_path(csidl));
    ABIReturn::U32(1)
}}

unsafe fn shim_sh_get_special_w(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let psz_path = arg_u32(mem, sp, 1);
    let csidl = arg_u32(mem, sp, 2);
    write_wide_cstr(mem, psz_path, csidl_folder_path(csidl));
    ABIReturn::U32(1)
}}

unsafe fn shim_shell_execute(_sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    ABIReturn::U32(33)
}}

unsafe fn shim_cmdline_to_argvw(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let cmd_ptr = arg_u32(mem, sp, 0);
    let p_num_args = arg_u32(mem, sp, 1);
    let cmd = read_wide_cstr(mem, cmd_ptr);
    let mut parts: Vec<String> = cmd.split_whitespace().map(|s| s.to_string()).collect();
    if parts.is_empty() {{
        parts.push("game.exe".to_string());
    }}
    if p_num_args != 0 {{
        sys.mem().put_pod::<u32>(p_num_args, parts.len() as u32);
    }}
    let arr = sys.memory().alloc((parts.len() as u32 + 1) * 4);
    for (i, part) in parts.iter().enumerate() {{
        let units: Vec<u16> = part.encode_utf16().chain(std::iter::once(0)).collect();
        let sbuf = sys.memory().alloc((units.len() as u32) * 2);
        write_wide_cstr(sys.mem(), sbuf, part);
        sys.mem().put_pod::<u32>(arr + (i as u32) * 4, sbuf);
    }}
    sys.mem().put_pod::<u32>(arr + (parts.len() as u32) * 4, 0);
    ABIReturn::U32(arr)
}}

static SHIM_SH_FOLDER_A: Shim = Shim {{ name: "SHGetFolderPathA", func: Handler::Sync(shim_sh_get_folder_path_a) }};
static SHIM_SH_FOLDER_W: Shim = Shim {{ name: "SHGetFolderPathW", func: Handler::Sync(shim_sh_get_folder_path_w) }};
static SHIM_SH_SPEC_A: Shim = Shim {{ name: "SHGetSpecialFolderPathA", func: Handler::Sync(shim_sh_get_special_a) }};
static SHIM_SH_SPEC_W: Shim = Shim {{ name: "SHGetSpecialFolderPathW", func: Handler::Sync(shim_sh_get_special_w) }};
static SHIM_SH_EXEC: Shim = Shim {{ name: "ShellExecute", func: Handler::Sync(shim_shell_execute) }};
static SHIM_SH_ARGV: Shim = Shim {{ name: "CommandLineToArgvW", func: Handler::Sync(shim_cmdline_to_argvw) }};

/* -------- Direct3D 8 & 9 -------- */

fn format_bpp(fmt: u32) -> u32 {{
    match fmt {{
        D3DFMT_A8 => 1,
        D3DFMT_R5G6B5 | D3DFMT_A1R5G5B5 => 2,
        D3DFMT_R8G8B8 => 3,
        _ => 4,
    }}
}}

fn convert_texture_to_rgba(raw: &[u8], w: u32, h: u32, pitch: u32, fmt: u32) -> Vec<u8> {{
    let mut out = vec![0u8; (w * h * 4) as usize];
    for y in 0..h {{
        let row_off = (y * pitch) as usize;
        for x in 0..w {{
            let dst = ((y * w + x) * 4) as usize;
            match fmt {{
                D3DFMT_A8B8G8R8 | D3DFMT_X8B8G8R8 => {{
                    let src = row_off + (x * 4) as usize;
                    if src + 4 <= raw.len() {{
                        out[dst] = raw[src];
                        out[dst + 1] = raw[src + 1];
                        out[dst + 2] = raw[src + 2];
                        out[dst + 3] = if fmt == D3DFMT_X8B8G8R8 {{ 0xFF }} else {{ raw[src + 3] }};
                    }}
                }}
                D3DFMT_R8G8B8 => {{
                    let src = row_off + (x * 3) as usize;
                    if src + 3 <= raw.len() {{
                        out[dst] = raw[src + 2];
                        out[dst + 1] = raw[src + 1];
                        out[dst + 2] = raw[src];
                        out[dst + 3] = 0xFF;
                    }}
                }}
                D3DFMT_R5G6B5 => {{
                    let src = row_off + (x * 2) as usize;
                    if src + 2 <= raw.len() {{
                        let v = u16::from_le_bytes([raw[src], raw[src + 1]]);
                        out[dst] = (((v >> 11) & 0x1F) * 255 / 31) as u8;
                        out[dst + 1] = (((v >> 5) & 0x3F) * 255 / 63) as u8;
                        out[dst + 2] = ((v & 0x1F) * 255 / 31) as u8;
                        out[dst + 3] = 0xFF;
                    }}
                }}
                D3DFMT_A1R5G5B5 => {{
                    let src = row_off + (x * 2) as usize;
                    if src + 2 <= raw.len() {{
                        let v = u16::from_le_bytes([raw[src], raw[src + 1]]);
                        out[dst] = (((v >> 10) & 0x1F) * 255 / 31) as u8;
                        out[dst + 1] = (((v >> 5) & 0x1F) * 255 / 31) as u8;
                        out[dst + 2] = ((v & 0x1F) * 255 / 31) as u8;
                        out[dst + 3] = if (v & 0x8000) != 0 {{ 0xFF }} else {{ 0 }};
                    }}
                }}
                D3DFMT_A8 => {{
                    let src = row_off + x as usize;
                    let a = if src < raw.len() {{ raw[src] }} else {{ 0 }};
                    out[dst] = 0xFF;
                    out[dst + 1] = 0xFF;
                    out[dst + 2] = 0xFF;
                    out[dst + 3] = a;
                }}
                _ => {{
                    let src = row_off + (x * 4) as usize;
                    if src + 4 <= raw.len() {{
                        out[dst] = raw[src + 2];
                        out[dst + 1] = raw[src + 1];
                        out[dst + 2] = raw[src];
                        out[dst + 3] = if fmt == D3DFMT_X8R8G8B8 {{ 0xFF }} else {{ raw[src + 3] }};
                    }}
                }}
            }}
        }}
    }}
    out
}}

fn decode_fvf_vertices(mem: Mem<'_>, fvf: u32, ptr: u32, count: u32, stride_in: u32) -> Vec<D3dDrawVertex> {{
    let mut calc_stride = 0u32;
    let pos_mask = fvf & 0x0E;
    let has_rhw = pos_mask == 0x04;
    if has_rhw {{
        calc_stride += 16;
    }} else if pos_mask != 0 {{
        calc_stride += 12 + ((pos_mask.saturating_sub(0x06)) / 2) * 4;
    }}
    let has_normal = (fvf & 0x10) != 0;
    if has_normal {{ calc_stride += 12; }}
    let has_psize = (fvf & 0x20) != 0;
    if has_psize {{ calc_stride += 4; }}
    let has_diffuse = (fvf & 0x40) != 0;
    if has_diffuse {{ calc_stride += 4; }}
    let has_specular = (fvf & 0x80) != 0;
    if has_specular {{ calc_stride += 4; }}
    let tex_count = (fvf >> 8) & 0x0F;
    calc_stride += tex_count * 8;

    let stride = if stride_in >= 12 {{ stride_in }} else {{ calc_stride.max(12) }};
    let mut verts = Vec::with_capacity(count as usize);
    for i in 0..count {{
        let base = ptr.wrapping_add(i * stride);
        if mem.is_oob::<u8>(base) || mem.is_oob::<u8>(base + stride.saturating_sub(1)) {{
            break;
        }}
        let mut off = 0u32;
        let (mut x, mut y, mut z, mut rhw) = (0.0f32, 0.0f32, 0.0f32, 1.0f32);
        if has_rhw {{
            x = f32::from_bits(mem.get_pod::<u32>(base + off));
            y = f32::from_bits(mem.get_pod::<u32>(base + off + 4));
            z = f32::from_bits(mem.get_pod::<u32>(base + off + 8));
            rhw = f32::from_bits(mem.get_pod::<u32>(base + off + 12));
            off += 16;
        }} else if pos_mask != 0 {{
            x = f32::from_bits(mem.get_pod::<u32>(base + off));
            y = f32::from_bits(mem.get_pod::<u32>(base + off + 4));
            z = f32::from_bits(mem.get_pod::<u32>(base + off + 8));
            off += 12 + ((pos_mask.saturating_sub(0x06)) / 2) * 4;
        }}
        if has_normal {{ off += 12; }}
        if has_psize {{ off += 4; }}
        let color = if has_diffuse {{
            let c = mem.get_pod::<u32>(base + off);
            off += 4;
            c
        }} else {{
            0xFFFFFFFFu32
        }};
        if has_specular {{ off += 4; }}
        let (u, v) = if tex_count > 0 && off + 8 <= stride {{
            let tu = f32::from_bits(mem.get_pod::<u32>(base + off));
            let tv = f32::from_bits(mem.get_pod::<u32>(base + off + 4));
            (tu, tv)
        }} else {{
            (0.0f32, 0.0f32)
        }};
        verts.push(D3dDrawVertex {{ x, y, z, rhw, color, u, v }});
    }}
    verts
}}

fn expand_primitives_to_triangles(prim_type: u32, verts: &[D3dDrawVertex]) -> Vec<D3dDrawVertex> {{
    let mut tris = Vec::new();
    match prim_type {{
        D3DPT_TRIANGLELIST => {{
            let n = (verts.len() / 3) * 3;
            tris.extend_from_slice(&verts[..n]);
        }}
        D3DPT_TRIANGLESTRIP => {{
            for i in 0..verts.len().saturating_sub(2) {{
                tris.push(verts[i]);
                tris.push(verts[i + 1]);
                tris.push(verts[i + 2]);
            }}
        }}
        D3DPT_TRIANGLEFAN => {{
            for i in 1..verts.len().saturating_sub(1) {{
                tris.push(verts[0]);
                tris.push(verts[i]);
                tris.push(verts[i + 1]);
            }}
        }}
        _ => {{}}
    }}
    tris
}}

fn ensure_d3d9_vtables(sys: &mut dyn System, arena: &mut TrampolineArena) -> (u32, u32) {{
    {{
        let st = generic_get_state::<GalD3dState>(sys);
        if st.d3d9_vtbl != 0 {{
            return (st.d3d9_vtbl, st.dev9_vtbl);
        }}
    }}
    let stubs = ensure_noop_stubs(sys, arena);
    let qi = arena.emit(sys, &SHIM_COM_QI, 12, false);
    let addref = arena.emit(sys, &SHIM_COM_ADDREF, 4, false);
    let rel_dev = arena.emit(sys, &SHIM_D3D_DEV_RELEASE, 4, false);
    let rel_tex = arena.emit(sys, &SHIM_D3D_TEX_RELEASE, 4, false);
    let rel_buf = arena.emit(sys, &SHIM_D3D_BUF_RELEASE, 4, false);
    let rel = arena.emit(sys, &SHIM_COM_RELEASE, 4, false);

    let d3d9_cnt = arena.emit(sys, &SHIM_D3D_ADAPTER_COUNT, 4, false);
    let d3d9_ident = arena.emit(sys, &SHIM_D3D_ADAPTER_IDENT, 16, false);
    let d3d9_mode = arena.emit(sys, &SHIM_D3D_DISPLAY_MODE, 12, false);
    let d3d9_caps = arena.emit(sys, &SHIM_D3D_GET_CAPS, 16, false);
    let d3d9_create_dev = arena.emit(sys, &SHIM_D3D9_CREATE_DEVICE, 28, false);
    let d3d9_slots = [
        qi, addref, rel, stubs[2], d3d9_cnt, d3d9_ident, stubs[3], stubs[5],
        d3d9_mode, stubs[6], stubs[7], stubs[7], stubs[6], stubs[5], d3d9_caps, stubs[2], d3d9_create_dev,
    ];
    let d3d9_vtbl = arena.alloc_u32_table(sys, &d3d9_slots);

    let present = arena.emit(sys, &SHIM_D3D_PRESENT, 20, false);
    let reset = arena.emit(sys, &SHIM_D3D_RESET, 8, false);
    let create_tex9 = arena.emit(sys, &SHIM_D3D9_CREATE_TEXTURE, 36, false);
    let create_vb9 = arena.emit(sys, &SHIM_D3D9_CREATE_VB, 28, false);
    let create_ib9 = arena.emit(sys, &SHIM_D3D9_CREATE_IB, 28, false);
    let begin_scene = arena.emit(sys, &SHIM_D3D_BEGIN_SCENE, 4, false);
    let end_scene = arena.emit(sys, &SHIM_D3D_END_SCENE, 4, false);
    let clear = arena.emit(sys, &SHIM_D3D_CLEAR, 28, false);
    let set_vp = arena.emit(sys, &SHIM_D3D_SET_VIEWPORT, 8, false);
    let set_tex = arena.emit(sys, &SHIM_D3D_SET_TEXTURE, 12, false);
    let draw_prim = arena.emit(sys, &SHIM_D3D_DRAW_PRIM, 16, false);
    let draw_iprim = arena.emit(sys, &SHIM_D3D_DRAW_INDEXED_PRIM, 28, false);
    let draw_prim_up = arena.emit(sys, &SHIM_D3D_DRAW_PRIM_UP, 20, false);
    let draw_iprim_up = arena.emit(sys, &SHIM_D3D_DRAW_INDEXED_PRIM_UP, 36, false);
    let set_fvf = arena.emit(sys, &SHIM_D3D_SET_FVF, 8, false);
    let set_stream = arena.emit(sys, &SHIM_D3D9_SET_STREAM, 20, false);
    let set_indices = arena.emit(sys, &SHIM_D3D9_SET_INDICES, 8, false);

    // Exact arg-byte table (in dwords) for all 119 IDirect3DDevice9Vtbl slots.
    const DEV9_ARGS: [u8; 119] = [
        3,1,1, 1,1,1,2,2,3,2,4,4,2,3,3,1,2,5,4,3, 2,3,3,9,10,9,7,7,5,5,
        2,3,2,3,2,3,6,3,3,2,2, 1,1,7, 3,3,3,2,2,2,2,3,3,2,2,3,3, 3,3, 3,1,2,2,2, 3,3, 3,4, 3,4,
        2,3,3,3,3, 3,3, 2,2,2,2, 4,7,5,9,7, 3,3,2, 2,2, 3,2,2, 4,4,4,4,4,4,
        5,5,3,3, 2,2, 3,2,2, 4,4,4,4,4,4, 4,4,2,3
    ];
    let mut dev9_slots = vec![0u32; 119];
    for (i, &argc) in DEV9_ARGS.iter().enumerate() {{
        dev9_slots[i] = stubs[argc as usize];
    }}
    dev9_slots[0] = qi;
    dev9_slots[1] = addref;
    dev9_slots[2] = rel_dev;
    dev9_slots[16] = reset;
    dev9_slots[17] = present;
    dev9_slots[23] = create_tex9;
    dev9_slots[26] = create_vb9;
    dev9_slots[27] = create_ib9;
    dev9_slots[41] = begin_scene;
    dev9_slots[42] = end_scene;
    dev9_slots[43] = clear;
    dev9_slots[47] = set_vp;
    dev9_slots[65] = set_tex;
    dev9_slots[81] = draw_prim;
    dev9_slots[82] = draw_iprim;
    dev9_slots[83] = draw_prim_up;
    dev9_slots[84] = draw_iprim_up;
    dev9_slots[89] = set_fvf;
    dev9_slots[100] = set_stream;
    dev9_slots[104] = set_indices;
    let dev9_vtbl = arena.alloc_u32_table(sys, &dev9_slots);

    let tex_lock = arena.emit(sys, &SHIM_D3D_TEX_LOCK, 20, false);
    let tex_unlock = arena.emit(sys, &SHIM_D3D_TEX_UNLOCK, 8, false);
    let tex_desc = arena.emit(sys, &SHIM_D3D_TEX_DESC, 12, false);
    let tex_surf = arena.emit(sys, &SHIM_D3D_TEX_SURF, 12, false);
    let tex9_slots = [
        qi, addref, rel_tex, stubs[2], stubs[5], stubs[4], stubs[2], stubs[2], stubs[1], stubs[1], stubs[1],
        stubs[2], stubs[1], stubs[1], stubs[2], stubs[1], stubs[1],
        tex_desc, tex_surf, tex_lock, tex_unlock, stubs[2],
    ];
    let tex9_vtbl = arena.alloc_u32_table(sys, &tex9_slots);

    let surf_lock = arena.emit(sys, &SHIM_D3D_SURF_LOCK, 16, false);
    let surf_unlock = arena.emit(sys, &SHIM_D3D_SURF_UNLOCK, 4, false);
    let surf_desc = arena.emit(sys, &SHIM_D3D_SURF_DESC, 8, false);
    let surf9_slots = [
        qi, addref, rel, stubs[2], stubs[5], stubs[4], stubs[2], stubs[2], stubs[1], stubs[1], stubs[1],
        stubs[3], surf_desc, stubs[2], stubs[2], surf_lock, surf_unlock,
    ];
    let surf9_vtbl = arena.alloc_u32_table(sys, &surf9_slots);

    let buf_lock = arena.emit(sys, &SHIM_D3D_BUF_LOCK, 20, false);
    let buf_unlock = arena.emit(sys, &SHIM_D3D_BUF_UNLOCK, 4, false);
    let vb9_slots = [
        qi, addref, rel_buf, stubs[2], stubs[5], stubs[4], stubs[2], stubs[2], stubs[1], stubs[1], stubs[1],
        buf_lock, buf_unlock, stubs[2],
    ];
    let vb9_vtbl = arena.alloc_u32_table(sys, &vb9_slots);

    let mut st = generic_get_state::<GalD3dState>(sys);
    st.d3d9_vtbl = d3d9_vtbl;
    st.dev9_vtbl = dev9_vtbl;
    st.tex9_vtbl = tex9_vtbl;
    st.surf9_vtbl = surf9_vtbl;
    st.vb9_vtbl = vb9_vtbl;
    (d3d9_vtbl, dev9_vtbl)
}}

fn ensure_d3d8_vtables(sys: &mut dyn System, arena: &mut TrampolineArena) -> (u32, u32) {{
    {{
        let st = generic_get_state::<GalD3dState>(sys);
        if st.d3d8_vtbl != 0 {{
            return (st.d3d8_vtbl, st.dev8_vtbl);
        }}
    }}
    let stubs = ensure_noop_stubs(sys, arena);
    let qi = arena.emit(sys, &SHIM_COM_QI, 12, false);
    let addref = arena.emit(sys, &SHIM_COM_ADDREF, 4, false);
    let rel_dev = arena.emit(sys, &SHIM_D3D_DEV_RELEASE, 4, false);
    let rel_tex = arena.emit(sys, &SHIM_D3D_TEX_RELEASE, 4, false);
    let rel_buf = arena.emit(sys, &SHIM_D3D_BUF_RELEASE, 4, false);
    let rel = arena.emit(sys, &SHIM_COM_RELEASE, 4, false);

    let d3d8_cnt = arena.emit(sys, &SHIM_D3D_ADAPTER_COUNT, 4, false);
    let d3d8_ident = arena.emit(sys, &SHIM_D3D_ADAPTER_IDENT, 16, false);
    let d3d8_mode = arena.emit(sys, &SHIM_D3D_DISPLAY_MODE, 12, false);
    let d3d8_caps = arena.emit(sys, &SHIM_D3D_GET_CAPS, 16, false);
    let d3d8_create_dev = arena.emit(sys, &SHIM_D3D8_CREATE_DEVICE, 28, false);
    let d3d8_slots = [
        qi, addref, rel, stubs[2], d3d8_cnt, d3d8_ident, stubs[3], stubs[4],
        d3d8_mode, stubs[6], stubs[7], stubs[6], stubs[6], d3d8_caps, stubs[2], d3d8_create_dev,
    ];
    let d3d8_vtbl = arena.alloc_u32_table(sys, &d3d8_slots);

    let present = arena.emit(sys, &SHIM_D3D_PRESENT, 20, false);
    let reset = arena.emit(sys, &SHIM_D3D_RESET, 8, false);
    let create_tex8 = arena.emit(sys, &SHIM_D3D8_CREATE_TEXTURE, 32, false);
    let create_vb8 = arena.emit(sys, &SHIM_D3D8_CREATE_VB, 24, false);
    let create_ib8 = arena.emit(sys, &SHIM_D3D8_CREATE_IB, 24, false);
    let begin_scene = arena.emit(sys, &SHIM_D3D_BEGIN_SCENE, 4, false);
    let end_scene = arena.emit(sys, &SHIM_D3D_END_SCENE, 4, false);
    let clear = arena.emit(sys, &SHIM_D3D_CLEAR, 28, false);
    let set_vp = arena.emit(sys, &SHIM_D3D_SET_VIEWPORT, 8, false);
    let set_tex = arena.emit(sys, &SHIM_D3D_SET_TEXTURE, 12, false);
    let draw_prim = arena.emit(sys, &SHIM_D3D_DRAW_PRIM, 16, false);
    let draw_iprim = arena.emit(sys, &SHIM_D3D_DRAW_INDEXED_PRIM, 28, false);
    let draw_prim_up = arena.emit(sys, &SHIM_D3D_DRAW_PRIM_UP, 20, false);
    let draw_iprim_up = arena.emit(sys, &SHIM_D3D_DRAW_INDEXED_PRIM_UP, 36, false);
    let set_fvf8 = arena.emit(sys, &SHIM_D3D_SET_FVF, 8, false);
    let set_stream8 = arena.emit(sys, &SHIM_D3D8_SET_STREAM, 16, false);
    let set_indices8 = arena.emit(sys, &SHIM_D3D8_SET_INDICES, 12, false);

    const DEV8_ARGS: [u8; 97] = [
        3,1,1, 1,1,2,2,2,3,2,4,4,2,2,2,5,3,2,3,2, 8,9,8,6,6,5,5,5,5,3,
        3,3,2,2, 1,1,7, 3,3,3,2,2,2,2,3,3,2,2,3,3, 3,3, 1,2,2,2,2,3,2,2,
        3,3,3,4, 2,3,3,3,2,2, 4,6,5,8,6, 5,2,2,2,4,3,3,3, 4,3,3,2, 4,2,2,2,4,3,3, 4,4,2
    ];
    let mut dev8_slots = vec![0u32; 97];
    for (i, &argc) in DEV8_ARGS.iter().enumerate() {{
        dev8_slots[i] = stubs[argc as usize];
    }}
    dev8_slots[0] = qi;
    dev8_slots[1] = addref;
    dev8_slots[2] = rel_dev;
    dev8_slots[14] = reset;
    dev8_slots[15] = present;
    dev8_slots[20] = create_tex8;
    dev8_slots[23] = create_vb8;
    dev8_slots[24] = create_ib8;
    dev8_slots[34] = begin_scene;
    dev8_slots[35] = end_scene;
    dev8_slots[36] = clear;
    dev8_slots[40] = set_vp;
    dev8_slots[61] = set_tex;
    dev8_slots[70] = draw_prim;
    dev8_slots[71] = draw_iprim;
    dev8_slots[72] = draw_prim_up;
    dev8_slots[73] = draw_iprim_up;
    dev8_slots[76] = set_fvf8;
    dev8_slots[83] = set_stream8;
    dev8_slots[85] = set_indices8;
    let dev8_vtbl = arena.alloc_u32_table(sys, &dev8_slots);

    let tex_lock = arena.emit(sys, &SHIM_D3D_TEX_LOCK, 20, false);
    let tex_unlock = arena.emit(sys, &SHIM_D3D_TEX_UNLOCK, 8, false);
    let tex_desc = arena.emit(sys, &SHIM_D3D_TEX_DESC, 12, false);
    let tex_surf = arena.emit(sys, &SHIM_D3D_TEX_SURF, 12, false);
    let tex8_slots = [
        qi, addref, rel_tex, stubs[2], stubs[5], stubs[4], stubs[2], stubs[2], stubs[1], stubs[1], stubs[1],
        stubs[2], stubs[1], stubs[1], tex_desc, tex_surf, tex_lock, tex_unlock, stubs[2],
    ];
    let tex8_vtbl = arena.alloc_u32_table(sys, &tex8_slots);

    let surf_lock = arena.emit(sys, &SHIM_D3D_SURF_LOCK, 16, false);
    let surf_unlock = arena.emit(sys, &SHIM_D3D_SURF_UNLOCK, 4, false);
    let surf_desc = arena.emit(sys, &SHIM_D3D_SURF_DESC, 8, false);
    let surf8_slots = [
        qi, addref, rel, stubs[2], stubs[5], stubs[4], stubs[2], stubs[2], stubs[1], stubs[1], stubs[1],
        stubs[3], surf_desc, surf_lock, surf_unlock,
    ];
    let surf8_vtbl = arena.alloc_u32_table(sys, &surf8_slots);

    let buf_lock = arena.emit(sys, &SHIM_D3D_BUF_LOCK, 20, false);
    let buf_unlock = arena.emit(sys, &SHIM_D3D_BUF_UNLOCK, 4, false);
    let vb8_slots = [
        qi, addref, rel_buf, stubs[2], stubs[5], stubs[4], stubs[2], stubs[2], stubs[1], stubs[1], stubs[1],
        buf_lock, buf_unlock, stubs[2],
    ];
    let vb8_vtbl = arena.alloc_u32_table(sys, &vb8_slots);

    let mut st = generic_get_state::<GalD3dState>(sys);
    st.d3d8_vtbl = d3d8_vtbl;
    st.dev8_vtbl = dev8_vtbl;
    st.tex8_vtbl = tex8_vtbl;
    st.surf8_vtbl = surf8_vtbl;
    st.vb8_vtbl = vb8_vtbl;
    (d3d8_vtbl, dev8_vtbl)
}}

unsafe fn shim_direct3d_create9(sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    let vtbl = generic_get_state::<GalD3dState>(sys).d3d9_vtbl;
    ABIReturn::U32(alloc_com_obj(sys, vtbl, 9))
}}

unsafe fn shim_direct3d_create8(sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    let vtbl = generic_get_state::<GalD3dState>(sys).d3d8_vtbl;
    ABIReturn::U32(alloc_com_obj(sys, vtbl, 8))
}}

unsafe fn shim_d3d_adapter_count(_sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    ABIReturn::U32(1)
}}

unsafe fn shim_d3d_adapter_ident(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let ptr = arg_u32(mem, sp, 3);
    if ptr != 0 {{
        mem.sub32_mut(ptr, 1024).fill(0);
        write_ansi_cstr(mem, ptr, "GalNexus ANGLE Metal Adapter");
        write_ansi_cstr(mem, ptr + 512, "GalNexus Display");
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_display_mode(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let mode_ptr = arg_u32(mem, sp, 2);
    if mode_ptr != 0 {{
        mem.put_pod::<u32>(mode_ptr, 640);
        mem.put_pod::<u32>(mode_ptr + 4, 480);
        mem.put_pod::<u32>(mode_ptr + 8, 60);
        mem.put_pod::<u32>(mode_ptr + 12, D3DFMT_X8R8G8B8);
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_get_caps(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let caps_ptr = arg_u32(mem, sp, 3);
    if caps_ptr != 0 {{
        mem.sub32_mut(caps_ptr, 256).fill(0);
        mem.put_pod::<u32>(caps_ptr, 1);
        mem.put_pod::<u32>(caps_ptr + 64, 4096);
        mem.put_pod::<u32>(caps_ptr + 68, 4096);
    }}
    ABIReturn::U32(D3D_OK)
}}

fn create_device_common(sys: &mut dyn System, sp: u32, vtbl: u32) -> ABIReturn {{
    let (w, h, pp_out) = {{
        let mem = sys.mem();
        let pp = arg_u32(mem, sp, 5);
        let out = arg_u32(mem, sp, 6);
        let (bw, bh) = if pp != 0 {{
            (mem.get_pod::<u32>(pp), mem.get_pod::<u32>(pp + 4))
        }} else {{
            (640, 480)
        }};
        let w = if bw > 0 && bw <= 4096 {{ bw }} else {{ 640 }};
        let h = if bh > 0 && bh <= 4096 {{ bh }} else {{ 480 }};
        (w, h, out)
    }};
    if pp_out != 0 {{
        let dev = alloc_com_obj(sys, vtbl, 1);
        sys.mem().put_pod::<u32>(pp_out, dev);
    }}
    emit_d3d_cmd(&D3dCmd::CreateDevice {{ width: w, height: h }});
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d9_create_device(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let vtbl = generic_get_state::<GalD3dState>(sys).dev9_vtbl;
    create_device_common(sys, sp, vtbl)
}}

unsafe fn shim_d3d8_create_device(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let vtbl = generic_get_state::<GalD3dState>(sys).dev8_vtbl;
    create_device_common(sys, sp, vtbl)
}}

unsafe fn shim_d3d_dev_release(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let res = unsafe {{ shim_com_release(sys, sp) }};
    if matches!(res, ABIReturn::U32(0)) {{
        emit_d3d_cmd(&D3dCmd::DestroyDevice);
    }}
    res
}}

unsafe fn shim_d3d_reset(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let pp = arg_u32(mem, sp, 1);
    let (w, h) = if pp != 0 {{
        let bw = mem.get_pod::<u32>(pp);
        let bh = mem.get_pod::<u32>(pp + 4);
        (if bw > 0 && bw <= 4096 {{ bw }} else {{ 640 }}, if bh > 0 && bh <= 4096 {{ bh }} else {{ 480 }})
    }} else {{
        (640, 480)
    }};
    emit_d3d_cmd(&D3dCmd::ResetDevice {{ width: w, height: h }});
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_present(_sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    emit_d3d_cmd(&D3dCmd::Present);
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_begin_scene(_sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_end_scene(_sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_clear(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let argb = arg_u32(sys.mem(), sp, 4);
    emit_d3d_cmd(&D3dCmd::Clear {{ argb }});
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_set_viewport(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let vp = arg_u32(mem, sp, 1);
    if vp != 0 {{
        let x = mem.get_pod::<i32>(vp);
        let y = mem.get_pod::<i32>(vp + 4);
        let w = mem.get_pod::<u32>(vp + 8);
        let h = mem.get_pod::<u32>(vp + 12);
        emit_d3d_cmd(&D3dCmd::SetViewport {{ x, y, width: w, height: h }});
    }}
    ABIReturn::U32(D3D_OK)
}}

fn create_texture_common(sys: &mut dyn System, sp: u32, vtbl: u32) -> ABIReturn {{
    let (w, h, fmt, pp_tex) = {{
        let mem = sys.mem();
        (
            arg_u32(mem, sp, 1).max(1),
            arg_u32(mem, sp, 2).max(1),
            arg_u32(mem, sp, 5),
            arg_u32(mem, sp, 7),
        )
    }};
    let tex_id = {{
        let mut st = generic_get_state::<GalD3dState>(sys);
        st.next_id = st.next_id.wrapping_add(1).max(1);
        let id = st.next_id;
        let pitch = w * format_bpp(fmt);
        st.textures.insert(id, TextureState {{ width: w, height: h, format: fmt, pitch, guest_bits: 0 }});
        id
    }};
    if pp_tex != 0 {{
        let obj = alloc_com_obj(sys, vtbl, tex_id);
        sys.mem().put_pod::<u32>(pp_tex, obj);
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d9_create_texture(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let vtbl = generic_get_state::<GalD3dState>(sys).tex9_vtbl;
    create_texture_common(sys, sp, vtbl)
}}

unsafe fn shim_d3d8_create_texture(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let vtbl = generic_get_state::<GalD3dState>(sys).tex8_vtbl;
    create_texture_common(sys, sp, vtbl)
}}

unsafe fn shim_d3d_tex_release(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let res = unsafe {{ shim_com_release(sys, sp) }};
    if matches!(res, ABIReturn::U32(0)) {{
        let this = arg_u32(sys.mem(), sp, 0);
        if this != 0 {{
            let tex_id = sys.mem().get_pod::<u32>(this + 4);
            let removed = generic_get_state::<GalD3dState>(sys).textures.remove(&tex_id);
            if let Some(ts) = removed {{
                if ts.guest_bits != 0 {{
                    sys.memory().process_heap.free(sys.mem(), ts.guest_bits);
                }}
            }}
            emit_d3d_cmd(&D3dCmd::DestroyTexture {{ tex_id }});
        }}
    }}
    res
}}

fn lock_tex_common(sys: &mut dyn System, tex_id: u32, p_locked: u32) -> u32 {{
    if p_locked == 0 {{
        return D3D_OK;
    }}
    let (mut bits, pitch, total_bytes) = {{
        let st = generic_get_state::<GalD3dState>(sys);
        let Some(ts) = st.textures.get(&tex_id) else {{
            return 0x80004005u32;
        }};
        (ts.guest_bits, ts.pitch, ts.pitch * ts.height)
    }};
    if bits == 0 && total_bytes > 0 {{
        bits = sys.memory().alloc(total_bytes);
        let mut st = generic_get_state::<GalD3dState>(sys);
        if let Some(ts) = st.textures.get_mut(&tex_id) {{
            ts.guest_bits = bits;
        }}
    }}
    let mem = sys.mem();
    mem.put_pod::<i32>(p_locked, pitch as i32);
    mem.put_pod::<u32>(p_locked + 4, bits);
    D3D_OK
}}

fn unlock_tex_common(sys: &mut dyn System, tex_id: u32) {{
    let info = {{
        let st = generic_get_state::<GalD3dState>(sys);
        st.textures.get(&tex_id).map(|ts| (ts.width, ts.height, ts.format, ts.pitch, ts.guest_bits))
    }};
    if let Some((w, h, fmt, pitch, bits)) = info {{
        if bits != 0 && w > 0 && h > 0 {{
            let len = pitch * h;
            let raw = sys.mem().sub32(bits, len);
            let rgba = convert_texture_to_rgba(raw, w, h, pitch, fmt);
            emit_d3d_cmd(&D3dCmd::UploadTexture {{ tex_id, width: w, height: h, rgba: &rgba }});
        }}
    }}
}}

unsafe fn shim_d3d_tex_lock(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let this = arg_u32(mem, sp, 0);
    let p_locked = arg_u32(mem, sp, 2);
    let tex_id = mem.get_pod::<u32>(this + 4);
    ABIReturn::U32(lock_tex_common(sys, tex_id, p_locked))
}}

unsafe fn shim_d3d_tex_unlock(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let this = arg_u32(sys.mem(), sp, 0);
    let tex_id = sys.mem().get_pod::<u32>(this + 4);
    unlock_tex_common(sys, tex_id);
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_tex_desc(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let this = arg_u32(mem, sp, 0);
    let p_desc = arg_u32(mem, sp, 2);
    let tex_id = mem.get_pod::<u32>(this + 4);
    let info = generic_get_state::<GalD3dState>(sys)
        .textures
        .get(&tex_id)
        .map(|ts| (ts.format, ts.width, ts.height));
    if let Some((fmt, w, h)) = info {{
        if p_desc != 0 {{
            let mem = sys.mem();
            mem.put_pod::<u32>(p_desc, fmt);
            mem.put_pod::<u32>(p_desc + 4, 3);
            mem.put_pod::<u32>(p_desc + 8, 0);
            mem.put_pod::<u32>(p_desc + 12, 1);
            mem.put_pod::<u32>(p_desc + 16, 0);
            mem.put_pod::<u32>(p_desc + 20, 0);
            mem.put_pod::<u32>(p_desc + 24, w);
            mem.put_pod::<u32>(p_desc + 28, h);
        }}
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_tex_surf(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (this, pp_surf) = {{
        let mem = sys.mem();
        (arg_u32(mem, sp, 0), arg_u32(mem, sp, 2))
    }};
    let tex_id = sys.mem().get_pod::<u32>(this + 4);
    let vtbl = {{
        let st = generic_get_state::<GalD3dState>(sys);
        if sys.mem().get_pod::<u32>(this) == st.tex8_vtbl {{ st.surf8_vtbl }} else {{ st.surf9_vtbl }}
    }};
    if pp_surf != 0 {{
        let surf = alloc_com_obj(sys, vtbl, tex_id);
        sys.mem().put_pod::<u32>(pp_surf, surf);
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_surf_lock(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let this = arg_u32(mem, sp, 0);
    let p_locked = arg_u32(mem, sp, 1);
    let tex_id = mem.get_pod::<u32>(this + 4);
    ABIReturn::U32(lock_tex_common(sys, tex_id, p_locked))
}}

unsafe fn shim_d3d_surf_unlock(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let this = arg_u32(sys.mem(), sp, 0);
    let tex_id = sys.mem().get_pod::<u32>(this + 4);
    unlock_tex_common(sys, tex_id);
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_surf_desc(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let this = arg_u32(mem, sp, 0);
    let p_desc = arg_u32(mem, sp, 1);
    let tex_id = mem.get_pod::<u32>(this + 4);
    let info = generic_get_state::<GalD3dState>(sys)
        .textures
        .get(&tex_id)
        .map(|ts| (ts.format, ts.width, ts.height));
    if let Some((fmt, w, h)) = info {{
        if p_desc != 0 {{
            let mem = sys.mem();
            mem.put_pod::<u32>(p_desc, fmt);
            mem.put_pod::<u32>(p_desc + 4, 3);
            mem.put_pod::<u32>(p_desc + 24, w);
            mem.put_pod::<u32>(p_desc + 28, h);
        }}
    }}
    ABIReturn::U32(D3D_OK)
}}

fn create_buffer_common(sys: &mut dyn System, len: u32, pp_out: u32) -> ABIReturn {{
    let guest_addr = sys.memory().alloc(len.max(64));
    let (id, vtbl) = {{
        let mut st = generic_get_state::<GalD3dState>(sys);
        st.next_id = st.next_id.wrapping_add(1).max(1);
        let id = st.next_id;
        st.buffers.insert(id, BufferState {{ size: len, guest_addr }});
        let vtbl = if st.vb9_vtbl != 0 {{ st.vb9_vtbl }} else {{ st.vb8_vtbl }};
        (id, vtbl)
    }};
    if pp_out != 0 {{
        let obj = alloc_com_obj(sys, vtbl, id);
        sys.mem().put_pod::<u32>(pp_out, obj);
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d9_create_vb(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (len, out) = {{
        let mem = sys.mem();
        (arg_u32(mem, sp, 1), arg_u32(mem, sp, 5))
    }};
    create_buffer_common(sys, len, out)
}}

unsafe fn shim_d3d9_create_ib(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (len, out) = {{
        let mem = sys.mem();
        (arg_u32(mem, sp, 1), arg_u32(mem, sp, 5))
    }};
    create_buffer_common(sys, len, out)
}}

unsafe fn shim_d3d8_create_vb(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (len, out) = {{
        let mem = sys.mem();
        (arg_u32(mem, sp, 1), arg_u32(mem, sp, 5))
    }};
    create_buffer_common(sys, len, out)
}}

unsafe fn shim_d3d8_create_ib(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (len, out) = {{
        let mem = sys.mem();
        (arg_u32(mem, sp, 1), arg_u32(mem, sp, 5))
    }};
    create_buffer_common(sys, len, out)
}}

unsafe fn shim_d3d_buf_lock(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let this = arg_u32(mem, sp, 0);
    let offset = arg_u32(mem, sp, 1);
    let pp_data = arg_u32(mem, sp, 3);
    let buf_id = mem.get_pod::<u32>(this + 4);
    let addr = generic_get_state::<GalD3dState>(sys)
        .buffers
        .get(&buf_id)
        .map(|b| b.guest_addr.wrapping_add(offset))
        .unwrap_or(0);
    if pp_data != 0 {{
        sys.mem().put_pod::<u32>(pp_data, addr);
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_buf_unlock(_sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_buf_release(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let res = unsafe {{ shim_com_release(sys, sp) }};
    if matches!(res, ABIReturn::U32(0)) {{
        let this = arg_u32(sys.mem(), sp, 0);
        if this != 0 {{
            let id = sys.mem().get_pod::<u32>(this + 4);
            if let Some(bs) = generic_get_state::<GalD3dState>(sys).buffers.remove(&id) {{
                if bs.guest_addr != 0 {{
                    sys.memory().process_heap.free(sys.mem(), bs.guest_addr);
                }}
            }}
        }}
    }}
    res
}}

unsafe fn shim_d3d_set_texture(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let stage = arg_u32(mem, sp, 1);
    let tex_obj = arg_u32(mem, sp, 2);
    if stage == 0 {{
        let tex_id = if tex_obj != 0 {{ mem.get_pod::<u32>(tex_obj + 4) }} else {{ 0 }};
        generic_get_state::<GalD3dState>(sys).active_tex_id = tex_id;
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_set_fvf(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let fvf = arg_u32(sys.mem(), sp, 1);
    generic_get_state::<GalD3dState>(sys).fvf = fvf;
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d9_set_stream(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    if arg_u32(mem, sp, 1) == 0 {{
        let vb_obj = arg_u32(mem, sp, 2);
        let offset = arg_u32(mem, sp, 3);
        let stride = arg_u32(mem, sp, 4);
        let mut st = generic_get_state::<GalD3dState>(sys);
        st.stream0_vb = if vb_obj != 0 {{ mem.get_pod::<u32>(vb_obj + 4) }} else {{ 0 }};
        st.stream0_offset = offset;
        st.stream0_stride = stride;
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d8_set_stream(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    if arg_u32(mem, sp, 1) == 0 {{
        let vb_obj = arg_u32(mem, sp, 2);
        let stride = arg_u32(mem, sp, 3);
        let mut st = generic_get_state::<GalD3dState>(sys);
        st.stream0_vb = if vb_obj != 0 {{ mem.get_pod::<u32>(vb_obj + 4) }} else {{ 0 }};
        st.stream0_offset = 0;
        st.stream0_stride = stride;
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d9_set_indices(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let ib_obj = arg_u32(mem, sp, 1);
    let ib_id = if ib_obj != 0 {{ mem.get_pod::<u32>(ib_obj + 4) }} else {{ 0 }};
    generic_get_state::<GalD3dState>(sys).active_ib = ib_id;
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d8_set_indices(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let ib_obj = arg_u32(mem, sp, 1);
    let ib_id = if ib_obj != 0 {{ mem.get_pod::<u32>(ib_obj + 4) }} else {{ 0 }};
    generic_get_state::<GalD3dState>(sys).active_ib = ib_id;
    ABIReturn::U32(D3D_OK)
}}

fn vert_count_for_prim(prim_type: u32, prim_count: u32) -> u32 {{
    match prim_type {{
        D3DPT_TRIANGLELIST => prim_count.saturating_mul(3),
        D3DPT_TRIANGLESTRIP | D3DPT_TRIANGLEFAN => prim_count.saturating_add(2),
        1 => prim_count,
        2 => prim_count.saturating_mul(2),
        3 => prim_count.saturating_add(1),
        _ => 0,
    }}
}}

unsafe fn shim_d3d_draw_prim_up(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (prim_type, prim_count, vptr, stride, fvf, tex_id) = {{
        let mem = sys.mem();
        let st = generic_get_state::<GalD3dState>(sys);
        (
            arg_u32(mem, sp, 1),
            arg_u32(mem, sp, 2),
            arg_u32(mem, sp, 3),
            arg_u32(mem, sp, 4),
            st.fvf,
            st.active_tex_id,
        )
    }};
    let vcount = vert_count_for_prim(prim_type, prim_count).min(4096);
    if vptr != 0 && vcount > 0 {{
        let verts = decode_fvf_vertices(sys.mem(), fvf, vptr, vcount, stride);
        let tris = expand_primitives_to_triangles(prim_type, &verts);
        if !tris.is_empty() {{
            emit_d3d_cmd(&D3dCmd::DrawVertices {{ tex_id, prim_type: D3DPT_TRIANGLELIST, vertices: &tris }});
        }}
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_draw_prim(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (prim_type, start_vtx, prim_count, vb_id, offset, stride, fvf, tex_id) = {{
        let mem = sys.mem();
        let st = generic_get_state::<GalD3dState>(sys);
        (
            arg_u32(mem, sp, 1),
            arg_u32(mem, sp, 2),
            arg_u32(mem, sp, 3),
            st.stream0_vb,
            st.stream0_offset,
            st.stream0_stride,
            st.fvf,
            st.active_tex_id,
        )
    }};
    let vb_addr = generic_get_state::<GalD3dState>(sys)
        .buffers
        .get(&vb_id)
        .map(|b| b.guest_addr)
        .unwrap_or(0);
    let vcount = vert_count_for_prim(prim_type, prim_count).min(4096);
    if vb_addr != 0 && vcount > 0 && stride > 0 {{
        let ptr = vb_addr.wrapping_add(offset).wrapping_add(start_vtx * stride);
        let verts = decode_fvf_vertices(sys.mem(), fvf, ptr, vcount, stride);
        let tris = expand_primitives_to_triangles(prim_type, &verts);
        if !tris.is_empty() {{
            emit_d3d_cmd(&D3dCmd::DrawVertices {{ tex_id, prim_type: D3DPT_TRIANGLELIST, vertices: &tris }});
        }}
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_draw_indexed_prim_up(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (prim_type, min_vtx, num_vtx, prim_count, idx_ptr, idx_fmt, vptr, stride, fvf, tex_id) = {{
        let mem = sys.mem();
        let st = generic_get_state::<GalD3dState>(sys);
        (
            arg_u32(mem, sp, 1),
            arg_u32(mem, sp, 2),
            arg_u32(mem, sp, 3),
            arg_u32(mem, sp, 4),
            arg_u32(mem, sp, 5),
            arg_u32(mem, sp, 6),
            arg_u32(mem, sp, 7),
            arg_u32(mem, sp, 8),
            st.fvf,
            st.active_tex_id,
        )
    }};
    let icount = vert_count_for_prim(prim_type, prim_count).min(4096);
    let vtotal = min_vtx.saturating_add(num_vtx).min(4096);
    if idx_ptr != 0 && vptr != 0 && icount > 0 && vtotal > 0 {{
        let mem = sys.mem();
        let base_verts = decode_fvf_vertices(mem, fvf, vptr, vtotal, stride);
        let is32 = idx_fmt == 102;
        let mut indexed = Vec::with_capacity(icount as usize);
        for i in 0..icount {{
            let idx = if is32 {{
                mem.get_pod::<u32>(idx_ptr + i * 4)
            }} else {{
                mem.get_pod::<u16>(idx_ptr + i * 2) as u32
            }} as usize;
            if idx < base_verts.len() {{
                indexed.push(base_verts[idx]);
            }}
        }}
        let tris = expand_primitives_to_triangles(prim_type, &indexed);
        if !tris.is_empty() {{
            emit_d3d_cmd(&D3dCmd::DrawVertices {{ tex_id, prim_type: D3DPT_TRIANGLELIST, vertices: &tris }});
        }}
    }}
    ABIReturn::U32(D3D_OK)
}}

unsafe fn shim_d3d_draw_indexed_prim(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let (prim_type, base_vtx, num_vtx, start_idx, prim_count, vb_id, offset, stride, ib_id, fvf, tex_id) = {{
        let mem = sys.mem();
        let st = generic_get_state::<GalD3dState>(sys);
        (
            arg_u32(mem, sp, 1),
            arg_u32(mem, sp, 2) as i32,
            arg_u32(mem, sp, 4),
            arg_u32(mem, sp, 5),
            arg_u32(mem, sp, 6),
            st.stream0_vb,
            st.stream0_offset,
            st.stream0_stride,
            st.active_ib,
            st.fvf,
            st.active_tex_id,
        )
    }};
    let (vb_addr, ib_addr) = {{
        let st = generic_get_state::<GalD3dState>(sys);
        (
            st.buffers.get(&vb_id).map(|b| b.guest_addr).unwrap_or(0),
            st.buffers.get(&ib_id).map(|b| b.guest_addr).unwrap_or(0),
        )
    }};
    let icount = vert_count_for_prim(prim_type, prim_count).min(4096);
    if vb_addr != 0 && ib_addr != 0 && icount > 0 && stride > 0 {{
        let mem = sys.mem();
        let vtotal = num_vtx.min(4096);
        let base_ptr = (vb_addr as i64 + offset as i64 + (base_vtx as i64) * (stride as i64)).max(0) as u32;
        let base_verts = decode_fvf_vertices(mem, fvf, base_ptr, vtotal, stride);
        let mut indexed = Vec::with_capacity(icount as usize);
        for i in 0..icount {{
            let idx = mem.get_pod::<u16>(ib_addr + (start_idx + i) * 2) as usize;
            if idx < base_verts.len() {{
                indexed.push(base_verts[idx]);
            }}
        }}
        let tris = expand_primitives_to_triangles(prim_type, &indexed);
        if !tris.is_empty() {{
            emit_d3d_cmd(&D3dCmd::DrawVertices {{ tex_id, prim_type: D3DPT_TRIANGLELIST, vertices: &tris }});
        }}
    }}
    ABIReturn::U32(D3D_OK)
}}

static SHIM_D3D9_CREATE: Shim = Shim {{ name: "Direct3DCreate9", func: Handler::Sync(shim_direct3d_create9) }};
static SHIM_D3D8_CREATE: Shim = Shim {{ name: "Direct3DCreate8", func: Handler::Sync(shim_direct3d_create8) }};
static SHIM_D3D_ADAPTER_COUNT: Shim = Shim {{ name: "GetAdapterCount", func: Handler::Sync(shim_d3d_adapter_count) }};
static SHIM_D3D_ADAPTER_IDENT: Shim = Shim {{ name: "GetAdapterIdentifier", func: Handler::Sync(shim_d3d_adapter_ident) }};
static SHIM_D3D_DISPLAY_MODE: Shim = Shim {{ name: "GetAdapterDisplayMode", func: Handler::Sync(shim_d3d_display_mode) }};
static SHIM_D3D_GET_CAPS: Shim = Shim {{ name: "GetDeviceCaps", func: Handler::Sync(shim_d3d_get_caps) }};
static SHIM_D3D9_CREATE_DEVICE: Shim = Shim {{ name: "IDirect3D9::CreateDevice", func: Handler::Sync(shim_d3d9_create_device) }};
static SHIM_D3D8_CREATE_DEVICE: Shim = Shim {{ name: "IDirect3D8::CreateDevice", func: Handler::Sync(shim_d3d8_create_device) }};
static SHIM_D3D_DEV_RELEASE: Shim = Shim {{ name: "IDirect3DDevice::Release", func: Handler::Sync(shim_d3d_dev_release) }};
static SHIM_D3D_RESET: Shim = Shim {{ name: "Reset", func: Handler::Sync(shim_d3d_reset) }};
static SHIM_D3D_PRESENT: Shim = Shim {{ name: "Present", func: Handler::Sync(shim_d3d_present) }};
static SHIM_D3D_BEGIN_SCENE: Shim = Shim {{ name: "BeginScene", func: Handler::Sync(shim_d3d_begin_scene) }};
static SHIM_D3D_END_SCENE: Shim = Shim {{ name: "EndScene", func: Handler::Sync(shim_d3d_end_scene) }};
static SHIM_D3D_CLEAR: Shim = Shim {{ name: "Clear", func: Handler::Sync(shim_d3d_clear) }};
static SHIM_D3D_SET_VIEWPORT: Shim = Shim {{ name: "SetViewport", func: Handler::Sync(shim_d3d_set_viewport) }};
static SHIM_D3D9_CREATE_TEXTURE: Shim = Shim {{ name: "CreateTexture9", func: Handler::Sync(shim_d3d9_create_texture) }};
static SHIM_D3D8_CREATE_TEXTURE: Shim = Shim {{ name: "CreateTexture8", func: Handler::Sync(shim_d3d8_create_texture) }};
static SHIM_D3D_TEX_RELEASE: Shim = Shim {{ name: "Texture::Release", func: Handler::Sync(shim_d3d_tex_release) }};
static SHIM_D3D_TEX_LOCK: Shim = Shim {{ name: "Texture::LockRect", func: Handler::Sync(shim_d3d_tex_lock) }};
static SHIM_D3D_TEX_UNLOCK: Shim = Shim {{ name: "Texture::UnlockRect", func: Handler::Sync(shim_d3d_tex_unlock) }};
static SHIM_D3D_TEX_DESC: Shim = Shim {{ name: "Texture::GetLevelDesc", func: Handler::Sync(shim_d3d_tex_desc) }};
static SHIM_D3D_TEX_SURF: Shim = Shim {{ name: "Texture::GetSurfaceLevel", func: Handler::Sync(shim_d3d_tex_surf) }};
static SHIM_D3D_SURF_LOCK: Shim = Shim {{ name: "Surface::LockRect", func: Handler::Sync(shim_d3d_surf_lock) }};
static SHIM_D3D_SURF_UNLOCK: Shim = Shim {{ name: "Surface::UnlockRect", func: Handler::Sync(shim_d3d_surf_unlock) }};
static SHIM_D3D_SURF_DESC: Shim = Shim {{ name: "Surface::GetDesc", func: Handler::Sync(shim_d3d_surf_desc) }};
static SHIM_D3D9_CREATE_VB: Shim = Shim {{ name: "CreateVertexBuffer9", func: Handler::Sync(shim_d3d9_create_vb) }};
static SHIM_D3D9_CREATE_IB: Shim = Shim {{ name: "CreateIndexBuffer9", func: Handler::Sync(shim_d3d9_create_ib) }};
static SHIM_D3D8_CREATE_VB: Shim = Shim {{ name: "CreateVertexBuffer8", func: Handler::Sync(shim_d3d8_create_vb) }};
static SHIM_D3D8_CREATE_IB: Shim = Shim {{ name: "CreateIndexBuffer8", func: Handler::Sync(shim_d3d8_create_ib) }};
static SHIM_D3D_BUF_LOCK: Shim = Shim {{ name: "Buffer::Lock", func: Handler::Sync(shim_d3d_buf_lock) }};
static SHIM_D3D_BUF_UNLOCK: Shim = Shim {{ name: "Buffer::Unlock", func: Handler::Sync(shim_d3d_buf_unlock) }};
static SHIM_D3D_BUF_RELEASE: Shim = Shim {{ name: "Buffer::Release", func: Handler::Sync(shim_d3d_buf_release) }};
static SHIM_D3D_SET_TEXTURE: Shim = Shim {{ name: "SetTexture", func: Handler::Sync(shim_d3d_set_texture) }};
static SHIM_D3D_SET_FVF: Shim = Shim {{ name: "SetFVF", func: Handler::Sync(shim_d3d_set_fvf) }};
static SHIM_D3D9_SET_STREAM: Shim = Shim {{ name: "SetStreamSource9", func: Handler::Sync(shim_d3d9_set_stream) }};
static SHIM_D3D8_SET_STREAM: Shim = Shim {{ name: "SetStreamSource8", func: Handler::Sync(shim_d3d8_set_stream) }};
static SHIM_D3D9_SET_INDICES: Shim = Shim {{ name: "SetIndices9", func: Handler::Sync(shim_d3d9_set_indices) }};
static SHIM_D3D8_SET_INDICES: Shim = Shim {{ name: "SetIndices8", func: Handler::Sync(shim_d3d8_set_indices) }};
static SHIM_D3D_DRAW_PRIM: Shim = Shim {{ name: "DrawPrimitive", func: Handler::Sync(shim_d3d_draw_prim) }};
static SHIM_D3D_DRAW_INDEXED_PRIM: Shim = Shim {{ name: "DrawIndexedPrimitive", func: Handler::Sync(shim_d3d_draw_indexed_prim) }};
static SHIM_D3D_DRAW_PRIM_UP: Shim = Shim {{ name: "DrawPrimitiveUP", func: Handler::Sync(shim_d3d_draw_prim_up) }};
static SHIM_D3D_DRAW_INDEXED_PRIM_UP: Shim = Shim {{ name: "DrawIndexedPrimitiveUP", func: Handler::Sync(shim_d3d_draw_indexed_prim_up) }};

/* -------- xaudio2 & quartz -------- */

unsafe fn shim_xaudio2_create(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let pp_xa2 = arg_u32(sys.mem(), sp, 0);
    let vtbl = generic_get_state::<GalD3dState>(sys).xa2_vtbl;
    if pp_xa2 != 0 {{
        let obj = alloc_com_obj(sys, vtbl, 1);
        sys.mem().put_pod::<u32>(pp_xa2, obj);
    }}
    ABIReturn::U32(0)
}}

unsafe fn shim_xa2_create_master_voice(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let pp_voice = arg_u32(sys.mem(), sp, 1);
    let vtbl = generic_get_state::<GalD3dState>(sys).xa2_voice_vtbl;
    if pp_voice != 0 {{
        let obj = alloc_com_obj(sys, vtbl, 1);
        sys.mem().put_pod::<u32>(pp_voice, obj);
    }}
    ABIReturn::U32(0)
}}

unsafe fn shim_xa2_create_source_voice(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let pp_voice = arg_u32(sys.mem(), sp, 1);
    let vtbl = generic_get_state::<GalD3dState>(sys).xa2_voice_vtbl;
    if pp_voice != 0 {{
        let obj = alloc_com_obj(sys, vtbl, 2);
        sys.mem().put_pod::<u32>(pp_voice, obj);
    }}
    ABIReturn::U32(0)
}}

unsafe fn shim_quartz_get_class_object(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let ppv = arg_u32(sys.mem(), sp, 2);
    let vtbl = generic_get_state::<GalD3dState>(sys).quartz_vtbl;
    if ppv != 0 {{
        let obj = alloc_com_obj(sys, vtbl, 1);
        sys.mem().put_pod::<u32>(ppv, obj);
    }}
    ABIReturn::U32(0)
}}

unsafe fn shim_quartz_create_instance(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let ppv = arg_u32(sys.mem(), sp, 3);
    let vtbl = generic_get_state::<GalD3dState>(sys).quartz_vtbl;
    if ppv != 0 {{
        let obj = alloc_com_obj(sys, vtbl, 2);
        sys.mem().put_pod::<u32>(ppv, obj);
    }}
    ABIReturn::U32(0)
}}

static SHIM_XA2_CREATE: Shim = Shim {{ name: "XAudio2Create", func: Handler::Sync(shim_xaudio2_create) }};
static SHIM_XA2_MASTER: Shim = Shim {{ name: "CreateMasteringVoice", func: Handler::Sync(shim_xa2_create_master_voice) }};
static SHIM_XA2_SOURCE: Shim = Shim {{ name: "CreateSourceVoice", func: Handler::Sync(shim_xa2_create_source_voice) }};
static SHIM_QUARTZ_GCO: Shim = Shim {{ name: "DllGetClassObject", func: Handler::Sync(shim_quartz_get_class_object) }};
static SHIM_QUARTZ_CI: Shim = Shim {{ name: "CreateInstance", func: Handler::Sync(shim_quartz_create_instance) }};

fn register_synthetic_module(
    sys: &mut dyn System,
    module_name: &str,
    base: u32,
    exports_list: Vec<(&'static str, u32)>,
) -> HMODULE {{
    let mut names = HashMap::new();
    let mut fns = Vec::with_capacity(exports_list.len());
    for (name, addr) in exports_list {{
        names.insert(name.as_bytes().to_vec(), addr);
        fns.push(addr);
    }}
    let module = kernel32::loader::Module {{
        name: module_name.to_string(),
        image_base: base,
        exports: kernel32::loader::Exports {{
            names,
            ordinal_base: 1,
            fns,
        }},
        dynamic_imports: Default::default(),
        resources: None,
        entry_point: None,
    }};
    let hmod = HMODULE::from_raw(base);
    kernel32::get_state(sys).modules.insert(hmod, module);
    hmod
}}

pub fn try_load_synthetic_dll(sys: &mut dyn System, filename: &str) -> Option<HMODULE> {{
    let norm = filename.to_ascii_lowercase();
    let base_name = norm.rsplit(|c| c == '\\\\' || c == '/').next().unwrap_or(&norm);
    match base_name {{
        "shell32.dll" => {{
            let (base, mut arena) = TrampolineArena::alloc_in_system(sys, "shell32.dll", 0x1000);
            let f_a = arena.emit(sys, &SHIM_SH_FOLDER_A, 20, false);
            let f_w = arena.emit(sys, &SHIM_SH_FOLDER_W, 20, false);
            let s_a = arena.emit(sys, &SHIM_SH_SPEC_A, 16, false);
            let s_w = arena.emit(sys, &SHIM_SH_SPEC_W, 16, false);
            let e_a = arena.emit(sys, &SHIM_SH_EXEC, 24, false);
            let argv = arena.emit(sys, &SHIM_SH_ARGV, 8, false);
            let noop = arena.emit(sys, &SHIM_COM_OK, 4, false);
            arena.finish(sys);
            Some(register_synthetic_module(
                sys,
                "shell32.dll",
                base,
                vec![
                    ("SHGetFolderPathA", f_a),
                    ("SHGetFolderPathW", f_w),
                    ("SHGetSpecialFolderPathA", s_a),
                    ("SHGetSpecialFolderPathW", s_w),
                    ("ShellExecuteA", e_a),
                    ("ShellExecuteW", e_a),
                    ("CommandLineToArgvW", argv),
                    ("DragAcceptFiles", noop),
                    ("DragFinish", noop),
                ],
            ))
        }}
        "d3d9.dll" => {{
            let (base, mut arena) = TrampolineArena::alloc_in_system(sys, "d3d9.dll", 0x3000);
            ensure_d3d9_vtables(sys, &mut arena);
            let create9 = arena.emit(sys, &SHIM_D3D9_CREATE, 4, false);
            let noop = arena.emit(sys, &SHIM_COM_OK, 0, false);
            arena.finish(sys);
            Some(register_synthetic_module(
                sys,
                "d3d9.dll",
                base,
                vec![
                    ("Direct3DCreate9", create9),
                    ("D3DPERF_BeginEvent", noop),
                    ("D3DPERF_EndEvent", noop),
                    ("D3DPERF_SetMarker", noop),
                ],
            ))
        }}
        "d3d8.dll" => {{
            let (base, mut arena) = TrampolineArena::alloc_in_system(sys, "d3d8.dll", 0x3000);
            ensure_d3d8_vtables(sys, &mut arena);
            let create8 = arena.emit(sys, &SHIM_D3D8_CREATE, 4, false);
            arena.finish(sys);
            Some(register_synthetic_module(
                sys,
                "d3d8.dll",
                base,
                vec![("Direct3DCreate8", create8)],
            ))
        }}
        "xaudio2_7.dll" | "xaudio2_8.dll" | "xaudio2_9.dll" | "xaudio2_6.dll" => {{
            let (base, mut arena) = TrampolineArena::alloc_in_system(sys, base_name, 0x1000);
            let stubs = ensure_noop_stubs(sys, &mut arena);
            let qi = arena.emit(sys, &SHIM_COM_QI, 12, false);
            let addref = arena.emit(sys, &SHIM_COM_ADDREF, 4, false);
            let rel = arena.emit(sys, &SHIM_COM_RELEASE, 4, false);
            let create_src = arena.emit(sys, &SHIM_XA2_SOURCE, 28, false);
            let create_master = arena.emit(sys, &SHIM_XA2_MASTER, 24, false);
            let xa2_slots = [
                qi, addref, rel, stubs[2], stubs[2], create_src, stubs[7], create_master,
                stubs[1], stubs[1], stubs[2], stubs[2], stubs[3],
            ];
            let xa2_vtbl = arena.alloc_u32_table(sys, &xa2_slots);
            let mut voice_slots = vec![stubs[1]; 32];
            voice_slots[0] = stubs[2];
            voice_slots[1] = stubs[3];
            voice_slots[2] = stubs[5];
            voice_slots[3] = stubs[5];
            voice_slots[4] = stubs[1];
            let voice_vtbl = arena.alloc_u32_table(sys, &voice_slots);
            {{
                let mut st = generic_get_state::<GalD3dState>(sys);
                st.xa2_vtbl = xa2_vtbl;
                st.xa2_voice_vtbl = voice_vtbl;
            }}
            let xa2_create = arena.emit(sys, &SHIM_XA2_CREATE, 12, false);
            arena.finish(sys);
            Some(register_synthetic_module(
                sys,
                base_name,
                base,
                vec![("XAudio2Create", xa2_create)],
            ))
        }}
        "quartz.dll" => {{
            let (base, mut arena) = TrampolineArena::alloc_in_system(sys, "quartz.dll", 0x1000);
            let stubs = ensure_noop_stubs(sys, &mut arena);
            let qi = arena.emit(sys, &SHIM_COM_QI, 12, false);
            let addref = arena.emit(sys, &SHIM_COM_ADDREF, 4, false);
            let rel = arena.emit(sys, &SHIM_COM_RELEASE, 4, false);
            let ci = arena.emit(sys, &SHIM_QUARTZ_CI, 16, false);
            let mut q_slots = vec![stubs[2]; 24];
            q_slots[0] = qi;
            q_slots[1] = addref;
            q_slots[2] = rel;
            q_slots[3] = ci;
            let q_vtbl = arena.alloc_u32_table(sys, &q_slots);
            generic_get_state::<GalD3dState>(sys).quartz_vtbl = q_vtbl;
            let gco = arena.emit(sys, &SHIM_QUARTZ_GCO, 12, false);
            arena.finish(sys);
            Some(register_synthetic_module(
                sys,
                "quartz.dll",
                base,
                vec![("DllGetClassObject", gco)],
            ))
        }}
        _ => None,
    }}
}}

/* -------- KiriKiri iTVPFunctionExporter (TJS_INTF_METHOD == __cdecl) -------- */

unsafe fn shim_tvp_noop(_sys: &mut dyn System, _sp: u32) -> ABIReturn {{
    ABIReturn::U32(0)
}}

fn resolve_tvp_functions_impl(sys: &mut dyn System, name_arr: u32, fn_arr: u32, count: u32, wide: bool) -> u32 {{
    let stub = generic_get_state::<GalKrkrExporterState>(sys).stub_func;
    let mut all_ok = true;
    for i in 0..count.min(2048) {{
        let name_ptr = sys.mem().get_pod::<u32>(name_arr + i * 4);
        let sym = if wide {{
            read_wide_cstr(sys.mem(), name_ptr)
        }} else {{
            read_ansi_cstr(sys.mem(), name_ptr)
        }};
        if sym.is_empty() {{
            if fn_arr != 0 {{
                sys.mem().put_pod::<u32>(fn_arr + i * 4, 0);
            }}
            all_ok = false;
        }} else {{
            if fn_arr != 0 {{
                sys.mem().put_pod::<u32>(fn_arr + i * 4, stub);
            }}
            let mut st = generic_get_state::<GalKrkrExporterState>(sys);
            st.queries_handled = st.queries_handled.saturating_add(1);
        }}
    }}
    if all_ok {{ 1 }} else {{ 0 }}
}}

unsafe fn shim_tvp_query_wide(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let name_arr = arg_u32(mem, sp, 1);
    let fn_arr = arg_u32(mem, sp, 2);
    let count = arg_u32(mem, sp, 3);
    ABIReturn::U32(resolve_tvp_functions_impl(sys, name_arr, fn_arr, count, true))
}}

unsafe fn shim_tvp_query_narrow(sys: &mut dyn System, sp: u32) -> ABIReturn {{
    let mem = sys.mem();
    let name_arr = arg_u32(mem, sp, 1);
    let fn_arr = arg_u32(mem, sp, 2);
    let count = arg_u32(mem, sp, 3);
    ABIReturn::U32(resolve_tvp_functions_impl(sys, name_arr, fn_arr, count, false))
}}

static SHIM_TVP_QUERY_W: Shim = Shim {{ name: "QueryFunctions", func: Handler::Sync(shim_tvp_query_wide) }};
static SHIM_TVP_QUERY_A: Shim = Shim {{ name: "QueryFunctionsByNarrowString", func: Handler::Sync(shim_tvp_query_narrow) }};
static SHIM_TVP_NOOP: Shim = Shim {{ name: "TVPExportedStub", func: Handler::Sync(shim_tvp_noop) }};

/// Build a guest iTVPFunctionExporter object whose __cdecl slots resolve TVP imports.
pub fn create_tvp_function_exporter(sys: &mut dyn System) -> u32 {{
    let existing = generic_get_state::<GalKrkrExporterState>(sys).exporter_obj;
    if existing != 0 {{
        return existing;
    }}
    let (_, mut arena) = TrampolineArena::alloc_in_system(sys, "tvp_exporter", 0x1000);
    let q_wide = arena.emit(sys, &SHIM_TVP_QUERY_W, 16, true);
    let q_narrow = arena.emit(sys, &SHIM_TVP_QUERY_A, 16, true);
    let tvp_stub = arena.emit(sys, &SHIM_TVP_NOOP, 0, true);
    let vtbl = arena.alloc_u32_table(sys, &[q_wide, q_narrow]);
    arena.finish(sys);
    let obj = alloc_com_obj(sys, vtbl, 1);
    let mut st = generic_get_state::<GalKrkrExporterState>(sys);
    st.exporter_obj = obj;
    st.stub_func = tvp_stub;
    obj
}}

pub fn krkr_queries_handled(sys: &dyn System) -> u32 {{
    generic_get_state::<GalKrkrExporterState>(sys).queries_handled
}}
""",
        encoding="utf-8",
    )


def patch_x86_exports(root: Path) -> None:
    x86_lib = root / "x86" / "src" / "lib.rs"
    src = x86_lib.read_text(encoding="utf-8")
    src = replace_once(
        src,
        "pub use crate::x86::{CPU, CPUState, X86};",
        "pub use crate::fpu::Status as FpuStatus;\npub use crate::registers::Flags;\npub use crate::x86::{CPU, CPUState, X86};",
        "x86/src/lib.rs Flags & FpuStatus exports",
    )
    x86_lib.write_text(src, encoding="utf-8")


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <retrowin32_src_dir>", file=sys.stderr)
        return 1

    root = Path(sys.argv[1])
    boxmem = root / "memory" / "src" / "boxmem.rs"
    if not boxmem.is_file():
        print(f"ERROR: Missing retrowin32 source at {root}", file=sys.stderr)
        return 1

    box_text = boxmem.read_text(encoding="utf-8")
    if MARKER in box_text:
        print(f"retrowin32 already patched ({MARKER}): {root}")
        return 0
    if "GALNEXUS_RETROWIN32_PATCHED_" in box_text:
        print(f"Resetting older retrowin32 patch before applying {MARKER} in {root}")
        subprocess.run(["git", "-C", str(root), "checkout", "--", "."], check=True)
        subprocess.run(["git", "-C", str(root), "clean", "-fd"], check=True)

    patch_workspace_cargos(root)
    patch_boxmem(root)
    patch_str16(root)
    patch_winapi_encoding(root)
    patch_kernel32_nls_ini(root)
    patch_advapi32(root)
    patch_gdi32_and_user32(root)
    patch_winmm_and_machine(root)
    patch_synthetic_dlls_and_system(root)
    patch_x86_exports(root)

    print(f"Successfully patched retrowin32 ({MARKER}) at {root}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

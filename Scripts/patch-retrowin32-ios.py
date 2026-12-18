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


MARKER = "GALNEXUS_RETROWIN32_PATCHED_V3"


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

#[derive(Default)]
struct SessionHooks {{
    text_hook: Option<TextHookFn>,
    text_raster: Option<TextRasterFn>,
    mci_cmd: Option<MciCommandFn>,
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


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <retrowin32_src_dir>", file=sys.stderr)
        return 1

    root = Path(sys.argv[1])
    boxmem = root / "memory" / "src" / "boxmem.rs"
    if not boxmem.is_file():
        print(f"ERROR: Missing retrowin32 source at {root}", file=sys.stderr)
        return 1

    if MARKER in boxmem.read_text(encoding="utf-8"):
        print(f"retrowin32 already patched ({MARKER}): {root}")
        return 0

    patch_workspace_cargos(root)
    patch_boxmem(root)
    patch_str16(root)
    patch_winapi_encoding(root)
    patch_kernel32_nls_ini(root)
    patch_advapi32(root)
    patch_gdi32_and_user32(root)
    patch_winmm_and_machine(root)

    print(f"Successfully patched retrowin32 ({MARKER}) at {root}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

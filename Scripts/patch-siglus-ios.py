#!/usr/bin/env python3
"""
Idempotently patch xmoezzz/siglus_rs crates/siglus_scene_vm for headless wgpu Metal
rendering and RGBA8888 frame readback under GalCoreABI on iOS / iOS Simulator.
"""

from pathlib import Path
import subprocess
import sys


MARKER = "GALNEXUS_HEADLESS_WGPU_PATCHED_V2"
LEGACY_MARKER = "GALNEXUS_HEADLESS_WGPU_PATCHED"


def replace_once(src: str, target: str, replacement: str, label: str) -> str:
    count = src.count(target)
    if count != 1:
        raise RuntimeError(f"Expected 1 occurrence of [{label}], found {count}")
    return src.replace(target, replacement, 1)


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <siglus_rs_src_dir>", file=sys.stderr)
        return 1

    root = Path(sys.argv[1])
    render_mod = root / "crates" / "siglus_scene_vm" / "src" / "render" / "mod.rs"
    if not render_mod.is_file():
        print(f"ERROR: Missing {render_mod}", file=sys.stderr)
        return 1

    src = render_mod.read_text(encoding="utf-8")
    if MARKER in src:
        print(f"siglus_scene_vm already patched ({MARKER}): {render_mod}")
        return 0
    if LEGACY_MARKER in src:
        subprocess.run(
            ["git", "-C", str(root), "checkout", "--", "crates/siglus_scene_vm/src/render/mod.rs"],
            check=True,
        )
        src = render_mod.read_text(encoding="utf-8")

    src = replace_once(
        src,
        "#[derive(Debug)]\npub struct Renderer {\n    pub surface: wgpu::Surface<'static>,",
        f"// {MARKER}\n#[derive(Debug)]\npub struct Renderer {{\n    pub surface: Option<wgpu::Surface<'static>>,\n    headless_target: Option<RenderTargetTexture>,\n    headless_rgba: Vec<u8>,\n    headless_dirty: bool,",
        "struct Renderer fields",
    )

    src = replace_once(
        src,
        "        self.config.present_mode = replacement_present_mode;\n        self.surface = surface;",
        "        self.config.present_mode = replacement_present_mode;\n        self.surface = Some(surface);",
        "replace_surface_from_raw_handles",
    )

    old_ctor = """    async fn new_from_instance_surface(
        instance: wgpu::Instance,
        surface: wgpu::Surface<'static>,
        width: u32,
        height: u32,
        scale_factor: f32,
    ) -> Result<Self> {
        let adapter = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                apply_limit_buckets: false,
                power_preference: wgpu::PowerPreference::HighPerformance,
                compatible_surface: Some(&surface),
                force_fallback_adapter: false,
            })
            .await
            .context("request_adapter")?;

        let (device, queue) = adapter
            .request_device(&wgpu::DeviceDescriptor {
                label: Some("siglus-bg-device"),
                required_features: wgpu::Features::empty(),
                #[cfg(all(target_arch = "wasm32", target_os = "unknown"))]
                required_limits: wgpu::Limits::downlevel_webgl2_defaults(),
                #[cfg(not(all(target_arch = "wasm32", target_os = "unknown")))]
                required_limits: wgpu::Limits::default(),
                ..Default::default()
            })
            .await
            .context("request_device")?;

        let surface_caps = surface.get_capabilities(&adapter);
        // The original D3D9 renderer uses A8R8G8B8/X8R8G8B8 without
        // D3DSAMP_SRGBTEXTURE or D3DRS_SRGBWRITEENABLE.  Prefer the non-sRGB
        // surface view so texture sampling, blending, and render-target writes
        // operate directly on the stored 8-bit channel values.
        let format = surface_caps
            .formats
            .iter()
            .copied()
            .find(|f| !f.is_srgb())
            .unwrap_or(surface_caps.formats[0]);
        if format.is_srgb() {
            log::error!(
                "adapter exposes no non-sRGB surface format; D3D9 byte-space blending cannot be reproduced exactly (using {format:?})"
            );
        }

        let scale_factor = if scale_factor.is_finite() && scale_factor > 0.0 {
            scale_factor
        } else {
            1.0
        };
        let width = width.max(1);
        let height = height.max(1);
        let logical_width = ((width as f32) / scale_factor).max(1.0);
        let logical_height = ((height as f32) / scale_factor).max(1.0);
        let alpha_mode = surface_caps
            .alpha_modes
            .iter()
            .copied()
            .find(|m| *m == wgpu::CompositeAlphaMode::Opaque)
            .unwrap_or(surface_caps.alpha_modes[0]);
        let wait_display_vsync = true;
        let present_mode =
            present_mode_for_wait_display_vsync(wait_display_vsync, &surface_caps.present_modes);
        let config = wgpu::SurfaceConfiguration {
            color_space: wgpu::SurfaceColorSpace::Auto,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format,
            width,
            height,
            present_mode,
            alpha_mode,
            view_formats: vec![],
            desired_maximum_frame_latency: 2,
        };
        surface.configure(&device, &config);"""

    new_ctor = """    pub async fn new_headless(width: u32, height: u32, scale_factor: f32) -> Result<Self> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor {
            backends: wgpu::Backends::all(),
            ..wgpu::InstanceDescriptor::new_without_display_handle()
        });
        Self::new_from_instance_and_optional_surface(instance, None, width, height, scale_factor).await
    }

    pub fn new_headless_sync(width: u32, height: u32, scale_factor: f32) -> Result<Self> {
        pollster::block_on(Self::new_headless(width, height, scale_factor))
    }

    async fn new_from_instance_surface(
        instance: wgpu::Instance,
        surface: wgpu::Surface<'static>,
        width: u32,
        height: u32,
        scale_factor: f32,
    ) -> Result<Self> {
        Self::new_from_instance_and_optional_surface(
            instance,
            Some(surface),
            width,
            height,
            scale_factor,
        )
        .await
    }

    async fn new_from_instance_and_optional_surface(
        instance: wgpu::Instance,
        surface: Option<wgpu::Surface<'static>>,
        width: u32,
        height: u32,
        scale_factor: f32,
    ) -> Result<Self> {
        let adapter = match instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                apply_limit_buckets: false,
                power_preference: wgpu::PowerPreference::HighPerformance,
                compatible_surface: surface.as_ref(),
                force_fallback_adapter: false,
            })
            .await
        {
            Ok(a) => a,
            Err(first_err) if surface.is_none() => instance
                .request_adapter(&wgpu::RequestAdapterOptions {
                    apply_limit_buckets: false,
                    power_preference: wgpu::PowerPreference::LowPower,
                    compatible_surface: None,
                    force_fallback_adapter: true,
                })
                .await
                .with_context(|| format!("request_adapter (headless fallback after: {first_err})"))?,
            Err(err) => return Err(err).context("request_adapter"),
        };

        let (device, queue) = adapter
            .request_device(&wgpu::DeviceDescriptor {
                label: Some("siglus-bg-device"),
                required_features: wgpu::Features::empty(),
                #[cfg(all(target_arch = "wasm32", target_os = "unknown"))]
                required_limits: wgpu::Limits::downlevel_webgl2_defaults(),
                #[cfg(target_os = "ios")]
                required_limits: adapter.limits(),
                #[cfg(not(any(all(target_arch = "wasm32", target_os = "unknown"), target_os = "ios")))]
                required_limits: wgpu::Limits::default(),
                ..Default::default()
            })
            .await
            .context("request_device")?;

        let scale_factor = if scale_factor.is_finite() && scale_factor > 0.0 {
            scale_factor
        } else {
            1.0
        };
        let width = width.max(1);
        let height = height.max(1);
        let logical_width = ((width as f32) / scale_factor).max(1.0);
        let logical_height = ((height as f32) / scale_factor).max(1.0);
        let wait_display_vsync = true;

        let (format, alpha_mode, present_mode) = if let Some(ref surf) = surface {
            let surface_caps = surf.get_capabilities(&adapter);
            let format = surface_caps
                .formats
                .iter()
                .copied()
                .find(|f| !f.is_srgb())
                .unwrap_or(surface_caps.formats[0]);
            if format.is_srgb() {
                log::error!(
                    "adapter exposes no non-sRGB surface format; D3D9 byte-space blending cannot be reproduced exactly (using {format:?})"
                );
            }
            let alpha_mode = surface_caps
                .alpha_modes
                .iter()
                .copied()
                .find(|m| *m == wgpu::CompositeAlphaMode::Opaque)
                .unwrap_or(surface_caps.alpha_modes[0]);
            let present_mode =
                present_mode_for_wait_display_vsync(wait_display_vsync, &surface_caps.present_modes);
            (format, alpha_mode, present_mode)
        } else {
            (
                wgpu::TextureFormat::Rgba8Unorm,
                wgpu::CompositeAlphaMode::Opaque,
                wgpu::PresentMode::Fifo,
            )
        };

        let config = wgpu::SurfaceConfiguration {
            color_space: wgpu::SurfaceColorSpace::Auto,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format,
            width,
            height,
            present_mode,
            alpha_mode,
            view_formats: vec![],
            desired_maximum_frame_latency: 2,
        };
        if let Some(ref surf) = surface {
            surf.configure(&device, &config);
        }"""

    src = replace_once(src, old_ctor, new_ctor, "new_from_instance_and_optional_surface")

    src = replace_once(
        src,
        "        let surface_viewport = SurfaceViewport::full(config.width, config.height);\n        let emote_compositor = emote::EmoteCompositor::new(&device);\n        Ok(Self {\n            instance,\n            adapter,\n            surface,",
        """        let headless_target = if surface.is_none() {
            Some(create_render_target_texture(
                &device,
                config.width,
                config.height,
                config.format,
                "siglus-headless-present",
            ))
        } else {
            None
        };
        let surface_viewport = SurfaceViewport::full(config.width, config.height);
        let emote_compositor = emote::EmoteCompositor::new(&device);
        Ok(Self {
            instance,
            adapter,
            surface,
            headless_target,
            headless_rgba: Vec::new(),
            headless_dirty: false,""",
        "Ok(Self { ... })",
    )

    src = replace_once(
        src,
        "        self.wait_display_vsync = wait_display_vsync;\n\n        let caps = self.surface.get_capabilities(&self.adapter);",
        """        self.wait_display_vsync = wait_display_vsync;

        let Some(surface) = self.surface.as_ref() else {
            return;
        };
        let caps = surface.get_capabilities(&self.adapter);""",
        "set_wait_display_vsync head",
    )

    src = replace_once(
        src,
        "        self.config.present_mode = present_mode;\n        self.surface.configure(&self.device, &self.config);",
        """        self.config.present_mode = present_mode;
        if let Some(surface) = self.surface.as_ref() {
            surface.configure(&self.device, &self.config);
        }""",
        "set_wait_display_vsync configure",
    )

    src = replace_once(
        src,
        "        // Keep explicit reconfiguration for surface-loss recovery at the same size.\n        self.surface.configure(&self.device, &self.config);",
        """        // Keep explicit reconfiguration for surface-loss recovery at the same size.
        if let Some(surface) = self.surface.as_ref() {
            surface.configure(&self.device, &self.config);
        } else if surface_changed || self.headless_target.is_none() {
            self.headless_target = Some(create_render_target_texture(
                &self.device,
                width,
                height,
                self.config.format,
                "siglus-headless-present",
            ));
        }""",
        "resize_targets",
    )

    old_render_frame = """    pub fn render_frame(&mut self, images: &ImageManager, frame_plan: &RenderFrame) -> Result<()> {
        let frame = match self.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(frame)
            | wgpu::CurrentSurfaceTexture::Suboptimal(frame) => frame,
            wgpu::CurrentSurfaceTexture::Lost | wgpu::CurrentSurfaceTexture::Outdated => {
                // Android hands the app a new ANativeWindow whenever the activity
                // stops, and a reconfigured surface can report Lost/Outdated for a
                // frame. Recover in place: failing here would surface as an error
                // from `SiglusHost::step`, which the Android frame loop treats as
                // "exit" and would freeze the picture.
                self.surface.configure(&self.device, &self.config);
                return Ok(());
            }
            wgpu::CurrentSurfaceTexture::Validation => {
                anyhow::bail!("surface validation failed");
            }
            wgpu::CurrentSurfaceTexture::Timeout | wgpu::CurrentSurfaceTexture::Occluded => {
                return Ok(());
            }
        };
        let view = frame
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());
        self.debug_frame_serial = self.debug_frame_serial.wrapping_add(1);
        {
            let mut live_emote_ids = HashSet::new();
            let mut collect = |sprites: &[RenderSprite]| {
                for entry in sprites {
                    if let Some(packet) = entry.sprite.emote_render.as_deref() {
                        live_emote_ids.insert(packet.render_id);
                    }
                }
            };
            if let Some(wipe) = frame_plan.wipe.as_ref() {
                collect(&wipe.under);
                collect(&wipe.current);
                collect(&wipe.next);
                collect(&wipe.over);
            } else {
                collect(&frame_plan.sprites);
            }
            self.emote_compositor.retain_render_ids(&live_emote_ids);
        }

        // The original engine draws an ordinary frame directly into the final
        // opaque back buffer.  A game/offscreen buffer is only used when a
        // feature actually needs to sample the already rendered scene (WIPE,
        // OVERLAY, capture, ...).  Routing every frame through an
        // alpha-bearing texture changes SRCALPHA/INVSRCALPHA accumulation and
        // makes translucent objects and glyphs darken against the intermediate
        // black surface before presentation.
        let needs_scene_texture = frame_plan.wipe.is_some()
            || frame_plan
                .sprites
                .iter()
                .any(|entry| matches!(entry.sprite.blend, SpriteBlend::Overlay));

        if needs_scene_texture {
            let final_target = self.render_frame_to_internal(images, frame_plan)?;
            let blit_range = self.prepare_blit_vertices()?;
            let mut encoder = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                    label: Some("siglus-present-encoder"),
                });
            self.render_copy_pass(
                &mut encoder,
                ColorTarget::External(&view),
                final_target,
                blit_range,
            )?;
            self.submit(encoder);
        } else {
            self.render_ordinary_frame_to_surface(images, &frame_plan.sprites, &view)?;
        }

        self.queue.present(frame);
        Ok(())
    }"""

    new_render_frame = """    pub fn take_headless_frame(&mut self) -> (&[u8], u32, u32, bool) {
        let dirty = self.headless_dirty;
        self.headless_dirty = false;
        (&self.headless_rgba, self.config.width, self.config.height, dirty)
    }

    pub fn render_frame(&mut self, images: &ImageManager, frame_plan: &RenderFrame) -> Result<()> {
        let frame_opt = if let Some(surface) = self.surface.as_ref() {
            match surface.get_current_texture() {
                wgpu::CurrentSurfaceTexture::Success(frame)
                | wgpu::CurrentSurfaceTexture::Suboptimal(frame) => Some(frame),
                wgpu::CurrentSurfaceTexture::Lost | wgpu::CurrentSurfaceTexture::Outdated => {
                    surface.configure(&self.device, &self.config);
                    return Ok(());
                }
                wgpu::CurrentSurfaceTexture::Validation => {
                    anyhow::bail!("surface validation failed");
                }
                wgpu::CurrentSurfaceTexture::Timeout | wgpu::CurrentSurfaceTexture::Occluded => {
                    return Ok(());
                }
            }
        } else {
            None
        };

        self.debug_frame_serial = self.debug_frame_serial.wrapping_add(1);
        {
            let mut live_emote_ids = HashSet::new();
            let mut collect = |sprites: &[RenderSprite]| {
                for entry in sprites {
                    if let Some(packet) = entry.sprite.emote_render.as_deref() {
                        live_emote_ids.insert(packet.render_id);
                    }
                }
            };
            if let Some(wipe) = frame_plan.wipe.as_ref() {
                collect(&wipe.under);
                collect(&wipe.current);
                collect(&wipe.next);
                collect(&wipe.over);
            } else {
                collect(&frame_plan.sprites);
            }
            self.emote_compositor.retain_render_ids(&live_emote_ids);
        }

        let needs_scene_texture = frame_plan.wipe.is_some()
            || frame_plan
                .sprites
                .iter()
                .any(|entry| matches!(entry.sprite.blend, SpriteBlend::Overlay));

        if let Some(frame) = frame_opt {
            let view = frame
                .texture
                .create_view(&wgpu::TextureViewDescriptor::default());
            if needs_scene_texture {
                let final_target = self.render_frame_to_internal(images, frame_plan)?;
                let blit_range = self.prepare_blit_vertices()?;
                let mut encoder = self
                    .device
                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                        label: Some("siglus-present-encoder"),
                    });
                self.render_copy_pass(
                    &mut encoder,
                    ColorTarget::External(&view),
                    final_target,
                    blit_range,
                )?;
                self.submit(encoder);
            } else {
                self.render_ordinary_frame_to_surface(images, &frame_plan.sprites, &view)?;
            }
            self.queue.present(frame);
        } else {
            let target = self.headless_target.take().unwrap_or_else(|| {
                create_render_target_texture(
                    &self.device,
                    self.config.width.max(1),
                    self.config.height.max(1),
                    self.config.format,
                    "siglus-headless-present",
                )
            });
            let render_res = if needs_scene_texture {
                let final_target = self.render_frame_to_internal(images, frame_plan);
                match final_target {
                    Ok(ft) => {
                        let blit_range = self.prepare_blit_vertices();
                        match blit_range {
                            Ok(br) => {
                                let mut encoder = self
                                    .device
                                    .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                                        label: Some("siglus-headless-present-encoder"),
                                    });
                                let cp = self.render_copy_pass(
                                    &mut encoder,
                                    ColorTarget::External(&target.view),
                                    ft,
                                    br,
                                );
                                if cp.is_ok() {
                                    self.submit(encoder);
                                }
                                cp
                            }
                            Err(e) => Err(e),
                        }
                    }
                    Err(e) => Err(e),
                }
            } else {
                self.render_ordinary_frame_to_surface(images, &frame_plan.sprites, &target.view)
            };
            if render_res.is_ok() {
                match self.debug_read_texture_rgba(
                    &target._tex,
                    target.width,
                    target.height,
                    target.format,
                ) {
                    Ok(rgba) => {
                        self.headless_rgba = rgba;
                        self.headless_dirty = true;
                    }
                    Err(err) => {
                        self.headless_target = Some(target);
                        return Err(err);
                    }
                }
            }
            self.headless_target = Some(target);
            render_res?;
        }

        Ok(())
    }"""

    src = replace_once(src, old_render_frame, new_render_frame, "render_frame")

    render_mod.write_text(src, encoding="utf-8")
    print(f"Successfully patched siglus_scene_vm headless Metal support: {render_mod}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

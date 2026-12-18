#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>

#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef EGL_PLATFORM_ANGLE_ANGLE
#define EGL_PLATFORM_ANGLE_ANGLE 0x3202
#endif
#ifndef EGL_PLATFORM_ANGLE_TYPE_ANGLE
#define EGL_PLATFORM_ANGLE_TYPE_ANGLE 0x3203
#endif
#ifndef EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE
#define EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE 0x3489
#endif

typedef struct __attribute__((packed)) gal_d3d_vertex {
    float x;
    float y;
    float z;
    float rhw;
    uint32_t color;
    float u;
    float v;
} gal_d3d_vertex_t;

typedef struct gal_d3d_tex_slot {
    uint32_t tex_id;
    GLuint gl_tex;
    uint32_t width;
    uint32_t height;
    uint8_t *rgba;
} gal_d3d_tex_slot_t;

typedef struct gal_win32_d3d {
    uint32_t width;
    uint32_t height;
    int32_t vp_x;
    int32_t vp_y;
    uint32_t vp_w;
    uint32_t vp_h;
    bool using_angle;

    EGLDisplay dpy;
    EGLConfig cfg;
    EGLContext ctx;
    EGLSurface surf;

    GLuint prog;
    GLint attr_pos;
    GLint attr_col;
    GLint attr_uv;
    GLint unif_view;
    GLint unif_tex;
    GLint unif_use_tex;
    GLuint vbo;

    gal_d3d_tex_slot_t *textures;
    size_t tex_count;
    size_t tex_cap;

    uint8_t *fb_rgba;
    size_t fb_cap;
    bool dirty;
} gal_win32_d3d_t;

static GLuint compile_shader(GLenum type, const char *src) {
    GLuint s = glCreateShader(type);
    if (!s) return 0;
    glShaderSource(s, 1, &src, NULL);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        glDeleteShader(s);
        return 0;
    }
    return s;
}

static void destroy_egl_surface_only(gal_win32_d3d_t *d) {
    if (!d) return;
    if (d->dpy != EGL_NO_DISPLAY) {
        eglMakeCurrent(d->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (d->surf != EGL_NO_SURFACE) {
            eglDestroySurface(d->dpy, d->surf);
            d->surf = EGL_NO_SURFACE;
        }
    }
}

static void destroy_all_gl_and_egl(gal_win32_d3d_t *d) {
    if (!d) return;
    if (d->dpy != EGL_NO_DISPLAY && d->ctx != EGL_NO_CONTEXT && d->surf != EGL_NO_SURFACE) {
        if (eglMakeCurrent(d->dpy, d->surf, d->surf, d->ctx) == EGL_TRUE) {
            for (size_t i = 0; i < d->tex_count; ++i) {
                if (d->textures[i].gl_tex) {
                    glDeleteTextures(1, &d->textures[i].gl_tex);
                    d->textures[i].gl_tex = 0;
                }
            }
            if (d->vbo) {
                glDeleteBuffers(1, &d->vbo);
                d->vbo = 0;
            }
            if (d->prog) {
                glDeleteProgram(d->prog);
                d->prog = 0;
            }
        }
    }
    destroy_egl_surface_only(d);
    if (d->dpy != EGL_NO_DISPLAY) {
        if (d->ctx != EGL_NO_CONTEXT) {
            eglDestroyContext(d->dpy, d->ctx);
            d->ctx = EGL_NO_CONTEXT;
        }
        eglTerminate(d->dpy);
        d->dpy = EGL_NO_DISPLAY;
    }
    d->using_angle = false;
}

static bool init_angle_gles2(gal_win32_d3d_t *d, uint32_t w, uint32_t h) {
    if (!d) return false;
    destroy_all_gl_and_egl(d);

    PFNEGLGETPLATFORMDISPLAYEXTPROC get_platform_display =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    if (get_platform_display) {
        const EGLint disp_attrs[] = {
            EGL_PLATFORM_ANGLE_TYPE_ANGLE,
            EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
            EGL_NONE
        };
        d->dpy = get_platform_display(EGL_PLATFORM_ANGLE_ANGLE, (void *)(uintptr_t)EGL_DEFAULT_DISPLAY, disp_attrs);
    }
    if (d->dpy == EGL_NO_DISPLAY) {
        d->dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    }
    if (d->dpy == EGL_NO_DISPLAY) {
        return false;
    }
    if (eglInitialize(d->dpy, NULL, NULL) != EGL_TRUE) {
        d->dpy = EGL_NO_DISPLAY;
        return false;
    }
    eglBindAPI(EGL_OPENGL_ES_API);

    const EGLint cfg_attrs[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLint num_cfg = 0;
    if (eglChooseConfig(d->dpy, cfg_attrs, &d->cfg, 1, &num_cfg) != EGL_TRUE || num_cfg < 1) {
        destroy_all_gl_and_egl(d);
        return false;
    }

    const EGLint ctx_attrs[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    d->ctx = eglCreateContext(d->dpy, d->cfg, EGL_NO_CONTEXT, ctx_attrs);
    if (d->ctx == EGL_NO_CONTEXT) {
        destroy_all_gl_and_egl(d);
        return false;
    }

    const EGLint surf_attrs[] = {
        EGL_WIDTH, (EGLint)w,
        EGL_HEIGHT, (EGLint)h,
        EGL_NONE
    };
    d->surf = eglCreatePbufferSurface(d->dpy, d->cfg, surf_attrs);
    if (d->surf == EGL_NO_SURFACE ||
        eglMakeCurrent(d->dpy, d->surf, d->surf, d->ctx) != EGL_TRUE) {
        destroy_all_gl_and_egl(d);
        return false;
    }

    const char *vs_src =
        "attribute vec2 a_pos;\n"
        "attribute vec4 a_col;\n"
        "attribute vec2 a_uv;\n"
        "uniform vec2 u_view;\n"
        "varying vec4 v_col;\n"
        "varying vec2 v_uv;\n"
        "void main() {\n"
        "  vec2 ndc = vec2((a_pos.x / u_view.x) * 2.0 - 1.0, (a_pos.y / u_view.y) * 2.0 - 1.0);\n"
        "  gl_Position = vec4(ndc, 0.0, 1.0);\n"
        "  v_col = a_col;\n"
        "  v_uv = a_uv;\n"
        "}\n";
    const char *fs_src =
        "precision mediump float;\n"
        "varying vec4 v_col;\n"
        "varying vec2 v_uv;\n"
        "uniform sampler2D u_tex;\n"
        "uniform int u_use_tex;\n"
        "void main() {\n"
        "  vec4 texel = (u_use_tex != 0) ? texture2D(u_tex, v_uv) : vec4(1.0);\n"
        "  gl_FragColor = texel * v_col;\n"
        "}\n";

    GLuint vs = compile_shader(GL_VERTEX_SHADER, vs_src);
    GLuint fs = compile_shader(GL_FRAGMENT_SHADER, fs_src);
    if (!vs || !fs) {
        if (vs) glDeleteShader(vs);
        if (fs) glDeleteShader(fs);
        destroy_all_gl_and_egl(d);
        return false;
    }

    d->prog = glCreateProgram();
    glAttachShader(d->prog, vs);
    glAttachShader(d->prog, fs);
    glLinkProgram(d->prog);
    glDeleteShader(vs);
    glDeleteShader(fs);
    GLint linked = 0;
    glGetProgramiv(d->prog, GL_LINK_STATUS, &linked);
    if (!linked) {
        destroy_all_gl_and_egl(d);
        return false;
    }

    d->attr_pos = glGetAttribLocation(d->prog, "a_pos");
    d->attr_col = glGetAttribLocation(d->prog, "a_col");
    d->attr_uv = glGetAttribLocation(d->prog, "a_uv");
    d->unif_view = glGetUniformLocation(d->prog, "u_view");
    d->unif_tex = glGetUniformLocation(d->prog, "u_tex");
    d->unif_use_tex = glGetUniformLocation(d->prog, "u_use_tex");
    glGenBuffers(1, &d->vbo);

    glViewport(0, 0, (GLsizei)w, (GLsizei)h);
    glDisable(GL_CULL_FACE);
    glDisable(GL_DEPTH_TEST);
    glEnable(GL_BLEND);
    glBlendFuncSeparate(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
    glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
    eglMakeCurrent(d->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    d->using_angle = true;
    return true;
}

static bool ensure_fb_alloc(gal_win32_d3d_t *d, uint32_t w, uint32_t h) {
    size_t need = (size_t)w * (size_t)h * 4u;
    if (need == 0) return false;
    if (need > d->fb_cap) {
        uint8_t *nb = (uint8_t *)realloc(d->fb_rgba, need);
        if (!nb) return false;
        d->fb_rgba = nb;
        d->fb_cap = need;
    }
    d->width = w;
    d->height = h;
    d->vp_x = 0;
    d->vp_y = 0;
    d->vp_w = w;
    d->vp_h = h;
    for (size_t i = 0; i < need; i += 4) {
        d->fb_rgba[i] = 0;
        d->fb_rgba[i + 1] = 0;
        d->fb_rgba[i + 2] = 0;
        d->fb_rgba[i + 3] = 255;
    }
    return true;
}

static gal_d3d_tex_slot_t *find_tex_slot(gal_win32_d3d_t *d, uint32_t tex_id) {
    if (!d || tex_id == 0) return NULL;
    for (size_t i = 0; i < d->tex_count; ++i) {
        if (d->textures[i].tex_id == tex_id) {
            return &d->textures[i];
        }
    }
    return NULL;
}

gal_win32_d3d_t *gal_win32_d3d_create(uint32_t width, uint32_t height) {
    uint32_t w = width > 0 && width <= 2048 ? width : 640;
    uint32_t h = height > 0 && height <= 2048 ? height : 480;
    gal_win32_d3d_t *d = (gal_win32_d3d_t *)calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->dpy = EGL_NO_DISPLAY;
    d->ctx = EGL_NO_CONTEXT;
    d->surf = EGL_NO_SURFACE;
    if (!ensure_fb_alloc(d, w, h)) {
        free(d);
        return NULL;
    }
    init_angle_gles2(d, w, h);
    return d;
}

void gal_win32_d3d_resize(gal_win32_d3d_t *d, uint32_t width, uint32_t height) {
    if (!d) return;
    uint32_t w = width > 0 && width <= 2048 ? width : 640;
    uint32_t h = height > 0 && height <= 2048 ? height : 480;
    if (w == d->width && h == d->height) return;
    ensure_fb_alloc(d, w, h);
    if (d->using_angle && d->dpy != EGL_NO_DISPLAY && d->ctx != EGL_NO_CONTEXT) {
        destroy_egl_surface_only(d);
        const EGLint surf_attrs[] = { EGL_WIDTH, (EGLint)w, EGL_HEIGHT, (EGLint)h, EGL_NONE };
        d->surf = eglCreatePbufferSurface(d->dpy, d->cfg, surf_attrs);
        if (d->surf != EGL_NO_SURFACE &&
            eglMakeCurrent(d->dpy, d->surf, d->surf, d->ctx) == EGL_TRUE) {
            glViewport(0, 0, (GLsizei)w, (GLsizei)h);
            eglMakeCurrent(d->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        } else {
            init_angle_gles2(d, w, h);
        }
    }
}

void gal_win32_d3d_set_viewport(gal_win32_d3d_t *d, int32_t x, int32_t y, uint32_t w, uint32_t h) {
    if (!d) return;
    d->vp_x = x;
    d->vp_y = y;
    d->vp_w = w > 0 ? w : d->width;
    d->vp_h = h > 0 ? h : d->height;
}

void gal_win32_d3d_clear(gal_win32_d3d_t *d, uint32_t argb) {
    if (!d) return;
    uint8_t r = (uint8_t)((argb >> 16) & 0xFF);
    uint8_t g = (uint8_t)((argb >> 8) & 0xFF);
    uint8_t b = (uint8_t)(argb & 0xFF);
    uint8_t a = (uint8_t)((argb >> 24) & 0xFF);

    if (d->using_angle && eglMakeCurrent(d->dpy, d->surf, d->surf, d->ctx) == EGL_TRUE) {
        glViewport(0, 0, (GLsizei)d->width, (GLsizei)d->height);
        glClearColor((float)r / 255.0f, (float)g / 255.0f, (float)b / 255.0f, (float)a / 255.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        eglMakeCurrent(d->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }

    size_t n = (size_t)d->width * (size_t)d->height * 4u;
    for (size_t i = 0; i < n; i += 4) {
        d->fb_rgba[i] = r;
        d->fb_rgba[i + 1] = g;
        d->fb_rgba[i + 2] = b;
        d->fb_rgba[i + 3] = 255;
    }
    d->dirty = true;
}

void gal_win32_d3d_upload_texture(
    gal_win32_d3d_t *d,
    uint32_t tex_id,
    uint32_t width,
    uint32_t height,
    const uint8_t *rgba,
    size_t rgba_len
) {
    if (!d || tex_id == 0 || !rgba || width == 0 || height == 0) return;
    size_t expect = (size_t)width * (size_t)height * 4u;
    if (rgba_len < expect) return;

    gal_d3d_tex_slot_t *slot = find_tex_slot(d, tex_id);
    if (!slot) {
        if (d->tex_count == d->tex_cap) {
            size_t ncap = d->tex_cap ? d->tex_cap * 2 : 16;
            gal_d3d_tex_slot_t *arr = (gal_d3d_tex_slot_t *)realloc(d->textures, ncap * sizeof(*arr));
            if (!arr) return;
            d->textures = arr;
            d->tex_cap = ncap;
        }
        slot = &d->textures[d->tex_count++];
        memset(slot, 0, sizeof(*slot));
        slot->tex_id = tex_id;
    }

    uint8_t *copy = (uint8_t *)realloc(slot->rgba, expect);
    if (copy) {
        memcpy(copy, rgba, expect);
        slot->rgba = copy;
    }
    slot->width = width;
    slot->height = height;

    if (d->using_angle && eglMakeCurrent(d->dpy, d->surf, d->surf, d->ctx) == EGL_TRUE) {
        if (!slot->gl_tex) {
            glGenTextures(1, &slot->gl_tex);
        }
        glBindTexture(GL_TEXTURE_2D, slot->gl_tex);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, (GLsizei)width, (GLsizei)height, 0,
                     GL_RGBA, GL_UNSIGNED_BYTE, rgba);
        glBindTexture(GL_TEXTURE_2D, 0);
        eglMakeCurrent(d->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }
}

void gal_win32_d3d_destroy_texture(gal_win32_d3d_t *d, uint32_t tex_id) {
    if (!d || tex_id == 0) return;
    for (size_t i = 0; i < d->tex_count; ++i) {
        if (d->textures[i].tex_id == tex_id) {
            if (d->using_angle && d->textures[i].gl_tex &&
                eglMakeCurrent(d->dpy, d->surf, d->surf, d->ctx) == EGL_TRUE) {
                glDeleteTextures(1, &d->textures[i].gl_tex);
                eglMakeCurrent(d->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
            }
            free(d->textures[i].rgba);
            d->textures[i] = d->textures[d->tex_count - 1];
            d->tex_count--;
            return;
        }
    }
}

static void software_raster_triangle(
    gal_win32_d3d_t *d,
    const gal_d3d_tex_slot_t *tex,
    const gal_d3d_vertex_t *v0,
    const gal_d3d_vertex_t *v1,
    const gal_d3d_vertex_t *v2
) {
    float min_xf = fminf(v0->x, fminf(v1->x, v2->x));
    float max_xf = fmaxf(v0->x, fmaxf(v1->x, v2->x));
    float min_yf = fminf(v0->y, fminf(v1->y, v2->y));
    float max_yf = fmaxf(v0->y, fmaxf(v1->y, v2->y));

    int32_t min_x = (int32_t)floorf(min_xf);
    int32_t max_x = (int32_t)ceilf(max_xf);
    int32_t min_y = (int32_t)floorf(min_yf);
    int32_t max_y = (int32_t)ceilf(max_yf);
    if (min_x < 0) min_x = 0;
    if (min_y < 0) min_y = 0;
    if (max_x > (int32_t)d->width) max_x = (int32_t)d->width;
    if (max_y > (int32_t)d->height) max_y = (int32_t)d->height;

    float area = (v1->x - v0->x) * (v2->y - v0->y) - (v2->x - v0->x) * (v1->y - v0->y);
    if (fabsf(area) < 1e-5f) return;

    for (int32_t py = min_y; py < max_y; ++py) {
        float y = (float)py + 0.5f;
        for (int32_t px = min_x; px < max_x; ++px) {
            float x = (float)px + 0.5f;
            float w0 = ((v2->x - v1->x) * (y - v1->y) - (x - v1->x) * (v2->y - v1->y)) / area;
            float w1 = ((v0->x - v2->x) * (y - v2->y) - (x - v2->x) * (v0->y - v2->y)) / area;
            float w2 = 1.0f - w0 - w1;
            if (w0 < -1e-4f || w1 < -1e-4f || w2 < -1e-4f) continue;

            float cr = w0 * ((v0->color >> 16) & 0xFF) + w1 * ((v1->color >> 16) & 0xFF) + w2 * ((v2->color >> 16) & 0xFF);
            float cg = w0 * ((v0->color >> 8) & 0xFF) + w1 * ((v1->color >> 8) & 0xFF) + w2 * ((v2->color >> 8) & 0xFF);
            float cb = w0 * (v0->color & 0xFF) + w1 * (v1->color & 0xFF) + w2 * (v2->color & 0xFF);
            float ca = w0 * ((v0->color >> 24) & 0xFF) + w1 * ((v1->color >> 24) & 0xFF) + w2 * ((v2->color >> 24) & 0xFF);

            float tr = 255.0f, tg = 255.0f, tb = 255.0f, ta = 255.0f;
            if (tex && tex->rgba && tex->width > 0 && tex->height > 0) {
                float u = w0 * v0->u + w1 * v1->u + w2 * v2->u;
                float v = w0 * v0->v + w1 * v1->v + w2 * v2->v;
                if (u < 0.0f) u = 0.0f;
                if (u > 1.0f) u = 1.0f;
                if (v < 0.0f) v = 0.0f;
                if (v > 1.0f) v = 1.0f;
                uint32_t tx = (uint32_t)(u * (float)(tex->width - 1) + 0.5f);
                uint32_t ty = (uint32_t)(v * (float)(tex->height - 1) + 0.5f);
                size_t toff = ((size_t)ty * tex->width + tx) * 4u;
                tr = (float)tex->rgba[toff];
                tg = (float)tex->rgba[toff + 1];
                tb = (float)tex->rgba[toff + 2];
                ta = (float)tex->rgba[toff + 3];
            }

            uint32_t sa = (uint32_t)((ca * ta) / 255.0f);
            if (sa > 255) sa = 255;
            uint32_t sr = (uint32_t)((cr * tr) / 255.0f);
            uint32_t sg = (uint32_t)((cg * tg) / 255.0f);
            uint32_t sb = (uint32_t)((cb * tb) / 255.0f);
            size_t doff = ((size_t)py * d->width + (size_t)px) * 4u;
            uint32_t inv = 255u - sa;
            d->fb_rgba[doff] = (uint8_t)((d->fb_rgba[doff] * inv + sr * sa) / 255u);
            d->fb_rgba[doff + 1] = (uint8_t)((d->fb_rgba[doff + 1] * inv + sg * sa) / 255u);
            d->fb_rgba[doff + 2] = (uint8_t)((d->fb_rgba[doff + 2] * inv + sb * sa) / 255u);
            d->fb_rgba[doff + 3] = 255;
        }
    }
}

void gal_win32_d3d_draw_vertices(
    gal_win32_d3d_t *d,
    uint32_t tex_id,
    const gal_d3d_vertex_t *verts,
    size_t vert_count
) {
    if (!d || !verts || vert_count < 3) return;
    gal_d3d_tex_slot_t *tex = find_tex_slot(d, tex_id);

    if (d->using_angle && eglMakeCurrent(d->dpy, d->surf, d->surf, d->ctx) == EGL_TRUE) {
        size_t n = (vert_count / 3) * 3;
        float *vbuf = (float *)malloc(n * 8u * sizeof(float));
        if (vbuf) {
            for (size_t i = 0; i < n; ++i) {
                float *p = vbuf + i * 8u;
                uint32_t c = verts[i].color;
                p[0] = verts[i].x;
                p[1] = verts[i].y;
                p[2] = (float)((c >> 16) & 0xFF) / 255.0f;
                p[3] = (float)((c >> 8) & 0xFF) / 255.0f;
                p[4] = (float)(c & 0xFF) / 255.0f;
                p[5] = (float)((c >> 24) & 0xFF) / 255.0f;
                p[6] = verts[i].u;
                p[7] = verts[i].v;
            }
            glViewport(0, 0, (GLsizei)d->width, (GLsizei)d->height);
            glUseProgram(d->prog);
            glUniform2f(d->unif_view, (float)d->width, (float)d->height);
            if (tex && tex->gl_tex) {
                glActiveTexture(GL_TEXTURE0);
                glBindTexture(GL_TEXTURE_2D, tex->gl_tex);
                glUniform1i(d->unif_tex, 0);
                glUniform1i(d->unif_use_tex, 1);
            } else {
                glBindTexture(GL_TEXTURE_2D, 0);
                glUniform1i(d->unif_use_tex, 0);
            }
            glBindBuffer(GL_ARRAY_BUFFER, d->vbo);
            glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(n * 8u * sizeof(float)), vbuf, GL_STREAM_DRAW);
            const GLsizei stride = 8 * (GLsizei)sizeof(float);
            glEnableVertexAttribArray((GLuint)d->attr_pos);
            glVertexAttribPointer((GLuint)d->attr_pos, 2, GL_FLOAT, GL_FALSE, stride, (const void *)0);
            glEnableVertexAttribArray((GLuint)d->attr_col);
            glVertexAttribPointer((GLuint)d->attr_col, 4, GL_FLOAT, GL_FALSE, stride, (const void *)(2 * sizeof(float)));
            glEnableVertexAttribArray((GLuint)d->attr_uv);
            glVertexAttribPointer((GLuint)d->attr_uv, 2, GL_FLOAT, GL_FALSE, stride, (const void *)(6 * sizeof(float)));
            glDrawArrays(GL_TRIANGLES, 0, (GLsizei)n);
            glBindBuffer(GL_ARRAY_BUFFER, 0);
            glBindTexture(GL_TEXTURE_2D, 0);
            free(vbuf);
        }
        eglMakeCurrent(d->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        d->dirty = true;
        return;
    }

    for (size_t i = 0; i + 2 < vert_count; i += 3) {
        software_raster_triangle(d, tex, &verts[i], &verts[i + 1], &verts[i + 2]);
    }
    d->dirty = true;
}

bool gal_win32_d3d_present(gal_win32_d3d_t *d) {
    if (!d || !d->fb_rgba) return false;
    if (d->using_angle && eglMakeCurrent(d->dpy, d->surf, d->surf, d->ctx) == EGL_TRUE) {
        glFinish();
        glPixelStorei(GL_PACK_ALIGNMENT, 4);
        glReadPixels(0, 0, (GLsizei)d->width, (GLsizei)d->height, GL_RGBA, GL_UNSIGNED_BYTE, d->fb_rgba);
        eglMakeCurrent(d->dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }
    d->dirty = false;
    return true;
}

void gal_win32_d3d_dimensions(const gal_win32_d3d_t *d, uint32_t *out_w, uint32_t *out_h) {
    if (out_w) *out_w = d ? d->width : 0;
    if (out_h) *out_h = d ? d->height : 0;
}

const uint8_t *gal_win32_d3d_pixels(const gal_win32_d3d_t *d, size_t *out_len) {
    if (!d || !d->fb_rgba) {
        if (out_len) *out_len = 0;
        return NULL;
    }
    if (out_len) *out_len = (size_t)d->width * (size_t)d->height * 4u;
    return d->fb_rgba;
}

bool gal_win32_d3d_is_angle_active(const gal_win32_d3d_t *d) {
    return d && d->using_angle;
}

void gal_win32_d3d_destroy(gal_win32_d3d_t *d) {
    if (!d) return;
    destroy_all_gl_and_egl(d);
    for (size_t i = 0; i < d->tex_count; ++i) {
        free(d->textures[i].rgba);
    }
    free(d->textures);
    free(d->fb_rgba);
    free(d);
}

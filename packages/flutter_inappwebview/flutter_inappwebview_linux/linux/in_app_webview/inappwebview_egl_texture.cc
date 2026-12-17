#include "inappwebview_egl_texture.h"

#include <cstdio>
#include <unistd.h>

#include <epoxy/egl.h>
#include <epoxy/gl.h>

#include "../utils/gl_context.h"
#include "../utils/log.h"
#include "in_app_webview.h"

// Use the shared HasCurrentGLContext from gl_context.h
static gboolean has_current_gl_context() {
  return flutter_inappwebview_plugin::HasCurrentGLContext() ? TRUE : FALSE;
}

/**
 * Zero-copy EGL Image texture implementation.
 *
 * Frame delivery strategies (in priority order):
 *
 * 1. Direct EGL image binding (fastest):
 *    WPE WebKit exports frames as EGL images (backed by DMA-BUF). We try to
 *    bind the EGL image directly to a GL texture using
 *    glEGLImageTargetTexture2DOES. NOTE: per the EGL spec an EGLImageKHR is
 *    only valid on the EGLDisplay that created it. WPE's headless display is
 *    NOT Flutter's display, so on many drivers (e.g. NVIDIA) this returns
 *    GL_INVALID_VALUE. When that happens we switch to strategy 2.
 *
 * 2. DMA-BUF re-import into Flutter's own EGL display:
 *    The frame's DMA-BUF fds (fourCC, offsets, pitches, modifier) are
 *    imported via eglCreateImageKHR(EGL_LINUX_DMA_BUF_EXT) on the CURRENT
 *    (Flutter) display at populate() time and then bound with
 *    glEGLImageTargetTexture2DOES as usual. Still zero CPU copies.
 *
 * 3. CPU pixel copy fallback:
 *    If DMA-BUF import is not possible either, the webview imports the
 *    buffer to CPU pixels (see InAppWebView::NoteEglForeignBindFailure) and
 *    the pixel data is uploaded with glTex(Sub)Image2D. Slower, but always
 *    available.
 */

// --- EGL extension attribute constants (guarded in case headers lack them) ---
#ifndef EGL_LINUX_DMA_BUF_EXT
#define EGL_LINUX_DMA_BUF_EXT 0x3270
#endif
#ifndef EGL_LINUX_DRM_FOURCC_EXT
#define EGL_LINUX_DRM_FOURCC_EXT 0x3271
#endif
#ifndef EGL_DMA_BUF_PLANE0_FD_EXT
#define EGL_DMA_BUF_PLANE0_FD_EXT 0x3272
#endif
#ifndef EGL_DMA_BUF_PLANE0_OFFSET_EXT
#define EGL_DMA_BUF_PLANE0_OFFSET_EXT 0x3273
#endif
#ifndef EGL_DMA_BUF_PLANE0_PITCH_EXT
#define EGL_DMA_BUF_PLANE0_PITCH_EXT 0x3274
#endif
#ifndef EGL_DMA_BUF_PLANE1_FD_EXT
#define EGL_DMA_BUF_PLANE1_FD_EXT 0x3275
#endif
#ifndef EGL_DMA_BUF_PLANE1_OFFSET_EXT
#define EGL_DMA_BUF_PLANE1_OFFSET_EXT 0x3276
#endif
#ifndef EGL_DMA_BUF_PLANE1_PITCH_EXT
#define EGL_DMA_BUF_PLANE1_PITCH_EXT 0x3277
#endif
#ifndef EGL_DMA_BUF_PLANE2_FD_EXT
#define EGL_DMA_BUF_PLANE2_FD_EXT 0x3278
#endif
#ifndef EGL_DMA_BUF_PLANE2_OFFSET_EXT
#define EGL_DMA_BUF_PLANE2_OFFSET_EXT 0x3279
#endif
#ifndef EGL_DMA_BUF_PLANE2_PITCH_EXT
#define EGL_DMA_BUF_PLANE2_PITCH_EXT 0x327A
#endif
#ifndef EGL_DMA_BUF_PLANE3_FD_EXT
#define EGL_DMA_BUF_PLANE3_FD_EXT 0x327B
#endif
#ifndef EGL_DMA_BUF_PLANE3_OFFSET_EXT
#define EGL_DMA_BUF_PLANE3_OFFSET_EXT 0x327C
#endif
#ifndef EGL_DMA_BUF_PLANE3_PITCH_EXT
#define EGL_DMA_BUF_PLANE3_PITCH_EXT 0x327D
#endif
#ifndef EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT
#define EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT 0x3443
#endif
#ifndef EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT
#define EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT 0x3444
#endif
#ifndef EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT
#define EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT 0x3445
#endif
#ifndef EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT
#define EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT 0x3446
#endif
#ifndef EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT
#define EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT 0x3447
#endif
#ifndef EGL_DMA_BUF_PLANE2_MODIFIER_HI_EXT
#define EGL_DMA_BUF_PLANE2_MODIFIER_HI_EXT 0x3448
#endif
#ifndef EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT
#define EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT 0x3449
#endif
#ifndef EGL_DMA_BUF_PLANE3_MODIFIER_HI_EXT
#define EGL_DMA_BUF_PLANE3_MODIFIER_HI_EXT 0x344A
#endif

// DRM_FORMAT_MOD_INVALID
static const guint64 kDrmFormatModInvalid = 0xFFFFFFFFFFFFFFFFULL;

// Private structure for the EGL texture
struct _InAppWebViewEGLTexture {
  FlTextureGL parent_instance;

  // Reference to the webview (not owned)
  flutter_inappwebview_plugin::WebViewType* webview;

  // The GL texture bound to the current EGL image
  GLuint texture_id;
  gboolean texture_initialized;
  uint32_t texture_width;   // Current texture dimensions
  uint32_t texture_height;

  // Strategy 1: current EGL image from WPE (weak reference - owned by WPE)
  void* current_egl_image;  // EGLImageKHR
  uint32_t width;
  uint32_t height;
  gboolean has_new_frame;
  gboolean foreign_bind_failed;  // strategy 1 unusable in Flutter's context

  // Strategy 2: DMA-BUF description of the current frame (owned fds)
  gboolean dma_buf_mode;                      // strategy 2 active
  int dma_fds[4];
  uint32_t dma_offsets[4];
  uint32_t dma_strides[4];
  int dma_n_planes;
  guint64 dma_modifier;
  guint32 dma_fourcc;
  guint32 dma_width;
  guint32 dma_height;
  gboolean dma_valid;                         // dma_* fields hold a frame
  guint32 dma_generation;                     // bumped by set_dmabuf_frame
  EGLImageKHR imported_image;                 // created on Flutter's display
  guint32 imported_generation;                // generation imported/bound
  guint32 imported_width;
  guint32 imported_height;
  gboolean dma_import_failed;                 // strategy 2 unusable

  // Fallback: pixel buffer for when EGL is not available (SHM mode)
  uint8_t* fallback_buffer;
  size_t fallback_buffer_size;

  // Default texture for when no content is available
  GLuint default_texture_id;
  gboolean default_texture_initialized;

  // Cached function pointer for EGL image binding
  PFNGLEGLIMAGETARGETTEXTURE2DOESPROC glEGLImageTargetTexture2DOES;
  gboolean extension_checked;
  gboolean extension_available;

  // Mutex to protect frame data access
  GMutex mutex;
};

namespace {

void close_owned_fds(InAppWebViewEGLTexture* self) {
  for (int i = 0; i < 4; ++i) {
    if (self->dma_fds[i] >= 0) {
      close(self->dma_fds[i]);
      self->dma_fds[i] = -1;
    }
  }
  self->dma_n_planes = 0;
  self->dma_valid = FALSE;
}

}  // namespace

G_DEFINE_TYPE(InAppWebViewEGLTexture, inappwebview_egl_texture, fl_texture_gl_get_type())

// Check and cache the EGL image extension availability
static gboolean check_egl_image_extension(InAppWebViewEGLTexture* self) {
  if (self->extension_checked) {
    return self->extension_available;
  }

  self->extension_checked = TRUE;

  // Check for the extension
  const char* extensions = (const char*)glGetString(GL_EXTENSIONS);

  if (extensions != nullptr &&
      (strstr(extensions, "GL_OES_EGL_image") != nullptr ||
       strstr(extensions, "GL_OES_EGL_image_external") != nullptr)) {
    self->glEGLImageTargetTexture2DOES =
        (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    self->extension_available = (self->glEGLImageTargetTexture2DOES != nullptr);
  } else {
    // Try to get the function pointer anyway - epoxy might handle it
    self->glEGLImageTargetTexture2DOES =
        (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    self->extension_available = (self->glEGLImageTargetTexture2DOES != nullptr);
  }

  if (self->extension_available) {
    flutter_inappwebview_plugin::debugLog(
        "InAppWebViewEGLTexture: GL_OES_EGL_image extension available - zero-copy enabled");
  } else {
    flutter_inappwebview_plugin::debugLog(
        "InAppWebViewEGLTexture: GL_OES_EGL_image extension NOT available - falling back to "
        "pixel buffer");
  }

  return self->extension_available;
}

// Ensure the GL texture object exists and clear any pending GL errors.
static gboolean ensure_texture_created(InAppWebViewEGLTexture* self) {
  if (!self->texture_initialized) {
    glGenTextures(1, &self->texture_id);
    self->texture_initialized = TRUE;
  }
  // Clear any sticky GL error state so we can accurately detect bind failures.
  for (int i = 0; i < 8 && glGetError() != GL_NO_ERROR; ++i) {
  }
  return self->texture_id != 0;
}

// Strategy 1: bind the EGL image WPE created (only valid on the display that
// created it). Returns TRUE and fills out_* on success.
static gboolean try_bind_wpe_egl_image(InAppWebViewEGLTexture* self, uint32_t* out_width,
                                       uint32_t* out_height) {
  if (!ensure_texture_created(self)) {
    return FALSE;
  }

  glBindTexture(GL_TEXTURE_2D, self->texture_id);
  self->glEGLImageTargetTexture2DOES(GL_TEXTURE_2D,
                                     static_cast<GLeglImageOES>(self->current_egl_image));
  GLenum err = glGetError();
  if (err != GL_NO_ERROR) {
    static gboolean logged_once = FALSE;
    if (!logged_once) {
      logged_once = TRUE;
      char hex[16];
      snprintf(hex, sizeof(hex), "0x%04x", (unsigned int)err);
      flutter_inappwebview_plugin::errorLog(
          "InAppWebViewEGLTexture: cannot bind WPE EGL image in Flutter's GL context "
          "(glGetError=" + std::string(hex) + ", the image belongs to a different EGLDisplay). "
          "Falling back to DMA-BUF re-import.");
    }
    self->foreign_bind_failed = TRUE;
    return FALSE;
  }

  // Set texture parameters
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glBindTexture(GL_TEXTURE_2D, 0);

  self->foreign_bind_failed = FALSE;
  *out_width = self->width;
  *out_height = self->height;
  self->texture_width = self->width;
  self->texture_height = self->height;
  self->has_new_frame = FALSE;
  static gboolean logged_ok = FALSE;
  if (!logged_ok) {
    logged_ok = TRUE;
    flutter_inappwebview_plugin::debugLog(
        "InAppWebViewEGLTexture: WPE EGL image bound directly (same EGLDisplay)");
  }
  return TRUE;
}

// Strategy 2: import the frame's DMA-BUF into the current (Flutter) EGL
// display and bind it. Returns TRUE and fills out_* on success.
static gboolean try_bind_imported_dmabuf(InAppWebViewEGLTexture* self, uint32_t* out_width,
                                         uint32_t* out_height) {
  if (self->glEGLImageTargetTexture2DOES == nullptr) {
    return FALSE;
  }

  EGLDisplay display = eglGetCurrentDisplay();
  if (display == EGL_NO_DISPLAY) {
    return FALSE;
  }

  // Check whether the display supports DMA-BUF import (and modifiers).
  const char* egl_exts = eglQueryString(display, EGL_EXTENSIONS);
  if (egl_exts == nullptr || strstr(egl_exts, "EGL_EXT_image_dma_buf_import") == nullptr) {
    static gboolean logged_missing = FALSE;
    if (!logged_missing) {
      logged_missing = TRUE;
      flutter_inappwebview_plugin::debugLog(
          "InAppWebViewEGLTexture: Flutter EGL display lacks EGL_EXT_image_dma_buf_import");
    }
    self->dma_import_failed = TRUE;
    return FALSE;
  }
  gboolean supports_modifiers =
      (strstr(egl_exts, "EGL_EXT_image_dma_buf_import_modifiers") != nullptr);

  auto build_attrs = [&](EGLint* attrs, bool use_modifiers) -> int {
    int j = 0;
    attrs[j++] = EGL_LINUX_DMA_BUF_EXT;
    attrs[j++] = EGL_LINUX_DRM_FOURCC_EXT;
    attrs[j++] = (EGLint)self->dma_fourcc;
    attrs[j++] = EGL_WIDTH;
    attrs[j++] = (EGLint)self->dma_width;
    attrs[j++] = EGL_HEIGHT;
    attrs[j++] = (EGLint)self->dma_height;
    for (int p = 0; p < self->dma_n_planes && p < 4; ++p) {
      const EGLint fd_key[4] = {EGL_DMA_BUF_PLANE0_FD_EXT, EGL_DMA_BUF_PLANE1_FD_EXT,
                                EGL_DMA_BUF_PLANE2_FD_EXT, EGL_DMA_BUF_PLANE3_FD_EXT};
      const EGLint offset_key[4] = {EGL_DMA_BUF_PLANE0_OFFSET_EXT, EGL_DMA_BUF_PLANE1_OFFSET_EXT,
                                    EGL_DMA_BUF_PLANE2_OFFSET_EXT, EGL_DMA_BUF_PLANE3_OFFSET_EXT};
      const EGLint pitch_key[4] = {EGL_DMA_BUF_PLANE0_PITCH_EXT, EGL_DMA_BUF_PLANE1_PITCH_EXT,
                                   EGL_DMA_BUF_PLANE2_PITCH_EXT, EGL_DMA_BUF_PLANE3_PITCH_EXT};
      attrs[j++] = fd_key[p];
      attrs[j++] = self->dma_fds[p];
      attrs[j++] = offset_key[p];
      attrs[j++] = (EGLint)self->dma_offsets[p];
      attrs[j++] = pitch_key[p];
      attrs[j++] = (EGLint)self->dma_strides[p];
      if (use_modifiers && self->dma_modifier != kDrmFormatModInvalid) {
        const EGLint lo_key[4] = {EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT,
                                  EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT,
                                  EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT,
                                  EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT};
        const EGLint hi_key[4] = {EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT,
                                  EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT,
                                  EGL_DMA_BUF_PLANE2_MODIFIER_HI_EXT,
                                  EGL_DMA_BUF_PLANE3_MODIFIER_HI_EXT};
        attrs[j++] = lo_key[p];
        attrs[j++] = (EGLint)(self->dma_modifier & 0xFFFFFFFFULL);
        attrs[j++] = hi_key[p];
        attrs[j++] = (EGLint)(self->dma_modifier >> 32);
      }
    }
    attrs[j] = EGL_NONE;
    return j;
  };

  // Ensure texture object exists and errors are clear.
  if (!ensure_texture_created(self)) {
    return FALSE;
  }

  gboolean imported_this_call = FALSE;
  // (Re)import whenever a NEW frame arrived (generation changed). Each new
  // frame supplies a fresh set of duplicated fds via set_dmabuf_frame.
  if (self->dma_valid && self->dma_n_planes > 0 &&
      self->dma_generation != self->imported_generation) {
    {
      static gboolean logged_params = FALSE;
      if (!logged_params) {
        logged_params = TRUE;
        std::string msg = "InAppWebViewEGLTexture: DMA-BUF import params: fourcc=" +
                          std::to_string(self->dma_fourcc) + " modifier=" +
                          std::to_string((unsigned long long)self->dma_modifier) + " planes=" +
                          std::to_string(self->dma_n_planes);
        for (int p = 0; p < self->dma_n_planes; ++p) {
          msg += " [fd=" + std::to_string(self->dma_fds[p]) + " off=" +
                 std::to_string(self->dma_offsets[p]) + " pitch=" +
                 std::to_string(self->dma_strides[p]) + "]";
        }
        flutter_inappwebview_plugin::debugLog(msg);
      }
    }
    // Destroy the previous import BEFORE creating the new one (we only hold a
    // single image at a time; the new bind immediately replaces the content).
    if (self->imported_image != EGL_NO_IMAGE_KHR) {
      eglDestroyImageKHR(display, self->imported_image);
      self->imported_image = EGL_NO_IMAGE_KHR;
    }
    // (Re)create the EGL image for this frame.
    EGLint attrs[64];
    {
      static gboolean logged_formats = FALSE;
      if (!logged_formats && display != EGL_NO_DISPLAY) {
        logged_formats = TRUE;
        EGLint n_formats = 0;
        if (eglQueryDmaBufFormatsEXT) {
          eglQueryDmaBufFormatsEXT(display, 0, nullptr, &n_formats);
          if (n_formats > 0) {
            EGLint* formats = static_cast<EGLint*>(g_malloc(n_formats * sizeof(EGLint)));
            eglQueryDmaBufFormatsEXT(display, n_formats, formats, &n_formats);
            std::string msg = "InAppWebViewEGLTexture: display supports " +
                              std::to_string(n_formats) + " dmabuf fourccs: ";
            for (int f = 0; f < n_formats && f < 40; ++f) {
              char c[5] = {(char)(formats[f] & 0xFF), (char)((formats[f] >> 8) & 0xFF),
                           (char)((formats[f] >> 16) & 0xFF),
                           (char)((formats[f] >> 24) & 0xFF), 0};
              char h[16];
              snprintf(h, sizeof(h), "0x%x", formats[f]);
              msg += std::string("'") + c + "'(" + h + ") ";
            }
            g_free(formats);
            flutter_inappwebview_plugin::debugLog(msg);
          }
        } else {
          flutter_inappwebview_plugin::debugLog(
              "InAppWebViewEGLTexture: eglQueryDmaBufFormatsEXT unavailable");
        }
        flutter_inappwebview_plugin::debugLog(
            "InAppWebViewEGLTexture: supports_modifiers=" +
            std::string(supports_modifiers ? "true" : "false") +
            ", use_modifiers=" + std::string(supports_modifiers && self->dma_modifier != kDrmFormatModInvalid ? "true" : "false"));
        {
          char mhex[32];
          snprintf(mhex, sizeof(mhex), "0x%016llx",
                   (unsigned long long)self->dma_modifier);
          flutter_inappwebview_plugin::debugLog(
              std::string("InAppWebViewEGLTexture: buffer modifier = ") + mhex);
        }
        if (eglQueryDmaBufModifiersEXT) {
          EGLint n_mods = 0;
          eglQueryDmaBufModifiersEXT(display, 0x34325258 /* XR24 */, 0, nullptr, nullptr, &n_mods);
          if (n_mods > 0) {
            guint64* mods = static_cast<guint64*>(g_malloc(n_mods * sizeof(guint64)));
            EGLBoolean* ext_only = static_cast<EGLBoolean*>(g_malloc(n_mods * sizeof(EGLBoolean)));
            eglQueryDmaBufModifiersEXT(display, 0x34325258, n_mods, mods, ext_only, &n_mods);
            std::string msg = "InAppWebViewEGLTexture: XR24 modifiers: ";
            for (int m = 0; m < n_mods; ++m) {
              char mh[32];
              snprintf(mh, sizeof(mh), "0x%016llx%s", (unsigned long long)mods[m],
                       ext_only[m] ? "*" : "");
              msg += mh + std::string(" ");
            }
            g_free(mods);
            g_free(ext_only);
            flutter_inappwebview_plugin::debugLog(msg);
          } else {
            flutter_inappwebview_plugin::debugLog(
                "InAppWebViewEGLTexture: no XR24 modifiers queried");
          }
        }
      }
    }
    EGLImageKHR image = EGL_NO_IMAGE_KHR;
    // Attempt 1: with explicit modifiers (when supported and the buffer has one).
    gboolean used_modifiers =
        (supports_modifiers && self->dma_modifier != kDrmFormatModInvalid);
    build_attrs(attrs, used_modifiers);
    image = eglCreateImageKHR(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, attrs);
    if (image == EGL_NO_IMAGE_KHR && used_modifiers) {
      EGLint err1 = eglGetError();
      static gboolean logged_retry = FALSE;
      if (!logged_retry) {
        logged_retry = TRUE;
        char hex[16];
        snprintf(hex, sizeof(hex), "0x%04x", (unsigned int)err1);
        flutter_inappwebview_plugin::debugLog(
            "InAppWebViewEGLTexture: import with modifiers failed (EGL error " +
            std::string(hex) + "), retrying without modifier attributes");
      }
      // Attempt 2: without modifier attributes (treats buffer as linear).
      build_attrs(attrs, false);
      image = eglCreateImageKHR(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, attrs);
    }
    if (image != EGL_NO_IMAGE_KHR) {
      self->imported_image = image;
      self->imported_width = self->dma_width;
      self->imported_height = self->dma_height;
      imported_this_call = TRUE;
      self->imported_generation = self->dma_generation;
      // EGL does not take ownership of the fds; close our duplicates now.
      close_owned_fds(self);
      self->has_new_frame = TRUE;
    } else {
      EGLint err = eglGetError();
      static gboolean logged_import_fail = FALSE;
      if (!logged_import_fail) {
        logged_import_fail = TRUE;
        char hex[16];
        snprintf(hex, sizeof(hex), "0x%04x", (unsigned int)err);
        flutter_inappwebview_plugin::errorLog(
            "InAppWebViewEGLTexture: eglCreateImageKHR(EGL_LINUX_DMA_BUF_EXT) failed (EGL error " +
            std::string(hex) + "), falling back to CPU pixel copy");
      }
      self->dma_import_failed = TRUE;
      close_owned_fds(self);
      return FALSE;
    }
  }

  if (self->imported_image == EGL_NO_IMAGE_KHR) {
    return FALSE;
  }

  // Bind the imported image (only after the first successful import).
  if (imported_this_call) {
    glBindTexture(GL_TEXTURE_2D, self->texture_id);
    self->glEGLImageTargetTexture2DOES(
        GL_TEXTURE_2D, static_cast<GLeglImageOES>(self->imported_image));
    GLenum err = glGetError();
    if (err != GL_NO_ERROR) {
      static gboolean logged_bind_fail = FALSE;
      if (!logged_bind_fail) {
        logged_bind_fail = TRUE;
        char hex[16];
        snprintf(hex, sizeof(hex), "0x%04x", (unsigned int)err);
        flutter_inappwebview_plugin::errorLog(
            "InAppWebViewEGLTexture: binding imported DMA-BUF EGL image failed (glGetError=" +
            std::string(hex) + "), falling back to CPU pixel copy");
      }
      eglDestroyImageKHR(display, self->imported_image);
      self->imported_image = EGL_NO_IMAGE_KHR;
      self->dma_import_failed = TRUE;
      glBindTexture(GL_TEXTURE_2D, 0);
      return FALSE;
    }

    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glBindTexture(GL_TEXTURE_2D, 0);

    self->texture_width = self->imported_width;
    self->texture_height = self->imported_height;
    self->has_new_frame = FALSE;
    static gboolean logged_ok = FALSE;
    if (!logged_ok) {
      logged_ok = TRUE;
      flutter_inappwebview_plugin::debugLog(
          "InAppWebViewEGLTexture: DMA-BUF imported into Flutter's EGL display and bound (" +
          std::to_string(self->imported_width) + "x" + std::to_string(self->imported_height) + ")");
    }
  }

  *out_width = self->imported_width;
  *out_height = self->imported_height;
  return TRUE;
}

// Populate callback - called by Flutter to get the OpenGL texture
static gboolean inappwebview_egl_texture_populate(FlTextureGL* texture, uint32_t* target,
                                                  uint32_t* name, uint32_t* out_width,
                                                  uint32_t* out_height, GError** error) {
  InAppWebViewEGLTexture* self = INAPPWEBVIEW_EGL_TEXTURE(texture);

  g_mutex_lock(&self->mutex);

  // CRITICAL: Verify we have a current GL context before any GL operations.
  if (!has_current_gl_context()) {
    // Return cached texture if available
    if (self->texture_initialized && self->texture_id != 0) {
      *target = GL_TEXTURE_2D;
      *name = self->texture_id;
      *out_width = self->texture_width > 0 ? self->texture_width : 1;
      *out_height = self->texture_height > 0 ? self->texture_height : 1;
      g_mutex_unlock(&self->mutex);
      return TRUE;
    }

    // Return default texture if available
    if (self->default_texture_initialized && self->default_texture_id != 0) {
      *target = GL_TEXTURE_2D;
      *name = self->default_texture_id;
      *out_width = 1;
      *out_height = 1;
      g_mutex_unlock(&self->mutex);
      return TRUE;
    }

    g_mutex_unlock(&self->mutex);
    g_set_error(error, g_quark_from_static_string("InAppWebViewEGLTexture"), 1,
                "No EGL/GL context current - will retry");
    return FALSE;
  }

  uint32_t frame_width = 0;
  uint32_t frame_height = 0;
  gboolean handled = FALSE;

  if (check_egl_image_extension(self) && self->glEGLImageTargetTexture2DOES != nullptr) {
    // === Strategy 1: bind WPE's EGL image directly ===
    if (!self->dma_buf_mode && self->current_egl_image != nullptr && self->width > 0 &&
        self->height > 0) {
      if (try_bind_wpe_egl_image(self, &frame_width, &frame_height)) {
        handled = TRUE;
      } else if (self->foreign_bind_failed) {
        // Switch permanently to strategy 2 for all future frames.
        self->dma_buf_mode = TRUE;
      }
    }

    // === Strategy 2: import the DMA-BUF into Flutter's own display ===
    if (!handled && self->dma_buf_mode && !self->dma_import_failed) {
      if (try_bind_imported_dmabuf(self, &frame_width, &frame_height)) {
        handled = TRUE;
      } else if (self->dma_import_failed && self->webview != nullptr) {
        // Tell the webview to also produce CPU pixel copies.
        self->webview->NoteEglForeignBindFailure();
      }
    }
  }

  // === Strategy 3: CPU pixel copy fallback (SHM mode or DMA-BUF import disabled) ===
  if (!handled && self->webview != nullptr) {
    uint32_t buf_width = 0;
    uint32_t buf_height = 0;
    size_t required_size = self->webview->GetPixelBufferSize(&buf_width, &buf_height);

    if (required_size > 0 && buf_width > 0 && buf_height > 0) {
      static gboolean logged_first_fallback = FALSE;
      if (!logged_first_fallback) {
        logged_first_fallback = TRUE;
        flutter_inappwebview_plugin::debugLog(
            "InAppWebViewEGLTexture: using pixel buffer fallback (SHM/CPU mode), size=" +
            std::to_string(buf_width) + "x" + std::to_string(buf_height));
      }

      // Reallocate fallback buffer if needed
      if (self->fallback_buffer_size < required_size) {
        self->fallback_buffer = static_cast<uint8_t*>(g_realloc(self->fallback_buffer, required_size));
        self->fallback_buffer_size = required_size;
      }

      if (self->fallback_buffer != nullptr) {
        // Copy pixel data from webview
        if (self->webview->CopyPixelBufferTo(self->fallback_buffer, self->fallback_buffer_size,
                                             &buf_width, &buf_height)) {
          {
            // Diagnostic: sample a few pixels to verify actual content (not black).
            static gboolean logged_pixels = FALSE;
            if (!logged_pixels && buf_width > 2 && buf_height > 2) {
              logged_pixels = TRUE;
              int cx = (int)buf_width / 2, cy = (int)buf_height / 2;
              size_t stride = (size_t)buf_width * 4;
              const uint8_t* pix = self->fallback_buffer;
              std::string samples = "InAppWebViewEGLTexture: pixel samples (RGBA):";
              const int pts[3][2] = {{cx, cy}, {(int)buf_width / 4, (int)buf_height / 4},
                                     {(int)(3 * buf_width / 4), (int)(3 * buf_height / 4)}};
              for (auto& p : pts) {
                const uint8_t* s = pix + (size_t)p[1] * stride + (size_t)p[0] * 4;
                char hex[32];
                snprintf(hex, sizeof(hex), " r%u g%u b%u a%u", s[0], s[1], s[2], s[3]);
                samples += hex;
              }
              flutter_inappwebview_plugin::debugLog(samples);
            }
          }
          // Create texture if needed
          if (ensure_texture_created(self)) {
            // Upload pixel data to texture
            glBindTexture(GL_TEXTURE_2D, self->texture_id);

            // Use glTexSubImage2D if size hasn't changed, otherwise glTexImage2D
            if (self->texture_width == buf_width && self->texture_height == buf_height) {
              glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, buf_width, buf_height,
                              GL_RGBA, GL_UNSIGNED_BYTE, self->fallback_buffer);
            } else {
              glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, buf_width, buf_height, 0,
                           GL_RGBA, GL_UNSIGNED_BYTE, self->fallback_buffer);
              self->texture_width = buf_width;
              self->texture_height = buf_height;
            }

            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

            glBindTexture(GL_TEXTURE_2D, 0);

            handled = TRUE;
            frame_width = buf_width;
            frame_height = buf_height;
          }
        }
      }
    }
  }

  if (handled) {
    *target = GL_TEXTURE_2D;
    *name = self->texture_id;
    *out_width = frame_width;
    *out_height = frame_height;
    g_mutex_unlock(&self->mutex);
    return TRUE;
  }

  // No frame available yet, use default 1x1 transparent texture
  if (!self->default_texture_initialized) {
    glGenTextures(1, &self->default_texture_id);
    glBindTexture(GL_TEXTURE_2D, self->default_texture_id);
    uint8_t pixel[4] = {0, 0, 0, 0};  // Transparent
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    self->default_texture_initialized = TRUE;
  }

  *target = GL_TEXTURE_2D;
  *name = self->default_texture_id;
  *out_width = 1;
  *out_height = 1;

  g_mutex_unlock(&self->mutex);
  return TRUE;
}

static void inappwebview_egl_texture_dispose(GObject* object) {
  InAppWebViewEGLTexture* self = INAPPWEBVIEW_EGL_TEXTURE(object);

  g_mutex_lock(&self->mutex);

  // Free fallback buffer
  if (self->fallback_buffer != nullptr) {
    g_free(self->fallback_buffer);
    self->fallback_buffer = nullptr;
    self->fallback_buffer_size = 0;
  }

  // Release the imported EGL image (it belongs to Flutter's display) and the
  // still-open DMA-BUF fds.
  if (self->imported_image != EGL_NO_IMAGE_KHR) {
    EGLDisplay display = eglGetCurrentDisplay();
    if (display != EGL_NO_DISPLAY) {
      eglDestroyImageKHR(display, self->imported_image);
    }
    self->imported_image = EGL_NO_IMAGE_KHR;
  }
  close_owned_fds(self);

  // Note: We don't call glDeleteTextures here because:
  // 1. The GL context may not be current
  // 2. Flutter's texture registrar will handle texture cleanup
  self->texture_id = 0;
  self->texture_initialized = FALSE;
  self->texture_width = 0;
  self->texture_height = 0;
  self->default_texture_id = 0;
  self->default_texture_initialized = FALSE;
  self->current_egl_image = nullptr;

  g_mutex_unlock(&self->mutex);
  g_mutex_clear(&self->mutex);

  G_OBJECT_CLASS(inappwebview_egl_texture_parent_class)->dispose(object);
}

static void inappwebview_egl_texture_class_init(InAppWebViewEGLTextureClass* klass) {
  FL_TEXTURE_GL_CLASS(klass)->populate = inappwebview_egl_texture_populate;
  G_OBJECT_CLASS(klass)->dispose = inappwebview_egl_texture_dispose;
}

static void inappwebview_egl_texture_init(InAppWebViewEGLTexture* self) {
  self->webview = nullptr;
  self->texture_id = 0;
  self->texture_initialized = FALSE;
  self->texture_width = 0;
  self->texture_height = 0;
  self->current_egl_image = nullptr;
  self->width = 0;
  self->height = 0;
  self->has_new_frame = FALSE;
  self->foreign_bind_failed = FALSE;
  for (int i = 0; i < 4; ++i) {
    self->dma_fds[i] = -1;
    self->dma_offsets[i] = 0;
    self->dma_strides[i] = 0;
  }
  self->dma_buf_mode = FALSE;
  self->dma_n_planes = 0;
  self->dma_modifier = kDrmFormatModInvalid;
  self->dma_fourcc = 0;
  self->dma_width = 0;
  self->dma_height = 0;
  self->dma_valid = FALSE;
  self->dma_generation = 0;
  self->imported_image = EGL_NO_IMAGE_KHR;
  self->imported_generation = 0;
  self->imported_width = 0;
  self->imported_height = 0;
  self->dma_import_failed = FALSE;
  self->fallback_buffer = nullptr;
  self->fallback_buffer_size = 0;
  self->default_texture_id = 0;
  self->default_texture_initialized = FALSE;
  self->glEGLImageTargetTexture2DOES = nullptr;
  self->extension_checked = FALSE;
  self->extension_available = FALSE;
  g_mutex_init(&self->mutex);
}

InAppWebViewEGLTexture* inappwebview_egl_texture_new(
    flutter_inappwebview_plugin::WebViewType* webview) {
  InAppWebViewEGLTexture* self =
      INAPPWEBVIEW_EGL_TEXTURE(g_object_new(INAPPWEBVIEW_TYPE_EGL_TEXTURE, nullptr));
  self->webview = webview;
  flutter_inappwebview_plugin::debugLog("InAppWebViewEGLTexture: created (zero-copy mode)");
  return self;
}

void inappwebview_egl_texture_set_egl_image(InAppWebViewEGLTexture* self, void* egl_image,
                                            uint32_t width, uint32_t height) {
  if (self == nullptr) {
    return;
  }

  g_mutex_lock(&self->mutex);

  self->current_egl_image = egl_image;
  self->width = width;
  self->height = height;
  self->has_new_frame = TRUE;

  g_mutex_unlock(&self->mutex);
}

void inappwebview_egl_texture_set_dmabuf_frame(InAppWebViewEGLTexture* self,
                                               const flutter_inappwebview_plugin::DmabufFrame* frame) {
  if (self == nullptr || frame == nullptr) {
    return;
  }
  if (frame->n_planes < 1 || frame->n_planes > 4) {
    for (int i = 0; i < frame->n_planes; ++i) {
      if (frame->fds[i] >= 0) {
        close(frame->fds[i]);
      }
    }
    return;
  }

  g_mutex_lock(&self->mutex);

  // Discard a previous frame that was never consumed (avoid leaking fds).
  if (self->dma_valid) {
    close_owned_fds(self);
  }

  for (int i = 0; i < frame->n_planes; ++i) {
    self->dma_fds[i] = frame->fds[i];
    self->dma_offsets[i] = frame->offsets[i];
    self->dma_strides[i] = frame->strides[i];
  }
  self->dma_n_planes = frame->n_planes;
  self->dma_modifier = frame->modifier;
  self->dma_fourcc = frame->fourcc;
  self->dma_width = frame->width;
  self->dma_height = frame->height;
  self->dma_valid = TRUE;
  self->dma_generation++;

  g_mutex_unlock(&self->mutex);
}

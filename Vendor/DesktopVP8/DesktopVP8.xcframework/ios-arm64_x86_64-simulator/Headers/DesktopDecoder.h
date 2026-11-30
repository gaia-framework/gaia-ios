#include <string.h>
#include "vpx/vp8dx.h"
#include "vpx/vpx_decoder.h"

static inline int gaia_open_vp8(vpx_codec_ctx_t *decoder) {
  vpx_codec_dec_cfg_t config = {1, 1280, 800};
  return vpx_codec_dec_init(decoder, vpx_codec_vp8_dx(), &config, 0);
}
static inline void gaia_copy_nv12(const vpx_image_t *src, uint8_t *yPlane, size_t yStride, uint8_t *uvPlane, size_t uvStride) {
  for (size_t y = 0; y < src->d_h; y++) {
    memcpy(yPlane + y * yStride, src->planes[0] + y * src->stride[0], src->d_w);
  }
  for (size_t y = 0; y < src->d_h / 2; y++) {
    const uint8_t *u = src->planes[1] + y * src->stride[1];
    const uint8_t *v = src->planes[2] + y * src->stride[2];
    uint8_t *dst = uvPlane + y * uvStride;
    for (size_t x = 0; x < src->d_w / 2; x++) {
      dst[2*x] = u[x];
      dst[2*x+1] = v[x];
    }
  }
}

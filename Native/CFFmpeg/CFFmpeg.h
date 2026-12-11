// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/hwcontext.h>
#include <libavutil/pixdesc.h>
#include <libavutil/hwcontext_videotoolbox.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

static const int64_t TaktNoTimestamp = AV_NOPTS_VALUE;
static const int TaktEndOfFile = AVERROR_EOF;
static const int TaktNeedsInput = AVERROR(EAGAIN);

// Interleaved PCM has one output plane. swr_convert takes an array of plane pointers.
static inline int taktConvertPCM(SwrContext *context, uint8_t *output, int capacity, const AVFrame *frame) {
    return swr_convert(context, &output, capacity,
                       frame ? (const uint8_t *const *)frame->extended_data : NULL,
                       frame ? frame->nb_samples : 0);
}

// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#pragma once

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/csp.h>
#include <libavutil/hwcontext.h>
#include <libavutil/hwcontext_videotoolbox.h>
#include <libavutil/mastering_display_metadata.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

// Typed constants expose FFmpeg's compound macros to Swift.
static const int64_t TaktNoTimestamp = AV_NOPTS_VALUE;
static const int TaktInvalidData = AVERROR_INVALIDDATA;
static const int TaktEndOfFile = AVERROR_EOF;
static const int TaktNeedsInput = AVERROR(EAGAIN);

// swr_convert takes an array of planes. Interleaved output uses just the first entry.
static inline int taktConvertInterleavedPCM(SwrContext *context, uint8_t *output,
                                            int sampleCapacity, const AVFrame *frame) {
    return swr_convert(context, &output, sampleCapacity,
                       frame ? (const uint8_t *const *)frame->extended_data : NULL,
                       frame ? frame->nb_samples : 0);
}

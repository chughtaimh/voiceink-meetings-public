/* Swift can't call opus_*_ctl (variadic); these wrap the integer ctls. */
#ifndef VIM_OPUS_H
#define VIM_OPUS_H
#include "opus.h"
int vim_opus_encoder_set(OpusEncoder *enc, int request, opus_int32 value);
int vim_opus_encoder_get(OpusEncoder *enc, int request, opus_int32 *value);
int vim_opus_decoder_set(OpusDecoder *dec, int request, opus_int32 value);
int vim_opus_decoder_get(OpusDecoder *dec, int request, opus_int32 *value);
#endif

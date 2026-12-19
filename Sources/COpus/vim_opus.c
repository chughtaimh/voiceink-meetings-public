#include "vim_opus.h"
int vim_opus_encoder_set(OpusEncoder *enc, int request, opus_int32 value) { return opus_encoder_ctl(enc, request, value); }
int vim_opus_encoder_get(OpusEncoder *enc, int request, opus_int32 *value) { return opus_encoder_ctl(enc, request, value); }
int vim_opus_decoder_set(OpusDecoder *dec, int request, opus_int32 value) { return opus_decoder_ctl(dec, request, value); }
int vim_opus_decoder_get(OpusDecoder *dec, int request, opus_int32 *value) { return opus_decoder_ctl(dec, request, value); }

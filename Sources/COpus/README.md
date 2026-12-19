libopus 1.6.1 (https://opus-codec.org), BSD licence (COPYING), vendored so the
app builds offline. Source: opus-1.6.1.tar.gz from downloads.xiph.org,
SHA-256 6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1.

Only the files `./configure --enable-osce` compiles on Apple Silicon are kept
(float build, NEON + dotprod, OSCE: NoLACE and blind bandwidth extension;
DRED off). config.h is that configure's output. vim_opus.[ch] are ours: Swift
can't call the variadic opus_*_ctl functions.

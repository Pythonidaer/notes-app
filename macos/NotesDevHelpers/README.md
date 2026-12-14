# Notes Dev helpers

`lame` is a statically linked LAME 3.100 encoder used only by Notes Dev for Convert to MP3.
Apple no longer ships an MP3 encoder. Production Notes does not include this helper.
LAME is LGPL; this binary is built with `--disable-shared --enable-static --disable-decoder`.

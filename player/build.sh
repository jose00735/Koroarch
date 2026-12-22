#!/bin/sh
# Builds the static player on Linux. Needs gcc, make, nasm and git.
# FFmpeg (LGPL) is fetched and built with only the decoders the player uses; tinyalsa (BSD) is in ta/.
set -e
cd "$(dirname "$0")"
F=ffmpeg B=ffmpeg-build
[ -d $F ] || git clone --depth 1 -b n7.1 https://github.com/FFmpeg/FFmpeg $F
if [ ! -f $B/libavcodec/libavcodec.a ]; then
  mkdir -p $B
  (cd $B && ../$F/configure --disable-everything --disable-programs --disable-doc --disable-network --disable-autodetect \
    --disable-avdevice --disable-avfilter --disable-swscale --enable-static --disable-shared \
    --enable-decoder=h264,aac,flac,pcm_s16le,pcm_s24le,pcm_f32le,mp3 --enable-demuxer=mov,matroska \
    --enable-parser=h264,aac,flac --enable-protocol=file --enable-swresample --disable-debug && make -j"$(nproc)")
fi
gcc -O2 -Wall -Wextra -Wno-unused-parameter -static -Ita/include -I$B -I$F -o koroarch-player player.c \
  ta/src/pcm.c ta/src/pcm_hw.c ta/src/mixer.c ta/src/mixer_hw.c ta/src/limits.c ta/src/none.c \
  -L$B/libavformat -L$B/libavcodec -L$B/libswresample -L$B/libavutil -lavformat -lavcodec -lswresample -lavutil -lm -lpthread
strip koroarch-player
ls -l koroarch-player
echo "To use it: cp koroarch-player ../kit/payload/arch/intro/"

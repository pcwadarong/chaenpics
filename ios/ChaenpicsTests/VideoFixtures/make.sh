#!/bin/sh
# 사진 화면 재생 시험(PhotoVideoPlayTests)이 읽는 동영상. ffmpeg의 시험 무늬(testsrc)와 사인파로 만든다. 실제 영상은 쓰지 않는다.
# 옛 카메라처럼 소리가 PCM인 MP4, 640x480 H.264 MP4, 세로로 돌린(표시 행렬 90도) MOV 셋이다.
set -e
cd "$(dirname "$0")"
ffmpeg -v error -y -f lavfi -i testsrc=size=640x480:rate=30:duration=2 -f lavfi -i sine=frequency=440:duration=2:sample_rate=16000 \
  -c:v libx264 -pix_fmt yuv420p -b:v 200k -c:a pcm_s16le pcm-audio.mp4
ffmpeg -v error -y -f lavfi -i testsrc=size=640x480:rate=30:duration=2 -c:v libx264 -pix_fmt yuv420p -b:v 200k h264-640x480.mp4
ffmpeg -v error -y -f lavfi -i testsrc=size=640x480:rate=30:duration=2 -f lavfi -i sine=frequency=440:duration=2 \
  -c:v libx264 -pix_fmt yuv420p -b:v 200k -c:a aac plain.mov
ffmpeg -v error -y -display_rotation 90 -i plain.mov -c copy rotated.mov
rm plain.mov

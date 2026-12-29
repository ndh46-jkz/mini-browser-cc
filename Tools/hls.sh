#!/bin/bash
# Offline packaging only. Serve the resulting folder from an authorized HTTPS test origin.
set -euo pipefail
mkdir -p dist/hls
ffmpeg -nostdin -v error -i Fixtures/sample.mp4 -c:v libx264 -pix_fmt yuv420p -g 45 -sc_threshold 0 -c:a copy -f hls -hls_time 3 -hls_playlist_type vod dist/hls/sample.m3u8
sed 's/sample.mp4/sample.m3u8/g' Fixtures/video.html > dist/hls/video.html
printf '%s\n' '<a href="video.html">HLS player</a> <a href="sample.m3u8">HLS direct</a>' > dist/hls/index.html
ffprobe -v error -show_entries format=duration dist/hls/sample.m3u8

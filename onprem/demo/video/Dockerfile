# Browser and encoder for recording the demo video.
FROM mcr.microsoft.com/playwright:v1.57.0-noble
RUN apt-get update -qq && apt-get install -y -qq ffmpeg libnss3-tools >/dev/null && cd /opt && npm i --silent playwright@1.57.0 @xterm/xterm@5.5.0
ENV NODE_PATH=/opt/node_modules

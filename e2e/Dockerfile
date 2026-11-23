FROM alpine:3.22
RUN apk add --no-cache xvfb x11vnc xterm xdotool xev font-dejavu python3 openssl
COPY ard_server.py /ard_server.py
COPY start.sh /start.sh
CMD ["/start.sh"]

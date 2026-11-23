FROM alpine:3.22
RUN apk add --no-cache xvfb openbox x11vnc xterm xdotool xev font-dejavu python3 python3-tkinter openssl
COPY ard_server.py /ard_server.py
COPY input_check.py /usr/local/bin/afar-input-check
COPY start.sh /start.sh
CMD ["/start.sh"]

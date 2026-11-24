FROM alpine:3.22
RUN apk add --no-cache xvfb openbox x11vnc xterm xdotool xev font-dejavu python3 python3-tkinter
COPY input_check.py /usr/local/bin/afar-input-check
COPY start.sh /start.sh
CMD ["/start.sh"]

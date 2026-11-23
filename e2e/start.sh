#!/bin/sh
set -eu

export DISPLAY=:0
Xvfb :0 -screen 0 1024x768x24 &
until [ -e /tmp/.X11-unix/X0 ]; do sleep 0.1; done

openbox --sm-disable &
xterm -geometry 92x30+0+0 -fa 'DejaVu Sans Mono' -fs 14 -bg black -fg white &
window=$(xdotool search --sync --onlyvisible --class XTerm | head -1)
xdotool windowfocus "$window"
python3 /ard_server.py 5903 "$ARD_USERNAME" "$ARD_PASSWORD" --x11-port 5900 --bind 0.0.0.0 &
exec x11vnc -display :0 -forever -shared -rfbport 5900 -passwd "$VNC_PASSWORD" -quiet

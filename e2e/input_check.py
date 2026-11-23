#!/usr/bin/env python3
"""A local X11 acceptance target. Background changes are observable over VNC."""
import tkinter as tk

root = tk.Tk()
root.title("Afar input check")
root.attributes("-fullscreen", True)
root.geometry(f"{root.winfo_screenwidth()}x{root.winfo_screenheight()}+0+0")
root.configure(bg="#773399")
label = tk.Label(root, text="Click the field, type Afar 42!, then press Return.")
label.place(relx=0.5, rely=0.4, anchor="center")
entry = tk.Entry(root, show="*", width=32)
entry.place(relx=0.5, rely=0.5, anchor="center")
root.bind("<Escape>", lambda _: root.destroy())
root.after(180_000, root.destroy)


def unlock(_):
    if entry.get() != "Afar 42!":
        return
    entry.destroy()
    root.focus_force()
    root.configure(bg="#2277bb")
    label.configure(text="Drag on the desktop.")
    root.bind("<ButtonPress-1>", begin_drag)


def begin_drag(event):
    origin = (event.x_root, event.y_root)

    def end_drag(event):
        if abs(event.x_root - origin[0]) + abs(event.y_root - origin[1]) >= 20:
            root.configure(bg="#dd7711")
            label.configure(text="Right click.")
            root.bind("<ButtonRelease-3>", right_click)

    root.bind("<ButtonRelease-1>", end_drag)


def right_click(_):
    root.configure(bg="#cc3388")
    label.configure(text="Scroll vertically.")
    for button in (4, 5):
        root.bind(f"<ButtonPress-{button}>", scrolled)


def scrolled(_):
    root.configure(bg="#22bb55")
    label.configure(text="All inputs received. Escape returns to the terminal.")


entry.bind("<Return>", unlock)
root.mainloop()

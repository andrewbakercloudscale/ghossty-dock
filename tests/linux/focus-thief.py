#!/usr/bin/env python3
"""A small window that takes the keyboard, for tests/linux/notify-test.sh:
"another app" in front of Ghostty Dock on a headless X server with no
window manager. Runs until killed (or 60 s)."""
import gi

gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gtk  # noqa: E402


def activate(app):
    win = Gtk.ApplicationWindow(application=app, title="another app")
    win.set_default_size(200, 100)
    win.present()
    GLib.timeout_add_seconds(60, app.quit)


app = Gtk.Application(application_id="test.ghosttydock.FocusThief")
app.connect("activate", activate)
app.run(None)

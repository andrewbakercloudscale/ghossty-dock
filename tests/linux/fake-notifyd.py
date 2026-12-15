#!/usr/bin/env python3
"""A stand-in desktop for tests/linux/notify-test.sh, on the test's private
D-Bus session:

  org.freedesktop.Notifications   logs each Notify call as a JSON line to
                                  $1 and answers with an id; GLib's
                                  freedesktop backend talks to it
  org.gnome.Mutter.IdleMonitor    GetIdletime: the milliseconds in the file
                                  $2 (60000 when it is missing)
  test.Control.Invoke(u, s)       on /org/freedesktop/Notifications: emits
                                  ActionInvoked(id, action) as if the
                                  notification's button (or body: "default")
                                  was clicked

usage: fake-notifyd.py <log> <idle-file>
"""
import json
import sys

from gi.repository import Gio, GLib

LOG, IDLE = sys.argv[1], sys.argv[2]

XML = """
<node>
  <interface name="org.freedesktop.Notifications">
    <method name="GetCapabilities"><arg type="as" direction="out"/></method>
    <method name="Notify">
      <arg type="s" direction="in"/><arg type="u" direction="in"/>
      <arg type="s" direction="in"/><arg type="s" direction="in"/>
      <arg type="s" direction="in"/><arg type="as" direction="in"/>
      <arg type="a{sv}" direction="in"/><arg type="i" direction="in"/>
      <arg type="u" direction="out"/>
    </method>
    <method name="CloseNotification"><arg type="u" direction="in"/></method>
    <method name="GetServerInformation">
      <arg type="s" direction="out"/><arg type="s" direction="out"/>
      <arg type="s" direction="out"/><arg type="s" direction="out"/>
    </method>
    <signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
    <signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
  </interface>
  <interface name="test.Control">
    <method name="Invoke"><arg type="u" direction="in"/><arg type="s" direction="in"/></method>
  </interface>
</node>
"""

IDLE_XML = """
<node>
  <interface name="org.gnome.Mutter.IdleMonitor">
    <method name="GetIdletime"><arg type="t" direction="out"/></method>
  </interface>
</node>
"""

next_id = [1]


def log(entry):
    with open(LOG, "a") as f:
        f.write(json.dumps(entry) + "\n")


def on_notify_call(conn, sender, path, iface, method, params, inv):
    if method == "GetCapabilities":
        inv.return_value(GLib.Variant("(as)", (["actions", "body", "persistence"],)))
    elif method == "GetServerInformation":
        inv.return_value(GLib.Variant("(ssss)", ("fake", "test", "1", "1.2")))
    elif method == "Notify":
        app, replaces, icon, summary, body, actions, hints, timeout = params.unpack()
        nid = replaces or next_id[0]
        if not replaces:
            next_id[0] += 1
        log({"ev": "Notify", "id": nid, "app": app, "summary": summary, "body": body,
             "actions": actions, "urgency": hints.get("urgency")})
        inv.return_value(GLib.Variant("(u)", (nid,)))
    elif method == "CloseNotification":
        (nid,) = params.unpack()
        log({"ev": "Close", "id": nid})
        conn.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
                         "NotificationClosed", GLib.Variant("(uu)", (nid, 3)))
        inv.return_value(None)
    elif method == "Invoke":
        nid, action = params.unpack()
        log({"ev": "Invoke", "id": nid, "action": action})
        conn.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
                         "ActionInvoked", GLib.Variant("(us)", (nid, action)))
        inv.return_value(None)


def on_idle_call(conn, sender, path, iface, method, params, inv):
    try:
        with open(IDLE) as f:
            ms = int(f.read().strip() or "60000")
    except (OSError, ValueError):
        ms = 60000
    inv.return_value(GLib.Variant("(t)", (ms,)))


def on_bus(conn, name):
    info = Gio.DBusNodeInfo.new_for_xml(XML)
    for iface in info.interfaces:
        conn.register_object("/org/freedesktop/Notifications", iface, on_notify_call, None, None)
    idle = Gio.DBusNodeInfo.new_for_xml(IDLE_XML)
    conn.register_object("/org/gnome/Mutter/IdleMonitor/Core", idle.interfaces[0], on_idle_call, None, None)


def on_name(conn, name):
    log({"ev": "owned", "name": name})


Gio.bus_own_name(Gio.BusType.SESSION, "org.freedesktop.Notifications", Gio.BusNameOwnerFlags.NONE,
                 on_bus, on_name, None)
Gio.bus_own_name(Gio.BusType.SESSION, "org.gnome.Mutter.IdleMonitor", Gio.BusNameOwnerFlags.NONE,
                 None, on_name, None)
GLib.MainLoop().run()

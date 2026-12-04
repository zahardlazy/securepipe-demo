#!/usr/bin/env python3
"""Drive the pfSense guest through the QEMU monitor socket (run as root).

  vmctl.py shot FILE.png          screenshot of the VGA console
  vmctl.py key KEY [KEY ...]      sendkey names, e.g. ret tab down spc ctrl-c
  vmctl.py type 'text'            type a string
  vmctl.py hmp 'command'          raw monitor command
"""
import os, socket, sys, time

SOCK = os.path.join(os.environ.get("SP_PFSENSE_RUNTIME", "/var/lib/securepipe-pfsense"), "monitor.sock")
NAMES = {" ": "spc", ".": "dot", "/": "slash", "-": "minus", "=": "equal", ",": "comma",
         ";": "semicolon", "'": "apostrophe", "\\": "backslash", "[": "bracket_left",
         "]": "bracket_right", "`": "grave_accent", "\n": "ret"}
SHIFTED = {"_": "minus", "+": "equal", ":": "semicolon", '"': "apostrophe", "|": "backslash",
           ">": "dot", "<": "comma", "?": "slash", "&": "7", "*": "8", "(": "9", ")": "0",
           "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "~": "grave_accent",
           "{": "bracket_left", "}": "bracket_right"}


def hmp(command):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(15)
    s.connect(SOCK)

    def until_prompt():
        buf = b""
        while not buf.endswith(b"(qemu) "):
            chunk = s.recv(4096)
            if not chunk:
                break
            buf += chunk
        return buf

    until_prompt()
    s.sendall(command.encode() + b"\n")
    out = until_prompt()
    s.close()
    return out.decode(errors="replace")


def keyname(ch):
    if ch in NAMES:
        return NAMES[ch]
    if ch in SHIFTED:
        return "shift-" + SHIFTED[ch]
    if ch.isupper():
        return "shift-" + ch.lower()
    return ch


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "shot":
        target = os.path.abspath(args[0])
        hmp(f"screendump {target} -f png")
        os.chmod(target, 0o644)
    elif cmd in ("key", "type"):
        keys = args if cmd == "key" else [keyname(c) for c in args[0]]
        for k in keys:
            hmp(f"sendkey {k}")
            time.sleep(0.15)
    elif cmd == "hmp":
        print(hmp(args[0]))
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()

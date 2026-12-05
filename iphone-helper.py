#!/usr/bin/env python3
# Файлы на iPhone - помощник для обмена файлами с iPhone/iPad по кабелю.
# Только стандартная библиотека Python 3.9+, без сторонних пакетов.
# Протоколы: usbmuxd -> lockdownd -> house_arrest (VendDocuments) -> AFC.
# Пишет только в папки приложений с общим доступом к файлам (раздел «На iPhone» в «Файлах»).
#
# Разработано produmano.kg. Реклама: Агентство Добрых Дел, https://dobroe.agency/
#
# Вывод: одна строка JSON на результат; для push/pull ещё строки прогресса.
#   devices | watch | info UDID | apps UDID | icons UDID OUTDIR BUNDLE...
#   ls UDID BUNDLE PATH | mkdir UDID BUNDLE PATH | rm UDID BUNDLE PATH...
#   rename UDID BUNDLE SRC DST | push UDID BUNDLE REMOTE_DIR LOCAL...
#   pull UDID BUNDLE LOCAL_DIR REMOTE... | space UDID BUNDLE

import json
import os
import plistlib
import posixpath
import shutil
import socket
import ssl
import stat
import struct
import sys
import tempfile
import time

VERSION = "1.2"
LABEL = "iphone-files"
USBMUXD_SOCKET = "/var/run/usbmuxd"
LOCKDOWN_PORT = 62078
ROOT = "/Documents"
CHUNK = 1 << 20  # 1 МБ


class HelperError(Exception):
    def __init__(self, code, message=""):
        Exception.__init__(self, message or code)
        self.code = code
        self.message = message or code


def out(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise HelperError("disconnected", "connection closed")
        buf.extend(chunk)
    return bytes(buf)


# ---------------------------------------------------------------- usbmuxd

IO_TIMEOUT = 30  # секунд на одну операцию; для watch таймаута нет


class Usbmux:
    def __init__(self, timeout=IO_TIMEOUT):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(timeout)
        try:
            self.sock.connect(USBMUXD_SOCKET)
        except OSError as e:
            raise HelperError("usbmuxd", str(e))
        self.tag = 1

    def send(self, msg):
        base = {
            "ClientVersionString": LABEL + "-" + VERSION,
            "ProgName": LABEL,
            "kLibUSBMuxVersion": 3,
        }
        base.update(msg)
        payload = plistlib.dumps(base)
        self.sock.sendall(struct.pack("<IIII", 16 + len(payload), 1, 8, self.tag) + payload)
        self.tag += 1

    def recv(self):
        hdr = recv_exact(self.sock, 16)
        length = struct.unpack("<IIII", hdr)[0]
        return plistlib.loads(recv_exact(self.sock, length - 16))

    def request(self, msg):
        self.send(msg)
        return self.recv()

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def list_devices():
    mux = Usbmux()
    try:
        r = mux.request({"MessageType": "ListDevices"})
    finally:
        mux.close()
    best = {}
    for d in r.get("DeviceList", []):
        p = d.get("Properties", {})
        udid = p.get("SerialNumber")
        if not udid:
            continue
        conn = p.get("ConnectionType", "USB")
        item = {"udid": udid, "id": p.get("DeviceID", d.get("DeviceID")), "connection": conn}
        old = best.get(udid)
        if old is None or (old["connection"] != "USB" and conn == "USB"):
            best[udid] = item
    return list(best.values())


def find_device(udid):
    for d in list_devices():
        if d["udid"] == udid:
            return d
    raise HelperError("no_device", "device not connected")


def read_pair_record(udid):
    mux = Usbmux()
    try:
        r = mux.request({"MessageType": "ReadPairRecord", "PairRecordID": udid})
    finally:
        mux.close()
    data = r.get("PairRecordData")
    if not data:
        raise HelperError("not_paired", "no pair record")
    return plistlib.loads(data)


def mux_connect(device_id, port):
    mux = Usbmux()
    r = mux.request({"MessageType": "Connect", "DeviceID": device_id,
                     "PortNumber": socket.htons(port)})
    if r.get("MessageType") != "Result" or r.get("Number", 1) != 0:
        mux.close()
        raise HelperError("connect_failed", "usbmuxd connect result %r" % r.get("Number"))
    return mux.sock


# ---------------------------------------------------------------- TLS

class TLS:
    def __init__(self, pair):
        self.dir = tempfile.mkdtemp(prefix="iphone-files-")
        os.chmod(self.dir, 0o700)
        cert = os.path.join(self.dir, "c.pem")
        key = os.path.join(self.dir, "k.pem")
        for path, data in ((cert, pair["HostCertificate"]), (key, pair["HostPrivateKey"])):
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "wb") as f:
                f.write(data)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        for ciphers in ("ALL:!aNULL:!eNULL:@SECLEVEL=0", "ALL:!aNULL:!eNULL", "ALL"):
            try:
                ctx.set_ciphers(ciphers)
                break
            except ssl.SSLError:
                continue
        try:
            ctx.load_cert_chain(cert, key)
        finally:
            shutil.rmtree(self.dir, ignore_errors=True)
        self.ctx = ctx

    def wrap(self, sock):
        try:
            return self.ctx.wrap_socket(sock)
        except (ssl.SSLError, OSError) as e:
            raise HelperError("ssl", str(e))


# ---------------------------------------------------------------- plist service framing

class PlistConn:
    def __init__(self, sock):
        self.sock = sock

    def send(self, obj):
        payload = plistlib.dumps(obj)
        self.sock.sendall(struct.pack(">I", len(payload)) + payload)

    def recv(self):
        n = struct.unpack(">I", recv_exact(self.sock, 4))[0]
        return plistlib.loads(recv_exact(self.sock, n))

    def request(self, obj):
        self.send(obj)
        return self.recv()

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


# ---------------------------------------------------------------- lockdownd

class Lockdown:
    def __init__(self, udid):
        self.dev = find_device(udid)
        self.udid = udid
        self.pair = read_pair_record(udid)
        self.tls = TLS(self.pair)
        self.conn = PlistConn(mux_connect(self.dev["id"], LOCKDOWN_PORT))
        r = self.conn.request({"Label": LABEL, "Request": "QueryType"})
        if r.get("Type") != "com.apple.mobile.lockdown":
            raise HelperError("lockdown", "unexpected lockdown type")
        req = {"Label": LABEL, "Request": "StartSession", "HostID": self.pair["HostID"]}
        if "SystemBUID" in self.pair:
            req["SystemBUID"] = self.pair["SystemBUID"]
        r = self.conn.request(req)
        err = r.get("Error")
        if err:
            if err in ("InvalidHostID", "PairingDialogResponsePending", "UserDeniedPairing"):
                raise HelperError("not_paired", err)
            if err == "PasswordProtected":
                raise HelperError("locked", err)
            raise HelperError("lockdown", err)
        if r.get("EnableSessionSSL"):
            self.conn.sock = self.tls.wrap(self.conn.sock)

    def get_value(self, key=None, domain=None):
        req = {"Label": LABEL, "Request": "GetValue"}
        if key:
            req["Key"] = key
        if domain:
            req["Domain"] = domain
        r = self.conn.request(req)
        return r.get("Value")

    def start_service(self, name):
        r = self.conn.request({"Label": LABEL, "Request": "StartService", "Service": name})
        err = r.get("Error")
        if err:
            if err == "PasswordProtected":
                raise HelperError("locked", err)
            raise HelperError("service", "%s: %s" % (name, err))
        sock = mux_connect(self.dev["id"], r["Port"])
        if r.get("EnableServiceSSL"):
            sock = self.tls.wrap(sock)
        return sock

    def close(self):
        self.conn.close()


# ---------------------------------------------------------------- AFC

AFC_MAGIC = b"CFA6LPAA"
OP_STATUS, OP_DATA, OP_READ_DIR = 1, 2, 3
OP_REMOVE_PATH, OP_MAKE_DIR, OP_GET_FILE_INFO, OP_GET_DEVINFO = 8, 9, 10, 11
OP_FILE_OPEN, OP_FILE_OPEN_RES, OP_FILE_READ, OP_FILE_WRITE = 13, 14, 15, 16
OP_FILE_CLOSE, OP_RENAME_PATH, OP_REMOVE_PATH_AND_CONTENTS = 20, 24, 34
MODE_RDONLY, MODE_WRONLY = 1, 3

AFC_ERRORS = {
    7: "invalid_arg", 8: "not_found", 9: "is_dir", 10: "permission",
    16: "exists", 17: "busy", 18: "no_space", 20: "io", 33: "not_empty",
}


class AFC:
    def __init__(self, sock):
        self.sock = sock
        self.num = 0

    def _send(self, op, args=b"", payload=b""):
        this_len = 40 + len(args)
        hdr = struct.pack("<8sQQQQ", AFC_MAGIC, this_len + len(payload), this_len, self.num, op)
        self.num += 1
        self.sock.sendall(hdr + args + payload)

    def _recv(self):
        hdr = recv_exact(self.sock, 40)
        magic, entire, this_len, _num, op = struct.unpack("<8sQQQQ", hdr)
        if magic != AFC_MAGIC:
            raise HelperError("afc", "bad magic")
        data = recv_exact(self.sock, entire - 40) if entire > 40 else b""
        if op == OP_STATUS:
            code = struct.unpack("<Q", data[:8])[0] if len(data) >= 8 else 0
            if code != 0:
                raise HelperError(AFC_ERRORS.get(code, "afc_%d" % code), "afc error %d" % code)
        return op, data

    def call(self, op, args=b"", payload=b""):
        self._send(op, args, payload)
        return self._recv()

    @staticmethod
    def _p(path):
        return path.encode("utf-8") + b"\0"

    def listdir(self, path):
        _, data = self.call(OP_READ_DIR, self._p(path))
        names = [n.decode("utf-8", "replace") for n in data.split(b"\0") if n]
        return [n for n in names if n not in (".", "..")]

    def stat(self, path):
        _, data = self.call(OP_GET_FILE_INFO, self._p(path))
        parts = data.split(b"\0")
        info = {}
        for i in range(0, len(parts) - 1, 2):
            info[parts[i].decode()] = parts[i + 1].decode("utf-8", "replace")
        return info

    def exists(self, path):
        try:
            self.stat(path)
            return True
        except HelperError as e:
            if e.code == "not_found":
                return False
            raise

    def is_dir(self, path):
        return self.stat(path).get("st_ifmt") == "S_IFDIR"

    def mkdir(self, path):
        self.call(OP_MAKE_DIR, self._p(path))

    def remove(self, path):
        try:
            self.call(OP_REMOVE_PATH_AND_CONTENTS, self._p(path))
        except HelperError as e:
            if e.code not in ("afc_15", "invalid_arg"):
                raise
            # старые iOS: удаляем по одному
            if self.is_dir(path):
                for n in self.listdir(path):
                    self.remove(posixpath.join(path, n))
            self.call(OP_REMOVE_PATH, self._p(path))

    def rename(self, src, dst):
        self.call(OP_RENAME_PATH, self._p(src) + self._p(dst))

    def open(self, path, mode):
        op, data = self.call(OP_FILE_OPEN, struct.pack("<Q", mode) + self._p(path))
        if op != OP_FILE_OPEN_RES or len(data) < 8:
            raise HelperError("afc", "file open failed")
        return struct.unpack("<Q", data[:8])[0]

    def close_file(self, h):
        self.call(OP_FILE_CLOSE, struct.pack("<Q", h))

    def read(self, h, size):
        _, data = self.call(OP_FILE_READ, struct.pack("<QQ", h, size))
        return data

    def write(self, h, data):
        self.call(OP_FILE_WRITE, struct.pack("<Q", h), data)

    def devinfo(self):
        _, data = self.call(OP_GET_DEVINFO)
        parts = data.split(b"\0")
        return {parts[i].decode(): parts[i + 1].decode() for i in range(0, len(parts) - 1, 2)}


# ---------------------------------------------------------------- helpers

def open_documents(udid, bundle):
    ld = Lockdown(udid)
    try:
        sock = ld.start_service("com.apple.mobile.house_arrest")
    finally:
        ld.close()
    conn = PlistConn(sock)
    r = conn.request({"Command": "VendDocuments", "Identifier": bundle})
    if r.get("Error"):
        conn.close()
        raise HelperError("app_not_found", r["Error"])
    return AFC(sock)


def remote_path(rel):
    """Путь в UI ('/', '/Папка') -> путь AFC внутри /Documents. Без выхода наружу."""
    rel = rel or "/"
    parts = []
    for p in rel.replace("\\", "/").split("/"):
        if p in ("", "."):
            continue
        if p == "..":
            raise HelperError("invalid_path", rel)
        parts.append(p)
    return posixpath.join(ROOT, *parts) if parts else ROOT


def check_name(name):
    if not name or name in (".", "..") or "/" in name or "\0" in name:
        raise HelperError("invalid_name", name)
    return name


def split_ext(name):
    if name.startswith(".") or "." not in name:
        return name, ""
    i = name.rfind(".")
    return name[:i], name[i:]


def free_remote_name(afc, directory, name):
    if not afc.exists(posixpath.join(directory, name)):
        return name
    base, ext = split_ext(name)
    for i in range(2, 10000):
        cand = "%s %d%s" % (base, i, ext)
        if not afc.exists(posixpath.join(directory, cand)):
            return cand
    raise HelperError("exists", name)


def free_local_name(directory, name):
    if not os.path.lexists(os.path.join(directory, name)):
        return name
    base, ext = split_ext(name)
    for i in range(2, 10000):
        cand = "%s %d%s" % (base, i, ext)
        if not os.path.lexists(os.path.join(directory, cand)):
            return cand
    raise HelperError("exists", name)


def skip_local(name):
    return name == ".DS_Store" or name.startswith("._")


def safe_local_name(name):
    name = name.replace("/", "_").replace("\0", "")
    if name in ("", ".", ".."):
        name = "_"
    return name


class Progress:
    def __init__(self, total):
        self.total = total
        self.done = 0
        self.last = 0.0

    def add(self, n, name, force=False):
        self.done += n
        now = time.time()
        if force or now - self.last > 0.15:
            self.last = now
            out({"progress": self.done, "total": self.total, "file": name})


def local_size(path):
    if os.path.islink(path):
        return 0
    if os.path.isdir(path):
        total = 0
        for root, dirs, files in os.walk(path):
            dirs[:] = [d for d in dirs if not skip_local(d)]
            for f in files:
                fp = os.path.join(root, f)
                if not skip_local(f) and os.path.isfile(fp) and not os.path.islink(fp):
                    total += os.path.getsize(fp)
        return total
    return os.path.getsize(path)


PARTIAL = []


def push_file(afc, local, rdir, name, prog):
    dst = posixpath.join(rdir, name)
    h = afc.open(dst, MODE_WRONLY)
    try:
        with open(local, "rb") as f:
            while True:
                buf = f.read(CHUNK)
                if not buf:
                    break
                afc.write(h, buf)
                prog.add(len(buf), name)
    except BaseException:
        # недописанный файл удалит cmd_push через новое соединение
        PARTIAL.append(dst)
        raise
    afc.close_file(h)
    return name


def push_any(afc, local, rdir, prog, top=True):
    name = safe_local_name(os.path.basename(local.rstrip("/")))
    if top:
        name = free_remote_name(afc, rdir, name)
    if os.path.isdir(local) and not os.path.islink(local):
        target = posixpath.join(rdir, name)
        if not afc.exists(target):
            afc.mkdir(target)
        for n in sorted(os.listdir(local)):
            if skip_local(n):
                continue
            p = os.path.join(local, n)
            if os.path.islink(p):
                continue
            push_any(afc, p, target, prog, top=False)
        return name
    if os.path.isfile(local):
        return push_file(afc, local, rdir, name, prog)
    return None


def remote_size(afc, path):
    st = afc.stat(path)
    if st.get("st_ifmt") == "S_IFDIR":
        return sum(remote_size(afc, posixpath.join(path, n)) for n in afc.listdir(path))
    return int(st.get("st_size", "0"))


def pull_any(afc, rpath, ldir, prog, top=True):
    st = afc.stat(rpath)
    name = safe_local_name(posixpath.basename(rpath))
    if top:
        name = free_local_name(ldir, name)
    target = os.path.join(ldir, name)
    if st.get("st_ifmt") == "S_IFDIR":
        os.makedirs(target, exist_ok=True)
        for n in afc.listdir(rpath):
            pull_any(afc, posixpath.join(rpath, n), target, prog, top=False)
        return name
    if st.get("st_ifmt") not in ("S_IFREG", None):
        return None
    size = int(st.get("st_size", "0"))
    h = afc.open(rpath, MODE_RDONLY)
    tmp = target + ".iphone-files-part"
    try:
        with open(tmp, "wb") as f:
            left = size
            while left > 0:
                buf = afc.read(h, min(CHUNK, left))
                if not buf:
                    break
                f.write(buf)
                left -= len(buf)
                prog.add(len(buf), name)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    finally:
        afc.close_file(h)
    os.replace(tmp, target)
    mt = st.get("st_mtime")
    if mt and mt.isdigit():
        t = int(mt) / 1e9
        try:
            os.utime(target, (t, t))
        except OSError:
            pass
    return name


# ---------------------------------------------------------------- commands

def cmd_devices(_args):
    result = []
    for d in list_devices():
        item = {"udid": d["udid"], "connection": d["connection"], "paired": True}
        try:
            ld = Lockdown(d["udid"])
            try:
                item["name"] = ld.get_value("DeviceName")
                item["model"] = ld.get_value("ProductType")
                item["ios"] = ld.get_value("ProductVersion")
                item["class"] = ld.get_value("DeviceClass")
            finally:
                ld.close()
        except HelperError as e:
            item["paired"] = e.code not in ("not_paired",)
            item["error"] = e.code
        result.append(item)
    out({"ok": True, "devices": result})


def cmd_watch(_args):
    parent = os.getppid()
    mux = Usbmux(timeout=2)
    r = mux.request({"MessageType": "Listen"})
    if r.get("Number", 0) != 0:
        raise HelperError("usbmuxd", "listen failed")
    out({"ok": True, "event": "listening"})
    while True:
        # приложение закрылось (в т.ч. при обновлении) - выходим, не оставляя процесс
        if os.getppid() != parent:
            return
        try:
            m = mux.recv()
        except socket.timeout:
            continue
        t = m.get("MessageType")
        if t in ("Attached", "Detached", "Paired"):
            out({"event": t.lower(), "id": m.get("DeviceID"),
                 "udid": m.get("Properties", {}).get("SerialNumber")})


# приложения, куда обычно кладут файлы - показываем первыми
POPULAR = {
    "com.readdle.ReaddleDocsIPad", "org.videolan.vlc-ios", "com.apple.Pages", "com.apple.Numbers",
    "com.apple.Keynote", "com.apple.mobilegarageband", "com.apple.iMovie", "com.firecore.infuse",
    "com.nplayer.nPlayer", "com.microsoft.Office.Word", "com.microsoft.Office.Excel",
    "com.microsoft.Office.Powerpoint", "com.adobe.Adobe-Reader", "com.apple.clips",
    "com.blackmagic-design.DaVinciResolve-iPad", "com.lumafusion.app", "com.documentsapp.Documents",
    "com.charlessoft.pdf-reader", "com.tencent.xin", "ru.yandex.disk",
}


def cmd_apps(args):
    udid = args[0]
    ld = Lockdown(udid)
    try:
        conn = PlistConn(ld.start_service("com.apple.mobile.installation_proxy"))
    finally:
        ld.close()
    attrs = ["CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName",
             "UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace",
             "UISupportsDocumentBrowser", "ApplicationType"]
    conn.send({"Command": "Browse",
               "ClientOptions": {"ApplicationType": "Any", "ReturnAttributes": attrs}})
    apps = []
    while True:
        r = conn.recv()
        if r.get("Error"):
            conn.close()
            raise HelperError("apps", r["Error"])
        for a in r.get("CurrentList", []) or []:
            if not a.get("UIFileSharingEnabled"):
                continue
            if a.get("ApplicationType") in ("Hidden", "Internal"):
                continue
            files = bool(a.get("LSSupportsOpeningDocumentsInPlace") or a.get("UISupportsDocumentBrowser"))
            apps.append({
                "bundle": a.get("CFBundleIdentifier"),
                "name": a.get("CFBundleDisplayName") or a.get("CFBundleName") or a.get("CFBundleIdentifier"),
                "filesApp": files,
            })
        if r.get("Status") == "Complete":
            break
    conn.close()
    apps.sort(key=lambda a: (not a["filesApp"], a["bundle"] not in POPULAR, (a["name"] or "").lower()))
    out({"ok": True, "apps": apps})


def cmd_icons(args):
    udid, outdir, bundles = args[0], args[1], args[2:]
    os.makedirs(outdir, exist_ok=True)
    ld = Lockdown(udid)
    try:
        conn = PlistConn(ld.start_service("com.apple.springboardservices"))
    finally:
        ld.close()
    saved = []
    for b in bundles:
        try:
            r = conn.request({"command": "getIconPNGData", "bundleId": b})
        except HelperError:
            break
        data = r.get("pngData")
        if data:
            fn = os.path.join(outdir, safe_local_name(b) + ".png")
            with open(fn, "wb") as f:
                f.write(data)
            saved.append(b)
    conn.close()
    out({"ok": True, "saved": saved})


def cmd_ls(args):
    udid, bundle, rel = args[0], args[1], args[2] if len(args) > 2 else "/"
    afc = open_documents(udid, bundle)
    path = remote_path(rel)
    if not afc.exists(path):
        if path == ROOT:
            out({"ok": True, "path": "/", "items": []})
            return
        raise HelperError("not_found", rel)
    items = []
    for n in afc.listdir(path):
        try:
            st = afc.stat(posixpath.join(path, n))
        except HelperError:
            continue
        kind = st.get("st_ifmt", "")
        mt = st.get("st_mtime", "0")
        items.append({
            "name": n,
            "dir": kind == "S_IFDIR",
            "link": kind == "S_IFLNK",
            "size": int(st.get("st_size", "0") or 0),
            "mtime": int(mt) / 1e9 if mt.isdigit() else 0,
        })
    items.sort(key=lambda i: (not i["dir"], i["name"].lower()))
    out({"ok": True, "path": "/" + path[len(ROOT):].lstrip("/"), "items": items})


def cmd_mkdir(args):
    udid, bundle, rel = args[0], args[1], args[2]
    afc = open_documents(udid, bundle)
    path = remote_path(rel)
    parent, name = posixpath.split(path)
    check_name(name)
    if not afc.exists(ROOT):
        afc.mkdir(ROOT)
    name = free_remote_name(afc, parent, name)
    afc.mkdir(posixpath.join(parent, name))
    out({"ok": True, "name": name})


def cmd_rm(args):
    udid, bundle = args[0], args[1]
    afc = open_documents(udid, bundle)
    removed = 0
    for rel in args[2:]:
        path = remote_path(rel)
        if path == ROOT:
            raise HelperError("invalid_path", rel)
        afc.remove(path)
        removed += 1
    out({"ok": True, "removed": removed})


def cmd_rename(args):
    udid, bundle, src, newname = args[0], args[1], args[2], args[3]
    afc = open_documents(udid, bundle)
    s = remote_path(src)
    if s == ROOT:
        raise HelperError("invalid_path", src)
    check_name(newname)
    d = posixpath.join(posixpath.dirname(s), newname)
    if d == s:
        out({"ok": True, "name": newname})
        return
    if afc.exists(d):
        raise HelperError("exists", newname)
    afc.rename(s, d)
    out({"ok": True, "name": newname})


def cmd_push(args):
    udid, bundle, rel, locals_ = args[0], args[1], args[2], args[3:]
    locals_ = [os.path.abspath(p) for p in locals_ if os.path.exists(p)]
    if not locals_:
        raise HelperError("not_found", "no local files")
    afc = open_documents(udid, bundle)
    rdir = remote_path(rel)
    if not afc.exists(ROOT):
        afc.mkdir(ROOT)
    if not afc.exists(rdir):
        raise HelperError("not_found", rel)
    total = sum(local_size(p) for p in locals_)
    try:
        info = afc.devinfo()
        free = int(info.get("FSFreeBytes", "0"))
        if free and total > free:
            raise HelperError("no_space", "need %d, free %d" % (total, free))
    except HelperError as e:
        if e.code == "no_space":
            raise
    prog = Progress(total)
    out({"progress": 0, "total": total, "file": ""})
    names = []
    try:
        for p in locals_:
            n = push_any(afc, p, rdir, prog)
            if n:
                names.append(n)
    except BaseException:
        # отмена или обрыв: не оставляем на iPhone недописанный файл
        import signal
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        if PARTIAL:
            try:
                clean = open_documents(udid, bundle)
                for d in PARTIAL:
                    try:
                        clean.call(OP_REMOVE_PATH, clean._p(d))
                    except HelperError:
                        pass
            except Exception:
                pass
        raise
    prog.add(0, "", force=True)
    out({"ok": True, "names": names, "bytes": prog.done})


def cmd_pull(args):
    udid, bundle, ldir, rels = args[0], args[1], args[2], args[3:]
    if not os.path.isdir(ldir):
        raise HelperError("not_found", ldir)
    afc = open_documents(udid, bundle)
    paths = [remote_path(r) for r in rels]
    total = sum(remote_size(afc, p) for p in paths)
    prog = Progress(total)
    out({"progress": 0, "total": total, "file": ""})
    names = []
    for p in paths:
        n = pull_any(afc, p, ldir, prog)
        if n:
            names.append(n)
    prog.add(0, "", force=True)
    out({"ok": True, "names": names, "bytes": prog.done})


def cmd_space(args):
    afc = open_documents(args[0], args[1])
    info = afc.devinfo()
    out({"ok": True, "free": int(info.get("FSFreeBytes", "0")), "total": int(info.get("FSTotalBytes", "0"))})


def cmd_version(_args):
    out({"ok": True, "version": VERSION, "python": sys.version.split()[0],
         "ssl": ssl.OPENSSL_VERSION})


COMMANDS = {
    "devices": (cmd_devices, 0), "watch": (cmd_watch, 0), "apps": (cmd_apps, 1),
    "icons": (cmd_icons, 2), "ls": (cmd_ls, 2), "mkdir": (cmd_mkdir, 3),
    "rm": (cmd_rm, 3), "rename": (cmd_rename, 4), "push": (cmd_push, 4),
    "pull": (cmd_pull, 4), "space": (cmd_space, 2), "version": (cmd_version, 0),
}


def _on_term(_sig, _frame):
    raise KeyboardInterrupt


LOG_PATH = os.path.expanduser("~/Library/Logs/iphone-files.log")


def log(line):
    try:
        if os.path.exists(LOG_PATH) and os.path.getsize(LOG_PATH) > 512 * 1024:
            os.replace(LOG_PATH, LOG_PATH + ".1")
        with open(LOG_PATH, "a") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + line + "\n")
    except OSError:
        pass


def main(argv):
    rc = _main(argv)
    if argv and argv[0] not in ("version",):
        log("%s -> %s" % (argv[0], "ok" if rc == 0 else LAST_ERROR[0]))
    return rc


LAST_ERROR = [""]


def _main(argv):
    import signal
    signal.signal(signal.SIGTERM, _on_term)
    if not argv or argv[0] not in COMMANDS:
        out({"ok": False, "code": "usage", "message": "commands: " + ", ".join(sorted(COMMANDS))})
        return 2
    fn, nmin = COMMANDS[argv[0]]
    if len(argv) - 1 < nmin:
        out({"ok": False, "code": "usage", "message": "not enough arguments"})
        return 2
    try:
        fn(argv[1:])
        return 0
    except HelperError as e:
        LAST_ERROR[0] = "%s %s" % (e.code, e.message)
        out({"ok": False, "code": e.code, "message": e.message})
    except KeyboardInterrupt:
        out({"ok": False, "code": "cancelled", "message": "cancelled"})
    except (ConnectionError, socket.timeout, ssl.SSLError) as e:
        out({"ok": False, "code": "disconnected", "message": str(e)})
    except OSError as e:
        out({"ok": False, "code": "local_io", "message": str(e)})
    except Exception as e:  # noqa
        LAST_ERROR[0] = "internal %s: %s" % (type(e).__name__, e)
        out({"ok": False, "code": "internal", "message": "%s: %s" % (type(e).__name__, e)})
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

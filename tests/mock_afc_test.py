#!/usr/bin/env python3
# Проверка AFC-логики помощника без iPhone: поддельный AFC-сервер поверх папки.
import io, json, os, shutil, socket, struct, sys, tempfile, threading, contextlib, importlib.util

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("h", os.path.join(HERE, "..", "iphone-helper.py"))
h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)

class FakeAFC(threading.Thread):
    def __init__(self, sock, root):
        super().__init__(daemon=True); self.s = sock; self.root = root; self.files = {}; self.nh = 1
    def p(self, path):
        return os.path.join(self.root, path.lstrip("/"))
    def reply(self, op, data=b""):
        hdr = struct.pack("<8sQQQQ", b"CFA6LPAA", 40 + len(data), 40 + (len(data) if op != 2 else 0), 0, op)
        self.s.sendall(hdr + data)
    def status(self, code): self.reply(1, struct.pack("<Q", code))
    def run(self):
        try:
            while True:
                hdr = h.recv_exact(self.s, 40)
                _, entire, this_len, _, op = struct.unpack("<8sQQQQ", hdr)
                args = h.recv_exact(self.s, this_len - 40) if this_len > 40 else b""
                payload = h.recv_exact(self.s, entire - this_len) if entire > this_len else b""
                path = args.split(b"\0")[0].decode() if op in (3, 8, 9, 10, 34) else None
                if op == 3:
                    fp = self.p(path)
                    if not os.path.isdir(fp): self.status(8); continue
                    self.reply(2, b"\0".join(n.encode() for n in [".", ".."] + os.listdir(fp)) + b"\0")
                elif op == 10:
                    fp = self.p(path)
                    if not os.path.lexists(fp): self.status(8); continue
                    st = os.stat(fp)
                    kind = "S_IFDIR" if os.path.isdir(fp) else "S_IFREG"
                    d = {"st_size": str(st.st_size), "st_ifmt": kind, "st_mtime": str(int(st.st_mtime * 1e9))}
                    self.reply(2, b"".join(k.encode() + b"\0" + v.encode() + b"\0" for k, v in d.items()))
                elif op == 9:
                    fp = self.p(path)
                    os.makedirs(fp, exist_ok=True); self.status(0)
                elif op in (8, 34):
                    fp = self.p(path)
                    if not os.path.lexists(fp): self.status(8); continue
                    if os.path.isdir(fp):
                        if op == 8 and os.listdir(fp): self.status(33); continue
                        shutil.rmtree(fp)
                    else: os.unlink(fp)
                    self.status(0)
                elif op == 24:
                    a, b = args.split(b"\0")[:2]
                    os.rename(self.p(a.decode()), self.p(b.decode())); self.status(0)
                elif op == 13:
                    mode = struct.unpack("<Q", args[:8])[0]; path = args[8:].split(b"\0")[0].decode()
                    fp = self.p(path)
                    if mode == 1 and not os.path.exists(fp): self.status(8); continue
                    f = open(fp, "rb" if mode == 1 else "wb")
                    hd = self.nh; self.nh += 1; self.files[hd] = f
                    self.reply(14, struct.pack("<Q", hd))
                elif op == 15:
                    hd, size = struct.unpack("<QQ", args[:16]); self.reply(2, self.files[hd].read(size))
                elif op == 16:
                    hd = struct.unpack("<Q", args[:8])[0]; self.files[hd].write(payload); self.status(0)
                elif op == 20:
                    hd = struct.unpack("<Q", args[:8])[0]; self.files.pop(hd).close(); self.status(0)
                elif op == 11:
                    d = {"FSFreeBytes": "1000000000", "FSTotalBytes": "2000000000"}
                    self.reply(2, b"".join(k.encode() + b"\0" + v.encode() + b"\0" for k, v in d.items()))
                else:
                    self.status(15)
        except h.HelperError:
            pass

def run(argv, phone):
    a, b = socket.socketpair()
    FakeAFC(b, phone).start()
    h.open_documents = lambda u, bnd: h.AFC(a)
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = h.main(argv)
    lines = [json.loads(l) for l in buf.getvalue().splitlines()]
    return rc, lines[-1], lines

def check(cond, msg):
    print(("OK   " if cond else "FAIL ") + msg)
    if not cond: check.fail += 1
check.fail = 0

phone = tempfile.mkdtemp(); mac = tempfile.mkdtemp(); back = tempfile.mkdtemp()
os.makedirs(os.path.join(phone, "Documents"))
# локальные файлы
big = os.path.join(mac, "Видео большое.bin")
with open(big, "wb") as f: f.write(os.urandom(3 * 1024 * 1024 + 123))
os.makedirs(os.path.join(mac, "Папка", "Вложенная"))
open(os.path.join(mac, "Папка", "a.txt"), "w").write("привет")
open(os.path.join(mac, "Папка", ".DS_Store"), "w").write("x")
open(os.path.join(mac, "Папка", "Вложенная", "b.txt"), "w").write("b")

rc, r, lines = run(["push", "U", "B", "/", big, os.path.join(mac, "Папка")], phone)
check(rc == 0 and r["ok"], "push файл + папка: %s" % r)
check(any("progress" in l for l in lines), "есть строки прогресса")
check(open(os.path.join(phone, "Documents", "Видео большое.bin"), "rb").read() == open(big, "rb").read(), "большой файл совпадает побайтно")
check(os.path.exists(os.path.join(phone, "Documents", "Папка", "Вложенная", "b.txt")), "вложенная папка скопирована")
check(not os.path.exists(os.path.join(phone, "Documents", "Папка", ".DS_Store")), ".DS_Store пропущен")

rc, r, _ = run(["push", "U", "B", "/", big], phone)
check(r.get("names") == ["Видео большое 2.bin"], "повтор -> имя с цифрой 2: %s" % r.get("names"))

rc, r, _ = run(["ls", "U", "B", "/"], phone)
names = [i["name"] for i in r["items"]]
check(r["ok"] and names[0] == "Папка" and r["items"][0]["dir"], "ls: папки сверху: %s" % names)

rc, r, _ = run(["ls", "U", "B", "/Папка"], phone)
check(r["path"] == "/Папка" and len(r["items"]) == 2, "ls подпапки: %s" % r)

rc, r, _ = run(["mkdir", "U", "B", "/Новая папка"], phone)
check(r["ok"] and os.path.isdir(os.path.join(phone, "Documents", "Новая папка")), "mkdir")
rc, r, _ = run(["mkdir", "U", "B", "/Новая папка"], phone)
check(r.get("name") == "Новая папка 2", "mkdir повтор -> «Новая папка 2»")

rc, r, _ = run(["rename", "U", "B", "/Новая папка 2", "Фото"], phone)
check(r["ok"] and os.path.isdir(os.path.join(phone, "Documents", "Фото")), "rename")
rc, r, _ = run(["rename", "U", "B", "/Фото", "Папка"], phone)
check(not r["ok"] and r["code"] == "exists", "rename в существующее имя -> exists")

rc, r, _ = run(["pull", "U", "B", back, "/Видео большое.bin", "/Папка"], phone)
check(r["ok"] and open(os.path.join(back, "Видео большое.bin"), "rb").read() == open(big, "rb").read(), "pull большой файл побайтно")
check(open(os.path.join(back, "Папка", "Вложенная", "b.txt")).read() == "b", "pull папки рекурсивно")
rc, r, _ = run(["pull", "U", "B", back, "/Папка"], phone)
check(r.get("names") == ["Папка 2"], "pull повтор -> «Папка 2»")
check(not any(n.endswith(".iphone-files-part") for n in os.listdir(back)), "нет временных .part")

rc, r, _ = run(["rm", "U", "B", "/Папка", "/Фото"], phone)
check(r["ok"] and not os.path.exists(os.path.join(phone, "Documents", "Папка")), "rm папки с содержимым")
rc, r, _ = run(["rm", "U", "B", "/"], phone)
check(not r["ok"] and r["code"] == "invalid_path", "rm корня запрещён")
rc, r, _ = run(["ls", "U", "B", "/../.."], phone)
check(not r["ok"] and r["code"] == "invalid_path", "выход за /Documents запрещён")
rc, r, _ = run(["mkdir", "U", "B", "/a/../b"], phone)
check(not r["ok"], "mkdir с .. запрещён")
rc, r, _ = run(["ls", "U", "B", "/Нет такой"], phone)
check(not r["ok"] and r["code"] == "not_found", "ls несуществующей -> not_found")
rc, r, _ = run(["space", "U", "B"], phone)
check(r["ok"] and r["free"] == 1000000000, "space")

shutil.rmtree(os.path.join(phone, "Documents"))
rc, r, _ = run(["ls", "U", "B", "/"], phone)
check(r["ok"] and r["items"] == [], "пустое приложение без Documents -> пустой список")
rc, r, _ = run(["push", "U", "B", "/", os.path.join(mac, "Папка", "a.txt")], phone)
check(r["ok"] and os.path.exists(os.path.join(phone, "Documents", "a.txt")), "push создаёт Documents при отсутствии")

print("\nИтог: %s" % ("все проверки пройдены" if not check.fail else "%d ошибок" % check.fail))
sys.exit(1 if check.fail else 0)

#!/usr/bin/env python3
"""Tải APK từ GitHub Release mới nhất, kiểm tra chữ ký, tự thêm signing hash + dex hash vào allow-list.
Tin mọi APK có chữ ký hợp lệ nằm trong release của repo đã cấu hình."""
import fcntl, hashlib, json, os, pwd, re, shutil, subprocess, sys, tempfile, zipfile

INSTALL = "/opt/mtunnel"
CONF = "/etc/mtunnel"          # chỉ root đọc/ghi
SIG_FILE = f"{INSTALL}/.attestation_signing_hashes.json"
DEX_FILE = f"{INSTALL}/.dex_hashes.json"
STATE = f"{CONF}/auto_hash_state.json"


def read_text(path, default=""):
    try:
        with open(path) as f:
            return f.read().strip()
    except FileNotFoundError:
        return default


def load(path, default):
    text = read_text(path)
    return json.loads(text) if text else default   # file hỏng -> dừng, không ghi đè


def save(path, doc, owner=None):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w") as f:
        json.dump(doc, f, indent=2)
        if owner:
            u = pwd.getpwnam(owner)
            os.fchown(f.fileno(), u.pw_uid, u.pw_gid)
    os.replace(tmp, path)


def curl(url, accept, out=None):
    token = read_text(f"{CONF}/apk_token")
    headers = f"Accept: {accept}\n"
    if token:
        headers += f"Authorization: Bearer {token}\n"
    # header đi qua stdin để token không lộ trong `ps`
    cmd = ["curl", "-fsSL", "--retry", "2", "--max-time", "600", "-H", "@-", url]
    if out:
        cmd += ["-o", out]
    return subprocess.run(cmd, input=headers.encode(), check=True, stdout=subprocess.PIPE).stdout


def signing_hashes(apk):
    tool = shutil.which("apksigner")
    if not tool:
        raise ValueError("chưa cài apksigner")
    # có distro cài apksigner là file JAR, có distro là script
    cmd = ["java", "-jar", tool] if zipfile.is_zipfile(tool) else [tool]
    r = subprocess.run(cmd + ["verify", "--print-certs", apk],
                       capture_output=True, text=True)
    if r.returncode != 0:
        raise ValueError("chữ ký APK không hợp lệ: " + r.stderr.strip()[:300])
    found = set()
    for line in r.stdout.splitlines():
        m = re.search(r"certificate SHA-256 digest: ([0-9a-f]{64})", line)
        if m and "Source Stamp" not in line:
            found.add(m.group(1))
    return found


def dex_hash(apk):
    with zipfile.ZipFile(apk) as z:
        names = sorted(n for n in z.namelist() if re.match(r"^classes\d*\.dex$", n))
        if not names:
            raise ValueError("không có classes.dex")
        joined = b"".join(hashlib.sha256(z.read(n)).digest() for n in names)
    return hashlib.sha256(joined).hexdigest()


def add(path, h):
    doc = load(path, {"allowed": []})
    if h in doc.setdefault("allowed", []):
        return "đã có"
    doc["allowed"].append(h)
    save(path, doc, owner="www-data")
    return "ĐÃ THÊM"


def main():
    os.makedirs(CONF, mode=0o700, exist_ok=True)
    lock = open(f"{CONF}/auto_hash.lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)

    repo = read_text(f"{CONF}/apk_repo")
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo):
        sys.exit("Chưa cấu hình repo (owner/repo)")
    releases = json.loads(curl(f"https://api.github.com/repos/{repo}/releases?per_page=10",
                               "application/vnd.github+json"))
    apks, tag = [], None
    for rel in releases:   # GitHub trả mới nhất trước
        apks = [a for a in rel["assets"] if a["name"].lower().endswith(".apk")]
        if apks and not rel["draft"]:
            tag = rel["tag_name"]
            break
    if not tag:
        sys.exit("Không thấy release nào có file .apk")

    done = set(load(STATE, []))
    failed = False
    for a in apks:
        key = f"{a['id']}:{a['updated_at']}"
        if key in done:      # đã xử lý: hash bạn đã xoá sẽ không bị thêm lại
            continue
        try:
            with tempfile.TemporaryDirectory() as d:
                apk = f"{d}/app.apk"
                curl(a["url"], "application/octet-stream", apk)
                signers = signing_hashes(apk)
                if not signers:
                    raise ValueError("không đọc được signing hash")
                h = dex_hash(apk)
            for sig in sorted(signers):
                print(f"{tag} {a['name']}: {add(SIG_FILE, sig)} signing hash {sig}")
            print(f"{tag} {a['name']}: {add(DEX_FILE, h)} dex hash {h}")
            done.add(key)
            save(STATE, sorted(done))
        except Exception as e:
            failed = True
            print(f"{tag} {a['name']}: LỖI {e}", file=sys.stderr)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()

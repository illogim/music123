#!/usr/bin/env python3
"""YouTube -> DFPWM для CC: Tweaked. Запускается в GitHub Actions.

env: QUERY (ссылка или поиск), JOBID, REPO, GH_TOKEN
Результат: коммит <slug>-<vid>.dfpwm в main + POST ссылки в ntfy.sh/svinyt-res-<JOBID>
"""
import glob
import json
import os
import re
import subprocess
import sys
import urllib.request
import urllib.parse

QUERY = os.environ["QUERY"].strip()
JOBID = re.sub(r"[^a-zA-Z0-9]", "", os.environ.get("JOBID", "manual"))[:16] or "manual"
REPO = os.environ["REPO"]
TOKEN = os.environ["GH_TOKEN"]
BPS = 6000  # байт dfpwm в секунду

PREC = 10
PREC_POW = 1 << PREC
PREC_POW_HALF = PREC_POW >> 1
STRENGTH_MIN = 1 << (PREC - 8 + 1)


def encode_dfpwm(pcm: bytes) -> bytes:
    charge, strength, previous_bit = 0, 0, False
    out = bytearray()
    acc = nbits = 0
    for s in pcm:
        c = s - 256 if s >= 128 else s
        if c > 127:
            c = 127
        elif c < -128:
            c = -128
        current_bit = c > charge or (c == charge and c == 127)
        target = 127 if current_bit else -128
        next_charge = charge + (strength * (target - charge) + PREC_POW_HALF) // PREC_POW
        if next_charge == charge and next_charge != target:
            next_charge += 1 if current_bit else -1
        charge = next_charge
        z = PREC_POW - 1 if current_bit == previous_bit else 0
        if strength != z:
            strength += 1 if current_bit == previous_bit else -1
        if strength < STRENGTH_MIN:
            strength = STRENGTH_MIN
        previous_bit = current_bit
        acc = (acc >> 1) | (128 if current_bit else 0)
        nbits += 1
        if nbits == 8:
            out.append(acc)
            acc = nbits = 0
    if nbits:
        # acc уже выровнен по старшим битам байта, младшие = нулевой паддинг
        out.append(acc)
    return bytes(out)


def ntfy(message: str):
    try:
        req = urllib.request.Request(
            f"https://ntfy.sh/svinyt-res-{JOBID}",
            data=message.encode("utf-8"), method="POST")
        urllib.request.urlopen(req, timeout=30).read()
    except Exception as e:  # noqa: BLE001
        print("ntfy error:", e)


def sh(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def run(cmd, **kw):
    p = subprocess.run(cmd, **kw)
    if p.returncode != 0:
        raise RuntimeError("cmd failed: " + " ".join(cmd)[:120])


# PO-token провайдер (bgutil): если собран в воркфлоу - yt-dlp проходит
# bot-check даже с датацентровых IP
POT_SCRIPT = "bgutil-ytdlp-pot-provider/server/build/generate_once.js"


def yt_dlp_args(extra=None):
    args = ["yt-dlp"]
    if extra:
        args += extra
    if os.path.exists(POT_SCRIPT):
        args += ["--extractor-args",
                 "youtubepot-bgutilscript:script_path=" + os.path.abspath(POT_SCRIPT)]
    return args


def _http_get(url, timeout=60):
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (yt2cc)"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


COBALT_ENDPOINTS = [
    "https://cobalt-api.kwiatekmiki.com",
    "https://cobalt-api.meowing.de",
    "https://cobalt-backend.canine.tools",
    "https://api.c.imput.net",
]

INVIDIOUS_INSTANCES = [
    "https://inv.nadeko.net",
    "https://invidious.nerdvpn.de",
    "https://yewtu.be",
    "https://invidious.private.coffee",
    "https://iv.melmac.space",
    "https://invidious.f5.si",
]


def cobalt_audio(vid):
    """Скачивает аудио через публичные cobalt-инстансы. Путь файла или None."""
    body = json.dumps({
        "url": f"https://www.youtube.com/watch?v={vid}",
        "downloadMode": "audio",
    }).encode("utf-8")
    for base in COBALT_ENDPOINTS:
        try:
            req = urllib.request.Request(
                base.rstrip("/") + "/", data=body, method="POST",
                headers={"Accept": "application/json",
                         "Content-Type": "application/json",
                         "User-Agent": "yt2cc"})
            with urllib.request.urlopen(req, timeout=60) as r:
                resp = json.loads(r.read().decode("utf-8", "replace"))
            url = resp.get("url")
            if resp.get("status") in ("tunnel", "redirect", "tunnel-redirect") and url:
                data = _http_get(url, timeout=180)
                if len(data) > 50000:
                    with open("src_cobalt.m4a", "wb") as fh:
                        fh.write(data)
                    print(f"cobalt ok: {base} ({len(data)} bytes)")
                    return "src_cobalt.m4a"
        except Exception as e:  # noqa: BLE001
            print(f"cobalt fail {base}: {str(e)[:90]}")
    return None


def invidious_audio(vid):
    """Скачивает аудио (itag 140 m4a) через инстансы Invidious."""
    for base in INVIDIOUS_INSTANCES:
        try:
            data = _http_get(f"{base}/latest_version?id={vid}&itag=140&local=true",
                             timeout=120)
            if len(data) > 100000:
                with open("src_inv.m4a", "wb") as fh:
                    fh.write(data)
                print(f"invidious ok: {base} ({len(data)} bytes)")
                return "src_inv.m4a"
        except Exception as e:  # noqa: BLE001
            print(f"invidious fail {base}: {str(e)[:90]}")
    return None


def invidious_search(query):
    for base in INVIDIOUS_INSTANCES:
        try:
            data = _http_get(f"{base}/api/v1/search?q={urllib.parse.quote(query)}"
                             f"&type=video", timeout=30)
            j = json.loads(data.decode("utf-8", "replace"))
            if isinstance(j, list) and j:
                return j[0].get("videoId"), j[0].get("title") or "track"
        except Exception:
            continue
    return None, None


def resolve_fallback(query):
    """yt-dlp забанили -> качаем через cobalt/invidious. (vid, title, src) или None."""
    m = re.search(r"(?:[?&]v=|youtu\.be/|/shorts/)([A-Za-z0-9_-]{11})", query)
    vid = m.group(1) if m else None
    if vid:
        title = None
        try:
            data = _http_get("https://www.youtube.com/oembed?url="
                             f"https://www.youtube.com/watch?v={vid}&format=json",
                             timeout=20)
            title = json.loads(data.decode("utf-8", "replace")).get("title")
        except Exception:
            pass
        src = cobalt_audio(vid) or invidious_audio(vid)
        if src:
            return vid, (title or "track"), src
    elif not re.match(r"https?://", query):
        vid, title = invidious_search(query)
        if vid:
            src = cobalt_audio(vid) or invidious_audio(vid)
            if src:
                return vid, title, src
    return None, None, None


def slug(title: str) -> str:
    t = re.sub(r"[^A-Za-z0-9]+", "-", title).strip("-").lower()
    return t[:32] or "track"


# клиенты YouTube: на датацентровых IP часто "Sign in to confirm you're not a bot",
# перебираем пока какой-нибудь не сработает
CLIENTS = [None, "tv", "ios", "mweb", "android"]


def resolve(query):
    target = query if re.match(r"https?://", query) else "ytsearch1:" + query
    for cl in CLIENTS:
        args = yt_dlp_args(["--no-playlist", "--skip-download",
                            "--print", "id", "--print", "title"])
        if cl:
            args += ["--extractor-args", f"youtube:player_client={cl}"]
        args.append(target)
        p = sh(args)
        print(f"[debug] client={cl or 'default'} rc={p.returncode} "
              f"out={p.stdout[:120]!r} err={p.stderr[-160:]!r}")
        lines = [l.strip() for l in p.stdout.splitlines() if l.strip()]
        if p.returncode == 0 and len(lines) >= 2:
            return lines[0], lines[-1], cl
    return None, None, None


def fail(msg: str):
    print("FAIL:", msg[:300])
    ntfy("ERROR: " + msg[:140])
    sys.exit(1)


def main():
    if not QUERY:
        fail("Empty query")

    # 1) resolve video id + title
    vid, title, cl = resolve(QUERY)
    src_pre = None
    if vid is None:
        print("[fallback] yt-dlp забанен, пробую cobalt/invidious")
        vid, title, src_pre = resolve_fallback(QUERY)
        if vid is None:
            fail("resolve: все пути упали (bot-check YouTube)")
        cl = None
    print(f"resolved via {cl or 'fallback'}: {vid} | {title}")
    _finish(vid, title, cl, src_pre)


def _finish(vid, title, cl, src_pre=None):
    global QUERY
    fname = f"{slug(title)}-{vid}.dfpwm"
    print("video:", vid, "|", title, "->", fname)

    # 2) convert if not already in repo
    if os.path.exists(fname):
        print("already in repo, skip conversion")
    else:
        src = src_pre
        if not src:
            base = yt_dlp_args(["--no-playlist", "-f", "bestaudio",
                                "-o", "src.%(ext)s"])
            if cl:
                base += ["--extractor-args", f"youtube:player_client={cl}"]
            base.append(f"https://www.youtube.com/watch?v={vid}")
            run(base)
            srcs = [f for f in glob.glob("src.*") if not f.endswith(".pcm")]
            if not srcs:
                fail("download failed")
            src = srcs[0]
        run(["ffmpeg", "-y", "-i", src, "-vn", "-ar", "48000", "-ac", "1",
             "-c:a", "pcm_s8", "-f", "s8", "src.pcm"])
        with open("src.pcm", "rb") as fh:
            dfpwm = encode_dfpwm(fh.read())
        with open(fname, "wb") as fh:
            fh.write(dfpwm)
        cleanup = ["src.pcm"]
        if not src_pre:
            cleanup += [f for f in glob.glob("src.*") if f != "src.pcm"]
        if src_pre:
            cleanup.append(src_pre)
        for f in cleanup:
            try:
                os.remove(f)
            except OSError:
                pass
        dur = len(dfpwm) / BPS
        print(f"converted: {len(dfpwm)} bytes (~{int(dur//60)}:{int(dur%60):02d})")

    # 3) commit to main
    sh(["git", "config", "user.name", "yt2cc"])
    sh(["git", "config", "user.email", "yt2cc@users.noreply.github.com"])
    sh(["git", "add", fname])
    c = sh(["git", "commit", "-m", f"yt2cc: {title}"])
    if "nothing to commit" not in (c.stdout + c.stderr):
        remote = f"https://x-access-token:{TOKEN}@github.com/{REPO}.git"
        r = sh(["git", "push", remote, "main"])
        if r.returncode != 0:
            fail("push: " + r.stderr[-200:])
        print("pushed")
    else:
        print("no changes to commit")

    # 4) notify the player
    raw = f"https://raw.githubusercontent.com/{REPO}/main/{fname}"
    print("RESULT:", raw)
    ntfy(raw)
    print("ALL OK")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # noqa: BLE001
        try:
            ntfy("ERROR: " + str(e)[:140])
        except Exception:
            pass
        raise

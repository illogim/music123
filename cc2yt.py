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


def slug(title: str) -> str:
    t = re.sub(r"[^A-Za-z0-9]+", "-", title).strip("-").lower()
    return t[:32] or "track"


# клиенты YouTube: на датацентровых IP часто "Sign in to confirm you're not a bot",
# перебираем пока какой-нибудь не сработает
CLIENTS = [None, "tv", "ios", "mweb", "android"]


def resolve(query):
    target = query if re.match(r"https?://", query) else "ytsearch1:" + query
    for cl in CLIENTS:
        args = ["yt-dlp", "--no-playlist", "--skip-download",
                "--print", "id", "--print", "title"]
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
    if vid is None:
        fail("resolve: все клиенты yt-dlp упали (bot-check YouTube)")
    print(f"resolved via {cl or 'default'}: {vid} | {title}")
    _finish(vid, title, cl)


def _finish(vid, title, cl):
    global QUERY
    fname = f"{slug(title)}-{vid}.dfpwm"
    print("video:", vid, "|", title, "->", fname)

    # 2) convert if not already in repo
    if os.path.exists(fname):
        print("already in repo, skip conversion")
    else:
        dl = ["yt-dlp", "--no-playlist", "-f", "bestaudio",
              "-o", "src.%(ext)s"]
        if cl:
            dl += ["--extractor-args", f"youtube:player_client={cl}"]
        dl.append(f"https://www.youtube.com/watch?v={vid}")
        run(dl)
        srcs = [f for f in glob.glob("src.*") if not f.endswith(".pcm")]
        if not srcs:
            fail("download failed")
        run(["ffmpeg", "-y", "-i", srcs[0], "-vn", "-ar", "48000", "-ac", "1",
             "-c:a", "pcm_s8", "-f", "s8", "src.pcm"])
        with open("src.pcm", "rb") as fh:
            dfpwm = encode_dfpwm(fh.read())
        with open(fname, "wb") as fh:
            fh.write(dfpwm)
        for f in srcs + ["src.pcm"]:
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

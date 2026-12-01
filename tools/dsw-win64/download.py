import concurrent.futures
import hashlib
from pathlib import Path
import re
import subprocess
import sys

url, length, sha256, dst, *chunks = sys.argv[1:]
length = int(length)
chunk = int(chunks[0]) if chunks else 384 * 1024
dst = Path(dst)

def digest(path):
    with path.open('rb') as file:
        h = hashlib.sha256()
        for data in iter(lambda: file.read(1024 * 1024), b''):
            h.update(data)
        return h.hexdigest()

if dst.is_file() and dst.stat().st_size == length and digest(dst) == sha256:
    sys.exit(0)

parts = Path(str(dst) + f'.ranges-{chunk}')
parts.mkdir(exist_ok=True)

def download(start):
    stop = min(length, start + chunk) - 1
    n = stop - start + 1
    part = parts / str(start)
    if part.is_file() and part.stat().st_size == n:
        return part
    headers = part.with_suffix('.headers')
    tmp = part.with_suffix('.part')
    pending = part.with_suffix('.pending')
    for attempt in range(10):
        have = pending.stat().st_size if pending.is_file() else 0
        if have == n:
            pending.replace(part)
            headers.unlink(missing_ok=True)
            return part
        if have > n:
            raise RuntimeError(f'{pending}: larger than expected')
        offset = start + have
        tmp.unlink(missing_ok=True)
        headers.unlink(missing_ok=True)
        # Some HTTP caches key only on the URL, not Range.
        key = f'jisu_range={offset}-{stop}-{attempt}'
        request = url + ('&' if '?' in url else '?') + key
        subprocess.run(['curl', '-fsSL', '--connect-timeout', '8', '--max-time', '35', '--range', f'{offset}-{stop}', '-H', 'Accept: application/octet-stream', '-D', str(headers), '-o', str(tmp), request], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        expect = rf'^content-range:\s*bytes\s+{offset}-{stop}/{length}\s*$'
        if tmp.is_file() and 0 < tmp.stat().st_size <= n - have and headers.is_file() and re.search(expect, headers.read_text(errors='replace'), re.I | re.M):
            with pending.open('ab') as output:
                output.write(tmp.read_bytes())
        tmp.unlink(missing_ok=True)
    if pending.is_file() and pending.stat().st_size == n:
        pending.replace(part)
        headers.unlink(missing_ok=True)
        return part
    raise RuntimeError(f'{dst.name}: unable to fetch bytes {start}-{stop}')

with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
    paths = list(pool.map(download, range(0, length, chunk)))
tmp = Path(str(dst) + '.verified-part')
with tmp.open('wb') as output:
    for piece in paths:
        output.write(piece.read_bytes())
if tmp.stat().st_size != length or digest(tmp) != sha256:
    tmp.unlink()
    for piece in paths:
        piece.unlink()
    raise SystemExit(f'{dst.name}: SHA-256 verification failed')
tmp.replace(dst)
for piece in paths:
    piece.unlink()
parts.rmdir()
print(f'{dst.name}: verified {length} bytes ({sha256})')

"""Package the repository Flutter build and native player as a dated read-only exhibit."""
import argparse
import hashlib
import json
import mimetypes
from datetime import datetime
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
for arg in ("flutter", "player", "court", "aligned", "output"):
    parser.add_argument("--"+arg, required=True, type=Path)
parser.add_argument("--ends", required=True, help="ISO 8601 timestamp including time zone")
args = parser.parse_args()
end = datetime.fromisoformat(args.ends)
if end.tzinfo is None:
    parser.error("--ends must include the time zone")
assets = {}
def add(route, path):
    if not path.is_file():
        raise FileNotFoundError(path)
    with path.open("rb") as f:
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    content_type = {".js":"text/javascript",".mjs":"text/javascript",".wasm":"application/wasm",".mp4":"video/mp4",".webm":"video/webm",".woff2":"font/woff2"}.get(path.suffix)
    assets[route] = [digest, path.stat().st_size, content_type or mimetypes.guess_type(path.name)[0] or "application/octet-stream",str(path.resolve())]

for name in ("index.html","flutter_bootstrap.js","flutter.js","main.dart.js","version.json","flutter_service_worker.js","viewer/prewarm.js","viewer/THIRD_PARTY_LICENSES.txt"):
    add("/demo/"+name,args.flutter/name)
for subdir in ("assets","canvaskit"):
    for path in (args.flutter/subdir).rglob("*"):
        if path.is_file():
            add("/demo/"+path.relative_to(args.flutter).as_posix(),path)
for path in args.player.rglob("*"):
    if path.is_file():
        add("/demo/shot-replay/"+path.relative_to(args.player).as_posix(),path)
add("/media/court.mp4",args.court)
add("/media/aligned.mp4",args.aligned)
dest = args.output
dest.mkdir(parents=True,exist_ok=True)
template = Path(__file__).with_name("worker.js").read_text(encoding="utf-8-sig")
catalog = Path(__file__).with_name("clips.json").read_text(encoding="utf-8-sig")
routes = {k:v[:3] for k,v in assets.items()}
worker = "const routes = "+json.dumps(routes)+";\nconst clips = "+catalog+";\nconst deadline = "+str(int(end.timestamp()*1000))+";\n"+template
(dest/"index.js").write_text(worker,encoding="utf-8")
(dest/"upload.json").write_text(json.dumps({v[0]:v[3] for v in assets.values()}),encoding="utf-8")

"""Stage the original Guangzhou shot player and its explicitly listed assets."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


SCRIPTS = Path(__file__).resolve().parent
WORKSPACE = SCRIPTS.parents[1]
CORRECTED_VIDEO = "RANGLE-8p20-3カメラ位置補正-41視点.mp4"
STUDY_VIDEO = "RANGLE-広州シュート軌道補正.mp4"
FRAMES = range(178, 214)
CORRECTED_FRAME = 205
PLAYER_ROUTES = ("shot-orbit.html", "index.html")


def player_media():
    for frame in FRAMES:
        if frame != CORRECTED_FRAME:
            yield f"shot-orbits/{frame}.mp4"
            yield f"shot-lite/time-{frame}.mp4"
            for extension in ("avif", "webp"):
                yield f"shot-previews/{frame}.{extension}"
        for camera in (20, 30):
            yield f"shot-originals/{camera}-{frame}.webp"
    for view in range(1, 40):
        yield f"shot-angle-motion/{view}.mp4"
    for view in range(41):
        yield f"shot-lite/view-{view}.mp4"
    for camera in (20, 30):
        for kind in ("cam", "model"):
            yield f"shot-originals/{kind}-{camera}.mp4"


def stage_html(destination, player):
    study = (SCRIPTS / "shot-study.html").read_text(encoding="utf-8-sig")
    back_link = 'href="index.html">フィードへ戻る'
    if study.count(back_link) != 1:
        raise ValueError("Expected one feed return link in shot-study.html")
    destination.mkdir(parents=True, exist_ok=True)
    (destination / "shot-study.html").write_text(
        study.replace(back_link, 'href="/demo/">フィードへ戻る'), encoding="utf-8"
    )
    for route in PLAYER_ROUTES:
        shutil.copyfile(player, destination / route)
    shutil.copyfile(SCRIPTS / "shot-orbit-card.html", destination / "shot-orbit-card.html")


def encode_corrected_frame(destination, source, ffmpeg):
    def encode(video, target, *arguments):
        target = destination / target
        target.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=target.parent) as temporary:
            output = Path(temporary) / target.name
            subprocess.run(
                [ffmpeg, "-v", "error", "-nostdin", "-i", str(video), "-an", *arguments, str(output)],
                check=True,
            )
            output.replace(target)
        return target

    common = ("-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "veryfast",
              "-g", "6", "-threads", "2", "-movflags", "+faststart")
    full = encode(source, "shot-orbit-820.mp4", "-vf", "settb=1/25,setpts=N",
                  "-r", "25", *common, "-crf", "17")
    lite = encode(full, f"shot-lite/time-{CORRECTED_FRAME}.mp4", "-vf", "scale=960:540:flags=lanczos",
                  *common, "-crf", "22")
    tile = ("-vf", "scale=192:108:flags=area,tile=7x6:nb_frames=41", "-frames:v", "1")
    encode(lite, f"shot-previews/{CORRECTED_FRAME}.avif", *tile,
           "-c:v", "libaom-av1", "-still-picture", "1", "-cpu-used", "6", "-crf", "27")
    encode(lite, f"shot-previews/{CORRECTED_FRAME}.webp", *tile, "-c:v", "libwebp", "-quality", "84")


def asset_sources(media_source, outputs):
    names = (
        "demo-tour.mjs", "encode-motion.mjs", "export-picks.mjs", "picks-poster.mjs",
        "publication-link.mjs", "shot-ball-x.json", "shot-pick.mjs",
        "vendor/mp4-muxer/mp4-muxer.js", "vendor/mp4-muxer/LICENSE",
        "vendor/qrcode-generator/qrcode.mjs", "vendor/qrcode-generator/LICENSE",
    )
    sources = {name: SCRIPTS / name for name in names}
    sources.update({name: media_source / name for name in (*player_media(), "shot-native-views.mp4")})
    sources["LICENSE"] = SCRIPTS.parent / "LICENSE"
    sources["picks.mjs"] = SCRIPTS / "audience-picks.mjs"
    sources["shot-study.mp4"] = outputs / STUDY_VIDEO
    return sources


def write_manifest(destination, path, names):
    files = []
    for name in sorted(names):
        asset = destination / name
        with asset.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        files.append({"path": name, "bytes": asset.stat().st_size, "sha256": digest})
    manifest = {"bytes": sum(asset["bytes"] for asset in files), "files": files}
    path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--player-html", type=Path, default=SCRIPTS / "shot-orbit.html")
    parser.add_argument("--media-source", type=Path, default=SCRIPTS, help="Directory with the original shot media tree.")
    parser.add_argument("--outputs", type=Path, default=WORKSPACE / "outputs", help="Directory with the study and corrected videos.")
    parser.add_argument("--corrected-video", type=Path, help="Override the corrected 1080p video path.")
    parser.add_argument("--ffmpeg", help="FFmpeg executable. Defaults to FFmpeg on PATH or imageio-ffmpeg.")
    parser.add_argument("--html-only", action="store_true", help="Refresh the HTML in an existing staging folder.")
    parser.add_argument("--manifest", type=Path, help="Write a checksum manifest outside the staging folder.")
    args = parser.parse_args()
    if args.manifest and args.manifest.resolve().is_relative_to(args.destination.resolve()):
        parser.error("--manifest must be outside the staging folder")

    sources = asset_sources(args.media_source, args.outputs)
    corrected_video = args.corrected_video or args.outputs / CORRECTED_VIDEO
    generated_media = (
        "publication.json", "shot-orbit-820.mp4", f"shot-lite/time-{CORRECTED_FRAME}.mp4",
        f"shot-previews/{CORRECTED_FRAME}.avif", f"shot-previews/{CORRECTED_FRAME}.webp",
    )

    if args.html_only:
        for name in (*sources, *generated_media):
            if not (args.destination / name).is_file():
                parser.error(f"--html-only requires a complete stage; missing {name}")
    else:
        for source in [args.player_html, corrected_video, *sources.values()]:
            if not source.is_file():
                raise FileNotFoundError(source)
        ffmpeg = args.ffmpeg or shutil.which("ffmpeg")
        if not ffmpeg:
            import imageio_ffmpeg

            ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
        for name, source in sources.items():
            target = args.destination / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
        publication = {"version": 1, "works": {}}
        (args.destination / "publication.json").write_text(json.dumps(publication) + "\n", encoding="utf-8")
        encode_corrected_frame(args.destination, corrected_video, ffmpeg)

    stage_html(args.destination, args.player_html)
    if args.manifest:
        write_manifest(args.destination, args.manifest,
                       (*sources, *generated_media, *PLAYER_ROUTES, "shot-study.html", "shot-orbit-card.html"))


if __name__ == "__main__":
    main()

"""Cantella's tag reader (ADR-0002).

Long-lived: reads requests from stdin and writes responses to stdout, each
a JSON object framed by a 4-byte big-endian length (Erlang {packet, 4}).

Requests:  {"op": "ping"}  |  {"op": "read", "path": "..."}
           |  {"op": "front_cover", "path": "..."}  |  {"op": "pictures", "path": "..."}
Responses: {"ok": true, "result": ...}  |  {"ok": false, "error": "..."}

Tags are keyed as mutagen reports them. Every value is a list of strings;
pictures are summarised separately, never sent as bytes, except by the
front_cover and pictures ops. A write may also replace a file's pictures
with a given list, each read from a file.
"""

import base64
import json
import os
import struct
import sys

import mutagen
from mutagen.apev2 import APEv2, APEValue, BINARY
from mutagen.flac import FLAC, Picture
from mutagen.ogg import OggFileType
from mutagen.id3 import ID3
from mutagen.mp4 import MP4, MP4Cover, MP4FreeForm
import mutagen.id3


def clean(value):
    # Postgres JSON can't hold NUL, and lone surrogates aren't valid UTF-8.
    return str(value).replace("\x00", "").encode("utf-8", "replace").decode("utf-8")


def picture(kind, mime, data, description="", width=None, height=None):
    return {
        "type": kind,
        "mime": mime,
        "description": clean(description),
        "size": len(data),
        "width": width or None,
        "height": height or None,
    }


def id3_values(frame):
    if hasattr(frame, "text"):
        text = frame.text if isinstance(frame.text, list) else [frame.text]
        return [clean(t) for t in text]
    if hasattr(frame, "url"):
        return [clean(frame.url)]
    if hasattr(frame, "data"):
        try:
            return [clean(frame.data.decode("utf-8"))]
        except UnicodeDecodeError:
            return [f"<{len(frame.data)} bytes>"]
    if hasattr(frame, "rating"):
        return [str(frame.rating)]
    return [clean(frame)]


def read_id3(tags):
    out, pictures = {}, []
    for frame in tags.values():
        if frame.FrameID == "APIC":
            pictures.append(picture(PICTURE_TYPES.get(frame.type, str(frame.type)), frame.mime, frame.data, frame.desc))
        else:
            out.setdefault(clean(frame.HashKey), []).extend(id3_values(frame))
    return "ID3v2.%d" % tags.version[1], out, pictures


def vorbis_pictures(f):
    """FLAC keeps pictures in blocks; Ogg in base64 METADATA_BLOCK_PICTURE comments."""
    if isinstance(f, FLAC):
        return f.pictures
    found = []
    for key, value in f.tags or []:
        if key.lower() == "metadata_block_picture":
            try:
                found.append(Picture(base64.b64decode(value)))
            except Exception:
                pass
    return found


def read_vorbis(f):
    out = {}
    # Iterate the raw (key, value) pairs: keeps each value and the key's case.
    for key, value in f.tags or []:
        if key.lower() != "metadata_block_picture":
            out.setdefault(clean(key), []).append(clean(value))
    pictures = [
        picture(PICTURE_TYPES.get(p.type, str(p.type)), p.mime, p.data, p.desc, p.width, p.height)
        for p in vorbis_pictures(f)
    ]
    return "Vorbis comments", out, pictures


def mp4_value(value):
    if isinstance(value, tuple):
        return "/".join(str(v) for v in value if v) or "0"
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, bytes):
        return clean(value.decode("utf-8", "replace"))
    return clean(value)


def read_mp4(tags):
    out, pictures = {}, []
    for key, values in (tags or {}).items():
        for value in values if isinstance(values, list) else [values]:
            if isinstance(value, MP4Cover):
                mime = "image/png" if value.imageformat == MP4Cover.FORMAT_PNG else "image/jpeg"
                pictures.append(picture("Front cover", mime, value))
            else:
                out.setdefault(clean(key), []).append(mp4_value(value))
    return "MP4", out, pictures


# foobar2000 / Picard Cover Art (Front) binary: "filename\x00" + image bytes.
APE_COVER_TYPES = {
    "front": 3,
    "back": 4,
    "leaflet": 5,
    "media": 6,
    "lead artist": 7,
    "artist": 8,
    "conductor": 9,
    "band": 10,
    "composer": 11,
    "lyricist": 12,
    "other": 0,
}


def ape_cover_key(kind):
    """APEv2 cover key Picard / foobar write for an ID3 picture type."""
    name = {
        3: "Front",
        4: "Back",
        5: "Leaflet",
        6: "Media",
        7: "Lead Artist",
        8: "Artist",
        9: "Conductor",
        10: "Band",
        11: "Composer",
        12: "Lyricist",
    }.get(int(kind), "Other")
    return f"Cover Art ({name})"


def ape_cover_type(key):
    lower = key.lower()
    if not lower.startswith("cover art"):
        return None
    inside = lower[lower.find("(") + 1 : lower.rfind(")")] if "(" in lower else "front"
    return APE_COVER_TYPES.get(inside.strip(), 0)


def ape_cover_bytes(value):
    data = bytes(value)
    sep = data.find(b"\x00")
    return data[sep + 1 :] if sep >= 0 else data


def ape_cover_mime(data):
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if data.startswith(b"\x89PNG"):
        return "image/png"
    if data.startswith(b"GIF8"):
        return "image/gif"
    return "application/octet-stream"


def read_ape(tags):
    out = {}
    for key, value in (tags or {}).items():
        if ape_cover_type(key) is not None and getattr(value, "kind", None) == BINARY:
            continue
        # APE text items hold one or more values; list() yields each.
        for part in list(value):
            out.setdefault(clean(key), []).append(clean(part))
    pictures = [
        picture(PICTURE_TYPES.get(kind, str(kind)), mime, data, desc)
        for kind, mime, desc, data in ape_pictures(tags)
    ]
    return "APEv2", out, pictures


def read(path):
    f = mutagen.File(path)
    if f is None:
        raise ValueError("Not a recognised audio file")
    if isinstance(f, (FLAC, OggFileType)):
        tag_format, tags, pictures = read_vorbis(f)
    elif isinstance(f, MP4):
        tag_format, tags, pictures = read_mp4(f.tags)
    elif isinstance(f.tags, ID3):
        tag_format, tags, pictures = read_id3(f.tags)
    elif isinstance(f.tags, APEv2):
        tag_format, tags, pictures = read_ape(f.tags)
    elif f.tags is None:
        tag_format, tags, pictures = None, {}, []
    else:
        tag_format, tags, pictures = type(f.tags).__name__, {}, []
        for key, value in f.tags.items():
            tags.setdefault(clean(key), []).append(clean(value))
    return {"tag_format": tag_format if tags or pictures else None, "tags": tags, "pictures": pictures}


def ape_pictures(tags):
    found = []
    for key, value in (tags or {}).items():
        kind = ape_cover_type(key)
        if kind is not None and getattr(value, "kind", None) == BINARY:
            data = ape_cover_bytes(value)
            found.append((kind, ape_cover_mime(data), "", data))
    # APEv2 has no order; front cover first, then by type.
    return sorted(found, key=lambda item: (item[0] != 3, item[0]))


def front_cover(path):
    """The front cover's bytes (base64), else the first picture, else None."""
    f = mutagen.File(path)
    if f is None:
        raise ValueError("Not a recognised audio file")
    found = []  # (is_front, mime, data)
    if isinstance(f, (FLAC, OggFileType)):
        found = [(p.type == 3, p.mime, p.data) for p in vorbis_pictures(f)]
    elif isinstance(f, MP4):
        for value in (f.tags or {}).get("covr", []):
            mime = "image/png" if value.imageformat == MP4Cover.FORMAT_PNG else "image/jpeg"
            found.append((True, mime, bytes(value)))
    elif isinstance(f.tags, ID3):
        found = [(frame.type == 3, frame.mime, frame.data) for frame in f.tags.getall("APIC")]
    elif isinstance(f.tags, APEv2):
        found = [(kind == 3, mime, data) for kind, mime, _desc, data in ape_pictures(f.tags)]
    if not found:
        return None
    _front, mime, data = sorted(found, key=lambda p: not p[0])[0]
    return {"mime": mime, "data": base64.b64encode(data).decode("ascii")}


def pictures(path):
    """Every embedded picture, in order: type number, mime, description, bytes (base64)."""
    f = mutagen.File(path)
    if f is None:
        raise ValueError("Not a recognised audio file")
    found = []  # (type, mime, desc, data)
    if isinstance(f, (FLAC, OggFileType)):
        found = [(p.type, p.mime, p.desc, p.data) for p in vorbis_pictures(f)]
    elif isinstance(f, MP4):
        for value in (f.tags or {}).get("covr", []):
            mime = "image/png" if value.imageformat == MP4Cover.FORMAT_PNG else "image/jpeg"
            found.append((3, mime, "", bytes(value)))
    elif isinstance(f.tags, ID3):
        found = [(frame.type, frame.mime, frame.desc, frame.data) for frame in f.tags.getall("APIC")]
    elif isinstance(f.tags, APEv2):
        found = ape_pictures(f.tags)
    return [
        {"type": int(kind), "mime": mime, "description": clean(desc), "data": base64.b64encode(data).decode("ascii")}
        for kind, mime, desc, data in found
    ]


def clear_ape_covers(tags):
    for key in [k for k in tags.keys() if ape_cover_type(k) is not None]:
        del tags[key]


def set_pictures(f, wanted):
    """Replaces every embedded picture with `wanted`: [{type, mime, description, file}]."""
    images = []
    for w in wanted:
        with open(w["file"], "rb") as source:
            images.append((int(w["type"]), w["mime"], w.get("description") or "", source.read()))
    if isinstance(f, FLAC):
        f.clear_pictures()
        for kind, mime, desc, data in images:
            p = Picture()
            p.type, p.mime, p.desc, p.data = kind, mime, desc, data
            f.add_picture(p)
    elif isinstance(f, OggFileType):
        blocks = []
        for kind, mime, desc, data in images:
            p = Picture()
            p.type, p.mime, p.desc, p.data = kind, mime, desc, data
            blocks.append(base64.b64encode(p.write()).decode("ascii"))
        for key in [k for k in f.tags.keys() if k.lower() == "metadata_block_picture"]:
            del f.tags[key]
        if blocks:
            f.tags["metadata_block_picture"] = blocks
    elif isinstance(f, MP4):
        f.tags["covr"] = [
            MP4Cover(data, MP4Cover.FORMAT_PNG if mime == "image/png" else MP4Cover.FORMAT_JPEG)
            for _kind, mime, _desc, data in images
        ]
        if not images:
            del f.tags["covr"]
    elif isinstance(f.tags, APEv2):
        clear_ape_covers(f.tags)
        # One binary value per Cover Art key; later same-type images replace earlier.
        for kind, mime, _desc, data in images:
            ext = ".png" if mime == "image/png" else ".jpg"
            key = ape_cover_key(kind)
            filename = key + ext
            f.tags[key] = APEValue(filename.encode("utf-8") + b"\x00" + data, BINARY)
    else:
        f.tags.delall("APIC")
        for i, (kind, mime, desc, data) in enumerate(images):
            # ID3 needs each picture's description to be unique.
            f.tags.add(mutagen.id3.APIC(encoding=3, mime=mime, type=kind, desc=desc or (" " * i), data=data))


def ape_delete(tags, key):
    """APEv2 keys are case-insensitive; drop every spelling that matches."""
    wanted = key.lower()
    for existing in list(tags.keys()):
        if existing.lower() == wanted:
            del tags[existing]


def write(path, tag_format, set_, delete, pictures=None):
    """Changes the file's tags in place: deletes `delete` keys, then sets each
    key in `set_` to its list of values, and replaces its pictures when
    `pictures` is given. Everything else is left as it is. The caller works
    on a copy and verifies it before replacing the file."""
    f = mutagen.File(path)
    if f is None:
        raise ValueError("Not a recognised audio file")
    if f.tags is None:
        f.add_tags()
    if pictures is not None:
        set_pictures(f, pictures)

    if tag_format == "vorbis":
        for key in delete:
            if key in f.tags:
                del f.tags[key]
        for key, values in set_.items():
            f.tags[key] = [str(v) for v in values]
        f.save()
    elif tag_format == "id3":
        for key in delete:
            f.tags.delall(key)
        for key, values in set_.items():
            f.tags.delall(key)
            text = [str(v) for v in values]
            if key.startswith("TXXX:"):
                f.tags.add(mutagen.id3.TXXX(encoding=3, desc=key[5:], text=text))
            elif key.startswith("UFID:"):
                # A unique file identifier, such as Picard's MusicBrainz recording ID.
                f.tags.add(mutagen.id3.UFID(owner=key[5:], data=text[0].encode("utf-8")))
            elif key == "COMM" or key.startswith("COMM:"):
                # Language + description, as Picard writes a plain comment.
                f.tags.add(mutagen.id3.COMM(encoding=3, lang="eng", desc="", text=text))
            else:
                f.tags.add(getattr(mutagen.id3, key)(encoding=3, text=text))
        f.save(v2_version=4)
    elif tag_format == "mp4":
        for key in delete:
            f.tags.pop(key, None)
        for key, values in set_.items():
            if key in ("trkn", "disk"):
                f.tags[key] = [tuple(int(v) for v in values)]
            elif key == "cpil":
                f.tags[key] = bool(int(values[0]))
            elif key.startswith("----:"):
                f.tags[key] = [MP4FreeForm(str(v).encode("utf-8")) for v in values]
            else:
                f.tags[key] = [str(v) for v in values]
        f.save()
    elif tag_format == "ape":
        for key in delete:
            ape_delete(f.tags, key)
        for key, values in set_.items():
            ape_delete(f.tags, key)
            f.tags[key] = [str(v) for v in values]
        f.save()
    else:
        raise ValueError(f"Unknown tag format {tag_format!r}")
    return None


PICTURE_TYPES = {
    0: "Other", 1: "File icon", 2: "Other file icon", 3: "Front cover", 4: "Back cover",
    5: "Leaflet page", 6: "Media", 7: "Lead artist", 8: "Artist", 9: "Conductor",
    10: "Band", 11: "Composer", 12: "Lyricist", 13: "Recording location",
    14: "During recording", 15: "During performance", 16: "Screen capture",
    17: "Bright coloured fish", 18: "Illustration", 19: "Band logo", 20: "Publisher logo",
}


def handle(request):
    op = request.get("op")
    if op == "ping":
        return {"mutagen": mutagen.version_string}
    if op == "read":
        return read(request["path"])
    if op == "front_cover":
        return front_cover(request["path"])
    if op == "pictures":
        return pictures(request["path"])
    if op == "write":
        return write(request["path"], request["tag_format"], request["set"], request["delete"], request.get("pictures"))
    raise ValueError(f"Unknown op {op!r}")


def main():
    stdin, stdout = sys.stdin.buffer, sys.stdout.buffer
    while True:
        header = stdin.read(4)
        if len(header) < 4:
            return
        (length,) = struct.unpack(">I", header)
        try:
            response = {"ok": True, "result": handle(json.loads(stdin.read(length)))}
        except Exception as e:  # noqa: BLE001 — any failure is reported, never fatal
            response = {"ok": False, "error": clean(e) or type(e).__name__}
        data = json.dumps(response).encode("utf-8")
        stdout.write(struct.pack(">I", len(data)) + data)
        stdout.flush()


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        # Cantella closed the port (shutdown or timeout); nothing to report.
        os._exit(0)

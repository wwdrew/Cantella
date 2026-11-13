# PROTOTYPE — throwaway. Sets title and a custom tag (optional value in argv[2]) with mutagen, format-native keys, default save options.
import sys

custom = sys.argv[2] if len(sys.argv) > 2 else "x"
from mutagen import File
from mutagen.id3 import TIT2, TXXX

f = File(sys.argv[1])
kind = type(f).__name__
if kind == "FLAC":
    f["TITLE"] = "SPIKE TITLE"
    f["SPIKE_CUSTOM"] = custom
elif kind == "MP3":
    f.tags.setall("TIT2", [TIT2(encoding=3, text="SPIKE TITLE")])
    f.tags.add(TXXX(encoding=3, desc="SPIKE_CUSTOM", text=custom))
elif kind == "MP4":
    f["\xa9nam"] = ["SPIKE TITLE"]
    f["----:com.apple.iTunes:SPIKE_CUSTOM"] = [custom.encode()]
f.save()

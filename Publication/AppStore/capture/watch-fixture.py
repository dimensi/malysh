"""Write the app's real local WatchConnectivity snapshot format for the isolated Watch sim."""
from datetime import datetime
import argparse
import json
import pathlib
import time
import uuid

parser = argparse.ArgumentParser()
parser.add_argument("path", type=pathlib.Path)
parser.add_argument("scene", choices=("home", "active", "sleep", "today"))
parser.add_argument("--locale", default="ru-RU", choices=("ru-RU", "en-US", "kk-KZ"))
args = parser.parse_args()
name = {"ru-RU": "Ванечка", "en-US": "Oliver", "kk-KZ": "Әли"}[args.locale]

DIARY_ID = "D919A7EF-96A9-4F63-8B30-B5E409412F18"
FEED_ID = "36233F1B-40B6-438F-8C90-F0257A0DE7F0"
# Swift's default JSONEncoder date reference is 2001-01-01T00:00:00Z.
now = time.time() - 978_307_200
start = now - 62 * 60
bottle = {
    "id": "D782F345-8BD8-45A8-9A86-C67DEDA9CD80",
    "babyID": DIARY_ID, "kind": "bottle", "start": start, "end": start + 12 * 60,
    "createdAt": start + 12 * 60, "modifiedAt": start + 12 * 60, "side": "left",
    "leftSeconds": 0, "rightSeconds": 0, "volumeML": 120, "bottleType": "expressed",
    "diaperType": "wet", "note": "",
}
events = [bottle]
if args.scene in ("active", "sleep"):
    feeding_start = now - 6 * 60
    events.append(dict(bottle, id=FEED_ID, kind="sleep" if args.scene == "sleep" else "breast", start=feeding_start, end=None,
                       createdAt=feeding_start, modifiedAt=feeding_start, sideStartedAt=feeding_start))
diary = {"id": DIARY_ID, "name": name, "canWrite": True, "events": events}
if args.scene == "today":
    midnight = datetime.now().astimezone().replace(hour=0, minute=0, second=0, microsecond=0)
    day_start = midnight.timestamp() - 978_307_200
    elapsed = now - day_start
    for kind, fractions, attributes in (
        ("breast", (0.18, 0.40, 0.58, 0.72, 0.84), {"duration": 0.01}),
        ("sleep", (0.07, 0.29, 0.47, 0.66), {"duration": 0.07}),
        ("diaper", (0.22, 0.37, 0.54, 0.81), {"diaperType": "wet"}),
        ("diaper", (0.32, 0.87), {"diaperType": "mixed"}),
    ):
        for offset in fractions:
            at = day_start + elapsed * offset
            end = at + elapsed * attributes.get("duration", 0)
            events.append(dict(bottle, id=str(uuid.uuid4()), kind=kind, start=at, end=end,
                               createdAt=end, modifiedAt=end, volumeML=0,
                               diaperType=attributes.get("diaperType", "wet")))
    diary["statisticsWindow"] = {"start": day_start - 24 * 3600, "entries": []}

snapshot = {
    "streamID": "D8C7B9E1-E29B-4E54-A5DD-07D69BE08AF9", "revision": 1, "generatedAt": now,
    "selectedID": DIARY_ID,
    "diaries": [diary],
}
path = args.path
path.write_text(json.dumps({"snapshot": snapshot, "retiredStreams": [], "pending": []}, ensure_ascii=False))

#!/usr/bin/env python3
"""Print YouTube Music's lyrics for one video id as JSON, for the Yappa DJ app.

{"lines": [{"at": ms, "text": "..."}]} when timed, {"text": "..."} when not,
and null when the song has none. Any failure exits non-zero.
"""

import json
import sys

from ytmusicapi import YTMusic


def main() -> None:
    client = YTMusic()
    browse_id = client.get_watch_playlist(videoId=sys.argv[1], limit=1).get("lyrics")
    lyrics = client.get_lyrics(browse_id, timestamps=True) if browse_id else None
    if not lyrics:
        result = None
    elif lyrics.get("hasTimestamps"):
        result = {
            "lines": [
                {"at": line.start_time, "text": line.text} for line in lyrics["lyrics"]
            ]
        }
    else:
        result = {"text": lyrics["lyrics"]}
    print(json.dumps(result, separators=(",", ":")))


if __name__ == "__main__":
    main()

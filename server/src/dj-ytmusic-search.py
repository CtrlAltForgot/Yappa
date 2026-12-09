#!/usr/bin/env python3
"""Return compact public YouTube Music song-search metadata for the Yappa DJ app (from SynoptiBot)."""

import json
import sys

from ytmusicapi import YTMusic


def main() -> None:
    query = " ".join(sys.argv[1:]).strip()
    if not query:
        print("[]")
        return

    try:
        results = YTMusic().search(query, filter="songs", limit=20)
    except Exception:
        # Ordinary YouTube search remains available as the fallback provider.
        print("[]")
        return

    compact = []
    for result in results:
        video_id = result.get("videoId")
        if not isinstance(video_id, str) or len(video_id) != 11:
            continue
        artists = [
            artist.get("name")
            for artist in result.get("artists", [])
            if isinstance(artist, dict) and isinstance(artist.get("name"), str)
        ]
        thumbnails = result.get("thumbnails") or []
        compact.append(
            {
                "id": video_id,
                "title": result.get("title"),
                "artists": artists,
                "duration": result.get("duration_seconds"),
                "explicit": result.get("isExplicit"),
                "thumbnail": thumbnails[-1].get("url") if thumbnails else None,
                "album": (result.get("album") or {}).get("name"),
                "available": result.get("isAvailable", True),
            }
        )
    print(json.dumps(compact, separators=(",", ":")))


if __name__ == "__main__":
    main()

import time


class ActiveCallLeases:
    """Expire stale bot call pins if the bot process disappears unexpectedly."""

    def __init__(self, ttl_seconds=90):
        self.ttl_seconds = ttl_seconds
        self._leases = {}

    def set(self, guild_id, active, now=None):
        now = time.monotonic() if now is None else now
        if active:
            self._leases[guild_id] = now + self.ttl_seconds
        else:
            self._leases.pop(guild_id, None)
        self._expire(now)
        return len(self._leases)

    def _expire(self, now):
        self._leases = {guild: until for guild, until in self._leases.items() if until > now}

    def count(self, now=None):
        self._expire(time.monotonic() if now is None else now)
        return len(self._leases)

    def active(self, now=None):
        return self.count(now) > 0

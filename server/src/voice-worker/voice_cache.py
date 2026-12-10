from collections import OrderedDict


class VoiceConditioningCache:
    """Keep a small LRU of Chatterbox speaker conditionals on the model device."""

    def __init__(self, max_entries=8):
        self.max_entries = max(1, int(max_entries))
        self._entries = OrderedDict()
        self.hits = 0
        self.misses = 0

    @property
    def keys(self):
        return list(self._entries)

    def clear(self):
        self._entries.clear()

    def activate(self, key, model, wav_path=None, prepare_kwargs=None):
        conditionals = self._entries.get(key)
        if conditionals is not None:
            self._entries.move_to_end(key)
            self.hits += 1
            model.conds = conditionals
            return True
        if wav_path is None:
            return None

        model.prepare_conditionals(wav_path, **(prepare_kwargs or {'exaggeration': 0.0, 'norm_loudness': True}))
        conditionals = model.conds
        self._entries[key] = conditionals
        self._entries.move_to_end(key)
        self.misses += 1
        while len(self._entries) > self.max_entries:
            self._entries.popitem(last=False)
        return False

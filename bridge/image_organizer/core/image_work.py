"""Image work with a dedicated foreground slot and upgradable requests."""

from collections import OrderedDict
import threading


class ImageWork:
    def __init__(self, background_workers=3):
        self._high = OrderedDict()
        self._low = OrderedDict()
        self._ready = threading.Condition()
        self._closed = False
        for index in range(background_workers + 1):
            threading.Thread(
                target=self._run, args=(index == 0,), name=f"preview-{index}",
            ).start()

    def add(self, key, foreground, call):
        with self._ready:
            if self._closed:
                return
            (self._high if foreground else self._low)[key] = call
            self._ready.notify_all()

    def promote(self, key):
        with self._ready:
            if (call := self._low.pop(key, None)) is not None:
                self._high[key] = call
                self._ready.notify_all()

    def discard(self, key):
        with self._ready:
            return self._high.pop(key, None) or self._low.pop(key, None)

    def close(self):
        with self._ready:
            self._closed = True
            self._high.clear()
            self._low.clear()
            self._ready.notify_all()

    def _run(self, foreground_only):
        while True:
            with self._ready:
                self._ready.wait_for(
                    lambda: self._closed or self._high or (not foreground_only and self._low)
                )
                if self._closed:
                    return
                _, call = (self._high or self._low).popitem(last=False)
            call()

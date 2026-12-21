"""File writing that tolerates Windows scanners holding a mapping on recently written files
(plain open(path, "w") then fails with EINVAL / EACCES for a short while)."""
import os
import time


def write_bytes(path: str, data: bytes) -> None:
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    last = None
    for attempt in range(120):
        try:
            with open(path, "wb") as f:
                f.write(data)
            return
        except OSError as e:
            last = e
        try:
            # overwrite in place, then shrink if needed
            with open(path, "r+b") as f:
                f.seek(0)
                f.write(data)
                f.truncate()
            return
        except OSError as e:
            last = e
        tmp = f"{path}.tmp{os.getpid()}"
        try:
            with open(tmp, "wb") as f:
                f.write(data)
            os.replace(tmp, path)
            return
        except OSError as e:
            last = e
            try:
                os.remove(tmp)
            except OSError:
                pass
        time.sleep(0.25)
    raise last


def write_text(path: str, text: str) -> None:
    write_bytes(path, text.encode("utf-8"))


def write_if_changed(path: str, text: str) -> bool:
    data = text.encode("utf-8")
    try:
        with open(path, "rb") as f:
            if f.read() == data:
                return False
    except OSError:
        pass
    write_bytes(path, data)
    return True

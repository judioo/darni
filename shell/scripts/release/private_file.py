"""A file only its owner can read, for what a watch keeps between its two looks.

`owner-data-watch.py` keeps the digests of the person's files, `prompt-window-watch.py` the
titles of prompt windows. Both write their first look through `write_private`, so the rule is
in one place (security QD-01; consistency REVIEW-eae75a852-4dbef5db2, should 1).

Loaded by path: the watches run under `python3 -I`, which keeps their folder off sys.path.
"""
import os
import secrets


def write_private(path, text):
    """A new file its owner alone can read; an older one of that name is replaced.

    The file is made new beside `path` (`O_EXCL`, `O_NOFOLLOW`, mode 0600), written, and moved
    onto `path`. So it never keeps an older file's mode; a link at that name is replaced, never
    followed; and a reader of `path` finds the whole of the old file, or the whole of the new
    one, or none, never a part (scripts/release/screen-run-guard.sh reads a run's first look at
    the windows while the run goes on)."""
    folder, name = os.path.split(os.path.abspath(path))
    beside = os.path.join(folder, f".{name}.{os.getpid()}.{secrets.token_hex(8)}.new")
    descriptor = os.open(beside, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(beside, path)
    except BaseException:
        try:
            os.unlink(beside)
        except OSError:
            pass
        raise

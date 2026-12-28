"""Puts one file into the library without ever following a symbolic link (#202).

    cantella_place.py copy|move BASE SOURCE ROOT DEST TMP

SOURCE is a file somewhere under BASE (a download folder). DEST is a path
relative to ROOT (a Storage Root). Every folder below BASE and ROOT, and the
file itself, is opened with O_NOFOLLOW, one step at a time from the folder
above, so a link can't be followed however quickly it is swapped in. DEST is
written under the hidden name TMP, then given its name with a hard link (or,
where there are none, by taking the name first), which fails if the name is
taken: nothing is ever overwritten.

Exit codes: 0 done, 2 the source isn't a plain file, 3 the destination is
taken, 4 a folder on the way to the destination is a link, 1 anything else
(the reason is printed).
"""

import os
import stat
import sys

FOLDER = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


class Refused(Exception):
    def __init__(self, code, why):
        super().__init__(why)
        self.code = code


def parts_of(path):
    parts = path.split(os.sep)
    if not all(parts) or "." in parts or ".." in parts:
        raise Refused(1, f"unsafe path: {path}")
    return parts


def open_folder(base, parts, refuse, make=False):
    # BASE itself may be a link: the client or an Admin chose it. Below it, never.
    fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        for part in parts:
            if make:
                try:
                    os.mkdir(part, 0o777, dir_fd=fd)
                except FileExistsError:
                    pass
            try:
                inner = os.open(part, FOLDER, dir_fd=fd)
            except OSError:
                raise Refused(refuse, f"{part} isn't a plain folder")
            os.close(fd)
            fd = inner
        return fd
    except BaseException:
        os.close(fd)
        raise


def publish(folder, tmp, name):
    """Gives the finished file TMP its real name, unless that name is taken."""
    try:
        try:
            os.link(tmp, name, src_dir_fd=folder, dst_dir_fd=folder, follow_symlinks=False)
        except FileExistsError:
            raise Refused(3, f"{name} is already there")
        except OSError:
            # No hard links on this filesystem (some network shares). Take the
            # name with an empty file, which fails if it's taken, then rename
            # the finished file over that.
            try:
                os.close(os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o666, dir_fd=folder))
            except FileExistsError:
                raise Refused(3, f"{name} is already there")
            os.rename(tmp, name, src_dir_fd=folder, dst_dir_fd=folder)
            return
        os.unlink(tmp, dir_fd=folder)
    except Refused:
        os.unlink(tmp, dir_fd=folder)
        raise


def place(mode, base, source, root, dest, tmp):
    source_parts = parts_of(os.path.relpath(source, base))
    source_name = source_parts.pop()
    dest_parts = parts_of(dest)
    dest_name = dest_parts.pop()

    source_dir = open_folder(base, source_parts, 2)
    dest_dir = open_folder(root, dest_parts, 4, make=True)

    try:
        try:
            src = os.open(source_name, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=source_dir)
        except OSError:
            raise Refused(2, f"{source_name} isn't a plain file")
        with os.fdopen(src, "rb") as reader:
            info = os.fstat(reader.fileno())
            if not stat.S_ISREG(info.st_mode):
                raise Refused(2, f"{source_name} isn't a plain file")

            try:
                os.unlink(tmp, dir_fd=dest_dir)  # left by an import that was cut off
            except FileNotFoundError:
                pass
            out = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o666, dir_fd=dest_dir)
            with os.fdopen(out, "wb") as writer:
                while chunk := reader.read(1 << 20):
                    writer.write(chunk)
                writer.flush()
                os.fchmod(writer.fileno(), stat.S_IMODE(info.st_mode))
                os.fsync(writer.fileno())

        publish(dest_dir, tmp, dest_name)

        if mode == "move":
            # Only the file that was copied: never whatever has been put there since.
            now = os.stat(source_name, dir_fd=source_dir, follow_symlinks=False)
            if (now.st_dev, now.st_ino) == (info.st_dev, info.st_ino):
                os.unlink(source_name, dir_fd=source_dir)
    finally:
        os.close(source_dir)
        os.close(dest_dir)


if __name__ == "__main__":
    try:
        place(*sys.argv[1:])
    except Refused as refused:
        print(refused)
        sys.exit(refused.code)
    except Exception as error:  # noqa: BLE001
        print(f"{type(error).__name__}: {error}")
        sys.exit(1)
